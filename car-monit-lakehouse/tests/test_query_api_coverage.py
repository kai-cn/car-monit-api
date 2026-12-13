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
    out: dict[str, set[str]] = {}
    for route in app.routes:
        path = getattr(route, "path", None)
        methods = getattr(route, "methods", None)
        if not path or not methods:
            continue
        out.setdefault(path, set()).update(m for m in methods if m != "HEAD")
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
