"""契约覆盖门禁：``lakehouse-api.yaml`` 里声明的每个路径都必须真的挂上了。

为什么要有这一条
----------------
"18 个接口声明了、0 个实现"能在仓库里躺了一个月没人发现，就是因为**没有任何
门禁比对声明与实现**。契约测试（``test_contract_parity``）比的是 Java 与 Python
的序列化一致，不是"路由存不存在"；``spec_lint`` 查文档内部一致，也不看代码。

所以这里直接解析 yaml 的 ``paths``，与 FastAPI 的 ``app.routes`` 逐个对。
没实现的路径必须登记在 ``PENDING`` 里并写明原因——**空着就是红**。
"""

from __future__ import annotations

from pathlib import Path
from typing import Any

import pytest
import yaml
from fastapi.testclient import TestClient

from lakehouse.api import ServiceContext, create_app
from lakehouse.config import Config
from lakehouse.envelope import ContractValidator
from lakehouse.metrics import Metrics
from lakehouse.registry import load_registry

SPEC = Path(__file__).resolve().parents[2] / "docs/unified-platform/v1.0/openapi/lakehouse-api.yaml"

#: 已声明但还没挂的路径 → 原因。**这个字典只许变短。**
PENDING: dict[str, str] = {
    "/api/v1/lake/exports": "导出 4 条已实现，但挂在 /v1/exports；前缀由网关补（见交接文档 OPEN-1）",
    "/api/v1/lake/exports/{taskId}": "同上",
    "/api/v1/lake/exports/{taskId}/download": "同上",
    "/api/v1/lake/exports/{taskId}/cancel": "同上",
}

#: 路径挂上了、但**响应形态与契约不一致** → 原因。
#:
#: 与 PENDING 分开记：PENDING 是"没实现"，这里是"实现了但长得不一样"。
#: 混在一起会让"路径存在性"这个门禁失真。
#:
#: 2026-12-14 清空：缩略图那条（302 + Location vs 200 + JSON）已在**契约侧**收敛
#: ——`lakehouse-api.yaml` 改成 200 + MediaUrl，并显式写明 `w/h/q` 当前不生效。
#: 选择改契约而不是改实现，理由见 `docs/unified-platform/decisions-v3.md` ADR-070：
#: 改实现是**运行时行为变更**（302 在 bearerAuth 下前端根本用不了），
#: 改契约是**零运行时变更**（实现从来没返回过 302）。
SHAPE_DEVIATIONS: dict[str, str] = {}


def _spec_paths() -> dict[str, set[str]]:
    doc = yaml.safe_load(SPEC.read_text(encoding="utf-8"))
    out: dict[str, set[str]] = {}
    for path, item in (doc.get("paths") or {}).items():
        methods = {m.upper() for m in item if m.lower() in {"get", "post", "put", "delete", "patch"}}
        out[path] = methods
    return out


def _app_routes() -> dict[str, set[str]]:
    cfg = Config(env="test", state_dir="/tmp/lakehouse-test")
    ctx = ServiceContext(
        cfg=cfg,
        catalog=None,  # type: ignore[arg-type] - 只读路由表，不触达 catalog
        table=None,  # type: ignore[arg-type]
        metrics=Metrics(),
        registry=load_registry(),
        validator=ContractValidator(registry=load_registry()),
    )
    app = create_app(ctx)
    # FastAPI 新版会把 include_router 延迟包装为 _IncludedRouter，
    # 不能依赖 app.routes 的内部对象结构。OpenAPI 是稳定公开接口，
    # 也正是本测试需要核对的最终对外路由契约。
    schema = app.openapi()
    out: dict[str, set[str]] = {}
    for path, operations in schema.get("paths", {}).items():
        methods = {
            method.upper()
            for method in operations
            if method.lower() in {"get", "post", "put", "delete", "patch", "options", "head"}
        }
        out[path] = methods - {"HEAD"}
    return out


class TestCoverage:
    def test_spec_file_exists(self) -> None:
        assert SPEC.exists(), f"契约文件不见了：{SPEC}"

    def test_every_declared_path_is_implemented_or_pending(self) -> None:
        declared = _spec_paths()
        routes = _app_routes()
        missing = [p for p in declared if p not in routes and p not in PENDING]
        assert not missing, "契约声明了但没有实现（也没登记原因）：\n  " + "\n  ".join(sorted(missing))

    def test_pending_list_has_no_stale_entries(self) -> None:
        """实现完了还留在 PENDING 里，等于把门禁关掉。"""

        routes = _app_routes()
        stale = [p for p in PENDING if p in routes]
        assert not stale, "这些路径已经实现，请从 PENDING 删掉：\n  " + "\n  ".join(sorted(stale))

    def test_methods_match(self) -> None:
        declared = _spec_paths()
        routes = _app_routes()
        problems = []
        for path, methods in declared.items():
            if path in PENDING:
                continue
            actual = routes.get(path)
            if actual is None:
                continue
            if not methods <= actual:
                problems.append(f"{path}: 契约要 {sorted(methods)}，实际只有 {sorted(actual)}")
        assert not problems, "\n".join(problems)

    def test_no_undocumented_business_paths(self) -> None:
        """``/api/v1/lake`` 下不许出现契约里没有的路径——那是绕过契约的私货。"""

        declared = set(_spec_paths())
        extra = [
            p
            for p in _app_routes()
            if p.startswith("/api/v1/lake") and p not in declared
        ]
        assert not extra, "契约里没有这些路径：\n  " + "\n  ".join(sorted(extra))

    def test_shape_deviations_are_real(self) -> None:
        """登记了形态偏差的路径必须真的存在——否则这条登记就是过期噪音。"""

        routes = _app_routes()
        stale = [p for p in SHAPE_DEVIATIONS if p not in routes]
        assert not stale, "这些路径并不存在，请从 SHAPE_DEVIATIONS 删掉：\n  " + "\n  ".join(
            sorted(stale)
        )

    def test_thumbnail_returns_200_not_302(self) -> None:
        """缩略图必须是 200 + JSON，不许改回 302。

        契约与实现现在都是 200（ADR-070）。这条测试防的是**回退**：
        有人看到"缩略图"就想到 CDN 重定向，把实现改成 302——而本 API 用
        bearerAuth，`<img src>` 发不出 Authorization 头，302 在前端直连下必然 401。
        真要改，先把契约、前端取图方式、这条测试一起改。
        """

        from lakehouse.media.catalog import ImageRecord, InMemoryImageCatalog

        class _Store:
            def presign(self, key: str, ttl_seconds: int | None = None) -> str:
                return f"https://obs.example/{key}?ttl={ttl_seconds}"

        catalog = InMemoryImageCatalog()
        catalog.put(
            ImageRecord(
                image_id="m1",
                object_key="capture/2026/12/11/00/m1.jpg",
                bucket="b",
                status="OK",
                content_type="image/jpeg",
            )
        )
        ctx = ServiceContext(
            cfg=Config(env="test", state_dir="/tmp/lakehouse-test"),
            catalog=None,  # type: ignore[arg-type]
            table=None,  # type: ignore[arg-type]
            metrics=Metrics(),
            registry=load_registry(),
            validator=ContractValidator(registry=load_registry()),
            media_catalog=catalog,
            media_store=_Store(),
        )
        resp = TestClient(create_app(ctx)).get(
            "/api/v1/lake/media/m1/thumbnail", follow_redirects=False
        )
        assert resp.status_code == 200, "实现是 200 + JSON；若改成 302，请同步删掉 SHAPE_DEVIATIONS"
        assert resp.json()["data"]["kind"] == "thumbnail"

    def test_openapi_generation_succeeds(self) -> None:
        """能生成 OpenAPI 说明路由签名没有歧义（``Query`` 默认值冲突之类）。"""

        cfg = Config(env="test", state_dir="/tmp/lakehouse-test")
        ctx = ServiceContext(
            cfg=cfg,
            catalog=None,  # type: ignore[arg-type]
            table=None,  # type: ignore[arg-type]
            metrics=Metrics(),
            registry=load_registry(),
            validator=ContractValidator(registry=load_registry()),
        )
        app = create_app(ctx)
        schema = app.openapi()
        assert "/api/v1/lake/captures" in schema["paths"]

    @pytest.mark.parametrize(
        "path",
        [
            "/api/v1/lake/captures",
            "/api/v1/lake/captures/{eventId}",
            "/api/v1/lake/trajectories",
            "/api/v1/lake/trajectories/{cid}",
            "/api/v1/lake/metrics/traffic",
            "/api/v1/lake/metrics/toll",
            "/api/v1/lake/metrics/vehicles",
            "/api/v1/lake/metrics/catalog",
            "/api/v1/lake/dictionaries/{type}",
            "/api/v1/lake/media/{mediaId}/url",
            "/api/v1/lake/media/{mediaId}/thumbnail",
            "/api/v1/lake/meta/freshness",
            "/api/v1/lake/meta/quality",
            "/api/v1/lake/admin/recompute",
        ],
    )
    def test_path_reachable(self, path: str) -> None:
        """路径真的能路由到（不是 404 路由不存在）。

        用 422/400/503 都算"路由存在"——这些是参数校验或依赖缺失，
        恰好证明请求已经进到处理函数里了。
        """

        cfg = Config(env="test", state_dir="/tmp/lakehouse-test")
        ctx = ServiceContext(
            cfg=cfg,
            catalog=None,  # type: ignore[arg-type]
            table=None,  # type: ignore[arg-type]
            metrics=Metrics(),
            registry=load_registry(),
            validator=ContractValidator(registry=load_registry()),
        )
        client = TestClient(create_app(ctx))
        concrete = path.replace("{eventId}", "x").replace("{cid}", "x").replace("{type}", "x").replace("{mediaId}", "x")
        method = "post" if path.endswith("/recompute") else "get"
        resp = getattr(client, method)(concrete, **({"json": {"date": "2026-12-11"}} if method == "post" else {}))
        assert resp.status_code != 405, f"{path} 方法不匹配"
        # 404 只有一种情况是合法的：路由存在但资源不存在（详情类接口）
        if resp.status_code == 404:
            assert resp.json().get("code") == "NOT_FOUND", f"{path} 是路由缺失，不是资源缺失"
