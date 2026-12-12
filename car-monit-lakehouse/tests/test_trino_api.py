"""T-17 导出接口：幂等、限流、审批、路由接线、下载状态语义。

守卫的是"接到 HTTP 上才会错"的那几件事，不是 policy/tasks 已有的单测。
"""

from __future__ import annotations

from datetime import datetime, timedelta, timezone

import pytest
from fastapi import Header, HTTPException
from fastapi.testclient import TestClient

from lakehouse.api import ServiceContext, create_app
from lakehouse.catalog import build_catalog
from lakehouse.config import Config
from lakehouse.envelope import ContractValidator
from lakehouse.metrics import Metrics
from lakehouse.registry import load_registry
from lakehouse.trino.api import create_export_router
from lakehouse.trino.tasks import (
    ExportFile,
    TaskService,
    TaskStatus,
)

TOKEN = "t" * 40
HEADERS = {"X-Internal-Token": TOKEN}
PAYLOAD = {
    "dataset": "CAPTURE",
    # >90 天窗口才落 T-17 的冷查询档（≤90d 会被路由到 StarRocks）
    "query": {"start": "2025-01-01", "end": "2026-03-31", "match": "NONE"},
    "fields": ["eventId", "plateMasked"],
    "format": "CSV",
    "reason": "稽核抽检",
}


def _client(service: TaskService, *, approvals=frozenset(), trino=True) -> TestClient:
    """只挂导出路由的轻量 app——运维 fixture 与导出接口无耦合。"""

    from fastapi import FastAPI

    def require_token(x_internal_token: str = Header(default="")) -> None:
        if x_internal_token != TOKEN:
            raise HTTPException(status_code=401, detail="invalid token")

    app = FastAPI()
    app.include_router(
        create_export_router(
            service,
            require_token=require_token,
            approval_tokens=approvals,
            trino_available=trino,
        )
    )
    return TestClient(app)


def _service(tmp_path, secret="test-secret", retention_days=7) -> TaskService:
    from lakehouse.trino.tasks import TaskStore

    return TaskService(
        store=TaskStore(tmp_path / "tasks.json"),
        signing_secret=secret,
        retention_days=retention_days,
    )


def _succeed(service: TaskService, task_id: str, *, now: datetime | None = None) -> None:
    now = now or datetime.now(timezone.utc).replace(tzinfo=None)
    service.start(task_id)
    service.add_file(task_id, 1, "part-00001.csv", size_bytes=128, row_count=10)
    # succeed 用服务自己的 clock；过期测试直接改字段，不依赖注入 clock
    task = service.get(task_id)
    task.finished_at = now
    task.expire_at = now + timedelta(days=retention_days) if (retention_days := 7) else None
    task.status = TaskStatus.SUCCEEDED
    service._persist()  # noqa: SLF001 - 测试直接构造终态，绕过状态机的时钟


class TestSubmit:
    def test_submit_accepted_with_envelope(self, tmp_path) -> None:
        client = _client(_service(tmp_path))
        response = client.post(
            "/v1/exports", json=PAYLOAD, headers={**HEADERS, "Idempotency-Key": "k1"}
        )
        assert response.status_code == 202
        body = response.json()
        assert body["code"] == "OK"
        assert body["requestId"]
        assert body["meta"]["source"] == "TRINO"
        assert body["meta"]["degraded"] is False
        assert body["data"]["status"] == "QUEUED"
        assert body["data"]["rowEstimate"] == 0
        assert response.headers["X-Lake-Tier"] == "cold_trino"
        assert response.headers["X-Lake-Engine"] == "TRINO"

    def test_idempotency_key_required(self, tmp_path) -> None:
        client = _client(_service(tmp_path))
        response = client.post("/v1/exports", json=PAYLOAD, headers=HEADERS)
        assert response.status_code == 400
        assert response.json()["code"] == "LAKE_40001"

    def test_replay_returns_same_task_and_precedes_rate_limit(self, tmp_path) -> None:
        """重试必须排在限流前面：否则第一次成功后客户端永远拿不到 taskId。"""

        service = _service(tmp_path)
        client = _client(service)
        first = client.post(
            "/v1/exports", json=PAYLOAD, headers={**HEADERS, "Idempotency-Key": "dup"}
        )
        task_id = first.json()["data"]["taskId"]

        # 把队列占满：新任务会被 429，但重放仍应 202
        for i in range(4):
            service.submit(dataset="CAPTURE", idempotency_key=f"fill-{i}")
        replay = client.post(
            "/v1/exports", json=PAYLOAD, headers={**HEADERS, "Idempotency-Key": "dup"}
        )
        fresh = client.post(
            "/v1/exports", json=PAYLOAD, headers={**HEADERS, "Idempotency-Key": "new"}
        )
        assert replay.status_code == 202
        assert replay.json()["data"]["taskId"] == task_id
        assert fresh.status_code == 429

    def test_rate_limit_has_retry_after(self, tmp_path) -> None:
        service = _service(tmp_path)
        client = _client(service)
        for i in range(4):
            service.submit(dataset="CAPTURE", idempotency_key=f"f{i}")
        response = client.post(
            "/v1/exports", json=PAYLOAD, headers={**HEADERS, "Idempotency-Key": "x"}
        )
        assert response.status_code == 429
        assert response.headers["Retry-After"] == "30"
        assert response.json()["code"] == "LAKE_42901"

    def test_approval_required_when_configured(self, tmp_path) -> None:
        client = _client(_service(tmp_path), approvals=frozenset({"approve-me"}))
        denied = client.post(
            "/v1/exports", json=PAYLOAD, headers={**HEADERS, "Idempotency-Key": "a1"}
        )
        assert denied.status_code == 403
        assert denied.json()["code"] == "LAKE_40301"

        allowed_payload = {**PAYLOAD, "approvalToken": "approve-me"}
        allowed = client.post(
            "/v1/exports", json=allowed_payload, headers={**HEADERS, "Idempotency-Key": "a2"}
        )
        assert allowed.status_code == 202

    def test_trino_unavailable_marks_degraded_not_online_fallback(self, tmp_path) -> None:
        """冷查询不可用时仍排队，但 meta 必须显式 degraded。"""

        client = _client(_service(tmp_path), trino=False)
        response = client.post(
            "/v1/exports", json=PAYLOAD, headers={**HEADERS, "Idempotency-Key": "d1"}
        )
        assert response.status_code == 202
        meta = response.json()["meta"]
        assert meta["degraded"] is True
        assert meta["source"] == "TRINO"  # 绝不回退 OPENGAUSS
        assert "Trino 不可用" in meta["degradeReason"]

    def test_auth_is_enforced(self, tmp_path) -> None:
        client = _client(_service(tmp_path))
        assert (
            client.post("/v1/exports", json=PAYLOAD, headers={"Idempotency-Key": "k"}).status_code
            == 401
        )

    def test_dataset_normalized_and_validated(self, tmp_path) -> None:
        client = _client(_service(tmp_path))
        ok = client.post(
            "/v1/exports",
            json={**PAYLOAD, "dataset": "TOLL,CAPTURE,TOLL"},
            headers={**HEADERS, "Idempotency-Key": "ds1"},
        )
        assert ok.status_code == 202
        assert ok.json()["data"]["rowEstimate"] == 0

        bad = client.post(
            "/v1/exports",
            json={**PAYLOAD, "dataset": "NOPE"},
            headers={**HEADERS, "Idempotency-Key": "ds2"},
        )
        assert bad.status_code == 422

    def test_bad_date_and_match_rejected(self, tmp_path) -> None:
        client = _client(_service(tmp_path))
        bad_date = client.post(
            "/v1/exports",
            json={**PAYLOAD, "query": {**PAYLOAD["query"], "start": "01/01/2026"}},
            headers={**HEADERS, "Idempotency-Key": "b1"},
        )
        assert bad_date.status_code == 422

        bad_match = client.post(
            "/v1/exports",
            json={**PAYLOAD, "query": {**PAYLOAD["query"], "match": "REGEX"}},
            headers={**HEADERS, "Idempotency-Key": "b2"},
        )
        assert bad_match.status_code == 422


class TestQueryAndDownload:
    def test_get_task(self, tmp_path) -> None:
        service = _service(tmp_path)
        task = service.submit(dataset="CAPTURE", idempotency_key="q1")
        client = _client(service)
        response = client.get(f"/v1/exports/{task.task_id}", headers=HEADERS)
        assert response.status_code == 200
        assert response.json()["data"]["taskId"] == task.task_id

    def test_get_missing_task_is_404(self, tmp_path) -> None:
        client = _client(_service(tmp_path))
        assert client.get("/v1/exports/nope", headers=HEADERS).status_code == 404

    def test_download_before_success_is_409(self, tmp_path) -> None:
        service = _service(tmp_path)
        task = service.submit(dataset="CAPTURE", idempotency_key="dl1")
        client = _client(service)
        response = client.get(f"/v1/exports/{task.task_id}/download", headers=HEADERS)
        assert response.status_code == 409
        assert response.json()["code"] == "LAKE_40901"

    def test_download_success_is_302_signed(self, tmp_path) -> None:
        service = _service(tmp_path)
        task = service.submit(dataset="CAPTURE", idempotency_key="dl2")
        _succeed(service, task.task_id)
        client = _client(service)
        response = client.get(
            f"/v1/exports/{task.task_id}/download", headers=HEADERS, follow_redirects=False
        )
        assert response.status_code == 302
        url = response.headers["location"]
        assert "X-Signature=" in url
        assert service.verify_url(url)

    def test_expired_download_is_410(self, tmp_path) -> None:
        service = _service(tmp_path)
        task = service.submit(dataset="CAPTURE", idempotency_key="dl3")
        _succeed(service, task.task_id)
        service.expire_due(now=task.expire_at + timedelta(seconds=1))
        client = _client(service)
        response = client.get(f"/v1/exports/{task.task_id}/download", headers=HEADERS)
        assert response.status_code == 410
        assert response.json()["code"] == "LAKE_41001"

    def test_ttl_whitelist(self, tmp_path) -> None:
        service = _service(tmp_path)
        task = service.submit(dataset="CAPTURE", idempotency_key="dl4")
        _succeed(service, task.task_id)
        client = _client(service)
        response = client.get(
            f"/v1/exports/{task.task_id}/download?ttl_s=99999", headers=HEADERS
        )
        assert response.status_code == 400
        assert response.json()["code"] == "LAKE_40003"


class TestCancel:
    def test_cancel_running(self, tmp_path) -> None:
        service = _service(tmp_path)
        task = service.submit(dataset="CAPTURE", idempotency_key="c1")
        service.start(task.task_id)
        client = _client(service)
        response = client.post(f"/v1/exports/{task.task_id}/cancel", headers=HEADERS)
        assert response.status_code == 200
        assert response.json()["data"]["status"] == "CANCELED"

    def test_cancel_terminal_is_409(self, tmp_path) -> None:
        service = _service(tmp_path)
        task = service.submit(dataset="CAPTURE", idempotency_key="c2")
        _succeed(service, task.task_id)
        client = _client(service)
        response = client.post(f"/v1/exports/{task.task_id}/cancel", headers=HEADERS)
        assert response.status_code == 409
        assert response.json()["code"] == "LAKE_40902"

    def test_cancel_missing_is_404(self, tmp_path) -> None:
        client = _client(_service(tmp_path))
        assert client.post("/v1/exports/nope/cancel", headers=HEADERS).status_code == 404


def _route_paths(app) -> set[str]:
    """收集 FastAPI 应用实际暴露的路径（跨版本稳定）。

    背景：CI 装的是 ``fastapi>=0.110`` 的最新版（实测 0.168 + starlette 1.10），
    ``include_router`` 会往 ``app.routes`` 里塞延迟解析的 ``_IncludedRouter``，
    该对象没有 ``path`` 属性 —— 直接 ``r.path`` 会 AttributeError；只做 getattr
    过滤又会让被挂载的 /v1/exports 从集合里消失。因此以 OpenAPI 文档为权威来源
    （它对两种版本都会把 include_router 的路由展开），再并上可直接读到的 path。
    """

    paths: set[str] = set()
    try:
        paths.update(app.openapi().get("paths") or {})
    except Exception:  # pragma: no cover - 文档关闭时退化为纯路由扫描
        pass
    for route in app.routes:
        path = getattr(route, "path", None)
        if isinstance(path, str) and path:
            paths.add(path)
    return paths


class TestMountIntoService:
    def test_service_context_without_export_service_has_no_routes(self, cfg, table) -> None:
        """未注入 TaskService 时不挂路由，运维单部署不受影响。"""

        ctx = ServiceContext(
            cfg=cfg,
            catalog=build_catalog(cfg),
            table=table,
            metrics=Metrics(),
            registry=load_registry(),
            validator=ContractValidator(registry=load_registry()),
        )
        paths = _route_paths(create_app(ctx))
        assert "/v1/exports" not in paths

    def test_service_context_with_export_service_mounts_routes(self, cfg, table, tmp_path) -> None:
        ctx = ServiceContext(
            cfg=cfg,
            catalog=build_catalog(cfg),
            table=table,
            metrics=Metrics(),
            registry=load_registry(),
            validator=ContractValidator(registry=load_registry()),
            export_service=_service(tmp_path),
        )
        paths = _route_paths(create_app(ctx))
        assert "/v1/exports" in paths
        assert "/v1/exports/{task_id}/download" in paths


class TestExportConfig:
    def test_disabled_by_default(self, tmp_path) -> None:
        from lakehouse.config import Config

        cfg = Config.load({"LAKEHOUSE_CATALOG_URI": f"sqlite:///{tmp_path}/c.db"})
        assert cfg.export.enabled is False
        from lakehouse.trino.api import build_export_service

        assert build_export_service(cfg, cfg.state_dir) is None

    def test_load_and_approval_set(self, tmp_path) -> None:
        from lakehouse.config import Config

        cfg = Config.load(
            {
                "LAKEHOUSE_CATALOG_URI": f"sqlite:///{tmp_path}/c.db",
                "LAKEHOUSE_EXPORT_ENABLED": "true",
                "LAKEHOUSE_EXPORT_SIGNING_SECRET": "s" * 32,
                "LAKEHOUSE_EXPORT_APPROVAL_TOKENS": "a1, a2 ,",
            }
        )
        assert cfg.export.enabled is True
        assert cfg.export.approval_set == frozenset({"a1", "a2"})

    def test_prod_requires_signing_secret_and_approval(self) -> None:
        from lakehouse.config import Config, ConfigError

        with pytest.raises(ConfigError) as exc:
            Config.load(
                {
                    "LAKEHOUSE_ENV": "prod",
                    "LAKEHOUSE_PAYLOAD_MODE": "aesgcm",
                    "LAKEHOUSE_AES_KEYS": '{"v1":"00000000000000000000000000000000"}',
                    "LAKEHOUSE_AES_ACTIVE_KEY": "v1",
                    "LAKEHOUSE_CATALOG_TYPE": "rest",
                    "LAKEHOUSE_CATALOG_URI": "http://catalog:8181",
                    "LAKEHOUSE_PLATE_HMAC_KEYS": '{"v1":"k-0123456789abcdef"}',
                    "LAKEHOUSE_PLATE_HMAC_ACTIVE_KEY": "v1",
                    "LAKEHOUSE_API_TOKEN": "x" * 40,
                    "LAKEHOUSE_KAFKA_SECURITY_PROTOCOL": "SASL_SSL",
                    "LAKEHOUSE_EXPORT_ENABLED": "true",
                }
            )
        problems = " ".join(exc.value.problems)
        assert "SIGNING_SECRET" in problems
        assert "APPROVAL_TOKENS" in problems

    def test_redacted_hides_signing_secret(self, cfg) -> None:
        cfg = cfg.with_overrides(
            export=cfg.export.__class__(enabled=True, signing_secret="supersecret", approval_tokens=("a1",))
        )
        snapshot = cfg.redacted()
        assert snapshot["export"]["signingSecret"] == "***"
        assert snapshot["export"]["approvalTokenCount"] == 1
        assert "supersecret" not in str(snapshot)

    def test_build_service_dev_fallback_secret(self, tmp_path) -> None:
        from lakehouse.config import Config
        from lakehouse.trino.api import build_export_service

        cfg = Config.load(
            {
                "LAKEHOUSE_CATALOG_URI": f"sqlite:///{tmp_path}/c.db",
                "LAKEHOUSE_EXPORT_ENABLED": "true",
            }
        )
        service = build_export_service(cfg, str(tmp_path))
        assert service is not None
        assert service.bucket == "lakehouse-exports"
        task = service.submit(dataset="CAPTURE", idempotency_key="k")
        url = service.download_url  # 存在即可，未成功时会抛状态错
        with pytest.raises(Exception):
            url(task.task_id)
        assert (tmp_path / "export-tasks.json").exists()
