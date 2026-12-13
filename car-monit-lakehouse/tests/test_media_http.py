"""媒体 HTTP 接线（T-10 收口）：装配注入 + TTL 语义 + 缩略图端点。

这三类断言对应三个曾经断掉的地方：

1. **装配**：路由早就写好了，但 `create_app` 的调用方没把 `media_store` /
   `media_catalog` 传进去，接口永远 503。单测如果只测"直接构造 ctx"，这个
   缺口测不出来——所以这里专门测 `_media_ctx_kwargs()` 的装配行为。
2. **TTL**：`detail` 与 `thumbnail` 的签名有效期不同（300s vs 3600s）。
   两者都调 `store.presign()`，如果传错 purpose，URL 能签出来但策略是错的。
3. **缩略图**：`/thumbnail` 与 `/url` 走同一个 `_media()`，但 `kind` 字段
   不同。前端靠它区分渲染尺寸，错了不会报错，只会显示成原图。
"""

from __future__ import annotations

import os
from datetime import datetime, timezone
from typing import Any

import pytest
from fastapi.testclient import TestClient

from lakehouse.api import ServiceContext, create_app
from lakehouse.config import Config
from lakehouse.envelope import ContractValidator
from lakehouse.media.catalog import ImageRecord, InMemoryImageCatalog
from lakehouse.media.policy import TTL_SECONDS
from lakehouse.metrics import Metrics
from lakehouse.registry import load_registry

BASE = "/api/v1/lake"
MEDIA_ID = "img-20261211-0001"
OBJECT_KEY = "capture/2026/12/11/08/0001/img-20261211-0001.jpg"


class RecordingStore:
    """记录每次 presign 的 (key, ttl)，用来断言 TTL 语义。"""

    def __init__(self) -> None:
        self.calls: list[tuple[str, int | None]] = []

    def presign(self, key: str, ttl_seconds: int | None = None) -> str:
        self.calls.append((key, ttl_seconds))
        return f"https://obs.example/{key}?ttl={ttl_seconds}"


def _catalog(status: str = "OK") -> InMemoryImageCatalog:
    catalog = InMemoryImageCatalog()
    catalog.put(
        ImageRecord(
            image_id=MEDIA_ID,
            object_key=OBJECT_KEY,
            bucket="car-monit-media",
            status=status,
            content_type="image/jpeg",
        )
    )
    return catalog


def _client(**over: Any) -> TestClient:
    ctx = ServiceContext(
        cfg=Config(env="test", state_dir="/tmp/lakehouse-media-test"),
        catalog=None,  # type: ignore[arg-type] - 查询路由不碰 bronze 表
        table=None,  # type: ignore[arg-type]
        metrics=Metrics(),
        registry=load_registry(),
        validator=ContractValidator(registry=load_registry()),
        **over,
    )
    return TestClient(create_app(ctx))


class TestMediaHttp:
    def test_url_returns_signed_url_with_detail_ttl(self) -> None:
        store = RecordingStore()
        resp = _client(media_catalog=_catalog(), media_store=store).get(
            f"{BASE}/media/{MEDIA_ID}/url"
        )
        assert resp.status_code == 200, resp.text
        body = resp.json()["data"]
        assert body["mediaId"] == MEDIA_ID
        assert body["url"].startswith(f"https://obs.example/{OBJECT_KEY}")
        assert body["kind"] == "capture"
        assert body["contentType"] == "image/jpeg"
        assert body["expiresAt"]
        # TTL 必须是 detail 档，不是 thumbnail 档
        assert store.calls == [(OBJECT_KEY, TTL_SECONDS["detail"])]

    def test_thumbnail_uses_thumbnail_ttl_and_kind(self) -> None:
        store = RecordingStore()
        resp = _client(media_catalog=_catalog(), media_store=store).get(
            f"{BASE}/media/{MEDIA_ID}/thumbnail"
        )
        assert resp.status_code == 200, resp.text
        body = resp.json()["data"]
        assert body["kind"] == "thumbnail"
        assert store.calls == [(OBJECT_KEY, TTL_SECONDS["thumbnail"])]
        # 缩略图 TTL 必须比详情页长，否则 CDN 回源会被 403 打穿
        assert TTL_SECONDS["thumbnail"] > TTL_SECONDS["detail"]

    def test_expires_at_matches_ttl(self) -> None:
        """expiresAt 要落在 now+ttl 附近，不能是"随便给个未来时间"。"""

        store = RecordingStore()
        before = datetime.now(timezone.utc)
        body = _client(media_catalog=_catalog(), media_store=store).get(
            f"{BASE}/media/{MEDIA_ID}/url"
        ).json()["data"]
        expires = datetime.fromisoformat(body["expiresAt"].replace("Z", "+00:00"))
        delta = (expires - before).total_seconds()
        # 允许 5s 执行误差，但必须贴近 300s，不能差一个数量级
        assert abs(delta - TTL_SECONDS["detail"]) < 5

    def test_no_store_is_503_not_empty_url(self) -> None:
        """缺 store 必须 503。返回 200 + 空 url 会让前端渲染坏图，比报错更难查。"""

        resp = _client(media_catalog=_catalog()).get(f"{BASE}/media/{MEDIA_ID}/url")
        assert resp.status_code == 503
        assert "媒体存储" in resp.json()["message"]

    def test_no_catalog_is_503(self) -> None:
        resp = _client(media_store=RecordingStore()).get(f"{BASE}/media/{MEDIA_ID}/url")
        assert resp.status_code == 503
        assert "图片目录" in resp.json()["message"]

    def test_archived_status_is_410(self) -> None:
        """生命周期已转冷/已删除的图不能给 URL——签出来也是立刻 404。"""

        resp = _client(media_catalog=_catalog(status="ARCHIVED"), media_store=RecordingStore()).get(
            f"{BASE}/media/{MEDIA_ID}/url"
        )
        assert resp.status_code == 410
        assert resp.json()["code"] == "GONE"

    def test_catalog_failure_is_503_not_500(self) -> None:
        """目录查不了（DB 挂）必须 503，不能冒成 500。

        500 会让调用方以为是自己请求写错了；503 才是"稍后重试"的信号，
        而且不会把内部栈暴露到响应里。
        """

        from lakehouse.media.catalog import MediaCatalogError

        class _BrokenCatalog:
            def lookup(self, image_id: str) -> None:
                raise MediaCatalogError("查 ctl.image_catalog 失败：connection refused")

        resp = _client(media_catalog=_BrokenCatalog(), media_store=RecordingStore()).get(
            f"{BASE}/media/{MEDIA_ID}/url"
        )
        assert resp.status_code == 503, resp.text
        assert "图片目录不可用" in resp.json()["message"]


class TestMediaAssembly:
    """装配层：环境变量 → ServiceContext 字段。

    这组测试是补"路由写好了但没人接线"那个缺口的——只测路由测不出来。
    """

    def test_no_env_returns_empty_kwargs(self, monkeypatch: pytest.MonkeyPatch) -> None:
        from lakehouse.cli import _media_ctx_kwargs

        for name in (
            "LAKEHOUSE_CTL_DSN",
            "LAKEHOUSE_MEDIA_ENDPOINT",
            "LAKEHOUSE_MEDIA_BUCKET",
            "LAKEHOUSE_MEDIA_ACCESS_KEY",
            "LAKEHOUSE_MEDIA_SECRET_KEY",
        ):
            monkeypatch.delenv(name, raising=False)
        kwargs = _media_ctx_kwargs()
        assert kwargs == {}, "没配置时不应注入任何半成品依赖"

    def test_partial_media_env_does_not_inject_store(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """四个媒体变量缺一个就不建 store：半配置的 store 会在运行期才炸。"""

        from lakehouse.cli import _media_ctx_kwargs

        monkeypatch.delenv("LAKEHOUSE_CTL_DSN", raising=False)
        monkeypatch.setenv("LAKEHOUSE_MEDIA_ENDPOINT", "https://obs.example")
        monkeypatch.setenv("LAKEHOUSE_MEDIA_BUCKET", "b")
        monkeypatch.setenv("LAKEHOUSE_MEDIA_ACCESS_KEY", "ak")
        # 故意缺 secret
        monkeypatch.delenv("LAKEHOUSE_MEDIA_SECRET_KEY", raising=False)
        assert "media_store" not in _media_ctx_kwargs()

    def test_full_media_env_injects_store_or_degrades_quietly(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """配全四个变量时：装了 boto3 就注入 store，没装则**不崩**、只是不注入。

        这里不能硬断言"一定注入"：CI 镜像可能没装 boto3。真正要守住的是
        "不能因为缺 boto3 让服务起不来"——那正是修复前的缺陷。
        """

        from lakehouse.cli import _media_ctx_kwargs

        monkeypatch.delenv("LAKEHOUSE_CTL_DSN", raising=False)
        monkeypatch.setenv("LAKEHOUSE_MEDIA_ENDPOINT", "https://obs.example")
        monkeypatch.setenv("LAKEHOUSE_MEDIA_BUCKET", "b")
        monkeypatch.setenv("LAKEHOUSE_MEDIA_ACCESS_KEY", "ak")
        monkeypatch.setenv("LAKEHOUSE_MEDIA_SECRET_KEY", "sk")

        kwargs = _media_ctx_kwargs()  # 不抛异常即第一层验收

        try:
            import boto3  # noqa: F401

            has_boto3 = True
        except ImportError:
            has_boto3 = False

        if has_boto3:
            assert kwargs.get("media_store") is not None
        else:
            assert "media_store" not in kwargs

    def test_ctl_dsn_injects_catalog(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """DSN 能建出 engine 就注入目录；建不出（驱动缺失/DSN 非法）则静默跳过。"""

        from lakehouse.cli import _media_ctx_kwargs

        monkeypatch.delenv("LAKEHOUSE_MEDIA_ENDPOINT", raising=False)
        monkeypatch.setenv("LAKEHOUSE_CTL_DSN", "sqlite:///:memory:")
        kwargs = _media_ctx_kwargs()
        assert "media_catalog" in kwargs


class TestBothStartupPathsWireMedia:
    """两条启动路径都必须注入媒体依赖。

    这是一个真实踩过的坑：`cmd_serve` 注入了，但 `_start_api_thread`
    （`ingest --api` 的常驻 API 线程）没注入，导致同一份配置在两种启动方式下
    行为不同——serve 能签 URL、ingest 返回 503。

    用 AST 检查而不是真启动服务：启动要连 catalog、起 uvicorn，代价大且不稳定；
    这里要守的只是"调用点有没有把 kwargs 传进去"这个结构事实。
    """

    def test_start_api_thread_passes_media_kwargs(self) -> None:
        import ast
        from pathlib import Path

        src = (
            Path(__file__).resolve().parents[1] / "src/lakehouse/cli.py"
        ).read_text(encoding="utf-8")
        tree = ast.parse(src)

        func = next(
            (
                n
                for n in ast.walk(tree)
                if isinstance(n, ast.FunctionDef) and n.name == "_start_api_thread"
            ),
            None,
        )
        assert func is not None, "找不到 _start_api_thread"

        calls = [
            n
            for n in ast.walk(func)
            if isinstance(n, ast.Call)
            and getattr(n.func, "id", None) == "_media_ctx_kwargs"
        ]
        assert calls, (
            "_start_api_thread 没有调用 _media_ctx_kwargs()："
            "ingest --api 启动的 API 线程会签不出媒体 URL"
        )

    def test_cmd_serve_passes_media_kwargs(self) -> None:
        import ast
        from pathlib import Path

        src = (
            Path(__file__).resolve().parents[1] / "src/lakehouse/cli.py"
        ).read_text(encoding="utf-8")
        tree = ast.parse(src)

        func = next(
            (
                n
                for n in ast.walk(tree)
                if isinstance(n, ast.FunctionDef) and n.name == "cmd_serve"
            ),
            None,
        )
        assert func is not None, "找不到 cmd_serve"

        calls = [
            n
            for n in ast.walk(func)
            if isinstance(n, ast.Call)
            and getattr(n.func, "id", None) == "_media_ctx_kwargs"
        ]
        assert calls, "cmd_serve 没有调用 _media_ctx_kwargs()"


class TestRealS3StorePresign:
    """用**真实** S3MediaStore（假凭据）跑通端点，不需要 MinIO 在线。

    前面 TestMediaHttp 用的是手写假 store，只能证明"路由调了 presign"。
    这一组换成真实实现，验证 s3v4 签名、path-style、TTL 真的写进了 URL——
    这是接线后最容易出问题的一环：签名版本或寻址方式配错，URL 照样能
    生成，但对象存储会 403，而且报错发生在**浏览器**里，服务端日志干净。
    """

    def test_presign_produces_signed_url_with_ttl(self) -> None:
        pytest.importorskip("boto3", reason="S3MediaStore 依赖 boto3")
        from lakehouse.media.store_s3 import S3MediaStore

        store = S3MediaStore("http://127.0.0.1:9000", "car-monit-media", "ak", "sk")
        url = store.presign(OBJECT_KEY, TTL_SECONDS["detail"])
        assert "X-Amz-Signature=" in url, "缺少签名参数，对象存储会 403"
        assert f"X-Amz-Expires={TTL_SECONDS['detail']}" in url, "TTL 没写进 URL"
        assert "AWS4-HMAC-SHA256" in url, "签名算法不是 s3v4"
        # path-style：MinIO/OBS 常见部署不支持 virtual-host 风格
        assert url.startswith("http://127.0.0.1:9000/car-monit-media/"), url

    def test_endpoint_returns_real_presigned_url(self) -> None:
        """真实 store 走完整 HTTP 路径：目录查键 → 签名 → 返回。"""

        pytest.importorskip("boto3", reason="S3MediaStore 依赖 boto3")
        from lakehouse.media.store_s3 import S3MediaStore

        store = S3MediaStore("http://127.0.0.1:9000", "car-monit-media", "ak", "sk")
        resp = _client(media_catalog=_catalog(), media_store=store).get(
            f"{BASE}/media/{MEDIA_ID}/url"
        )
        assert resp.status_code == 200, resp.text
        body = resp.json()["data"]
        assert "X-Amz-Signature=" in body["url"]
        assert body["kind"] == "capture"
