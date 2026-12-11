"""运维 API：鉴权、健康检查、状态、对账、维护计划。"""

from __future__ import annotations

from datetime import date

import pytest
from fastapi.testclient import TestClient

from lakehouse.api import ServiceContext, create_app
from lakehouse.catalog import build_catalog
from lakehouse.config import WriterConfig
from lakehouse.envelope import ContractValidator
from lakehouse.metrics import Metrics
from lakehouse.registry import load_registry
from lakehouse.writer import BronzeWriter

from .conftest import base_event, build_pipeline, make_message

TOKEN = "t" * 40
HEADERS = {"X-Internal-Token": TOKEN}


@pytest.fixture()
def client(cfg, table):
    ctx = ServiceContext(
        cfg=cfg,
        catalog=build_catalog(cfg),
        table=table,
        metrics=Metrics(),
        registry=load_registry(),
        validator=ContractValidator(registry=load_registry()),
        stats=lambda: {"written": 1},
    )
    return TestClient(create_app(ctx))


def _seed(cfg, table, count: int = 2) -> None:
    pipeline, _ = build_pipeline(cfg, table, [])
    writer = BronzeWriter(table, cfg.writer)
    rows = [pipeline._handle(make_message(base_event(), offset=i)) for i in range(count)]  # noqa: SLF001
    writer.write([r for r in rows if r], {("traffic.raw.v1", 0): count})


class TestOps:
    def test_healthz(self, client) -> None:
        response = client.get("/healthz")
        assert response.status_code == 200
        assert response.json()["status"] == "ok"

    def test_readyz_without_data(self, client) -> None:
        response = client.get("/readyz")
        assert response.status_code == 200
        assert response.json()["checks"]["catalog"] == "ok"

    def test_readyz_after_write(self, cfg, table, client) -> None:
        _seed(cfg, table)
        response = client.get("/readyz")
        assert response.status_code == 200
        assert response.json()["checks"]["freshness"] == "ok"

    def test_metrics_exposed(self, client) -> None:
        response = client.get("/metrics")
        assert response.status_code == 200
        assert b"lakehouse_" in response.content


class TestAuth:
    def test_missing_token_rejected(self, client) -> None:
        assert client.get("/v1/status").status_code == 401

    def test_wrong_token_rejected(self, client) -> None:
        assert client.get("/v1/status", headers={"X-Internal-Token": "x"}).status_code == 401

    def test_valid_token(self, client) -> None:
        response = client.get("/v1/status", headers=HEADERS)
        assert response.status_code == 200
        body = response.json()
        assert body["table"]["identifier"] == "bronze.bronze_raw_event"
        assert body["registry"]["sources"] == 12
        assert body["pipeline"] == {"written": 1}


class TestAdmin:
    def test_schema(self, client) -> None:
        body = client.get("/v1/schema", headers=HEADERS).json()
        assert len(body["columns"]) == 26
        assert body["columns"][0]["name"] == "ingest_id"
        assert "event_time_day" in body["partitionSpec"]

    def test_offsets_empty(self, client) -> None:
        body = client.get("/v1/offsets", headers=HEADERS).json()
        assert body["offsets"] == {}

    def test_offsets_after_write(self, cfg, table, client) -> None:
        _seed(cfg, table, count=3)
        body = client.get("/v1/offsets", headers=HEADERS).json()
        assert body["offsets"] == {"traffic.raw.v1/0": 3}

    def test_reconcile(self, cfg, table, client) -> None:
        _seed(cfg, table, count=3)
        response = client.post(
            "/v1/reconcile?start=2026-12-11&end=2026-12-11", headers=HEADERS
        )
        assert response.status_code == 200
        body = response.json()
        assert body["ok"] is True
        assert body["rows"] == 3

    def test_reconcile_rejects_reversed_range(self, client) -> None:
        response = client.post(
            "/v1/reconcile?start=2026-12-12&end=2026-12-11", headers=HEADERS
        )
        assert response.status_code == 400

    def test_reconcile_rejects_long_range(self, client) -> None:
        response = client.post(
            "/v1/reconcile?start=2026-01-01&end=2026-12-11", headers=HEADERS
        )
        assert response.status_code == 400

    def test_maintenance_plan(self, cfg, table, client) -> None:
        _seed(cfg, table, count=2)
        body = client.get("/v1/maintenance/plan", headers=HEADERS).json()
        assert body["partitions"] >= 1
        assert "candidates" in body
        assert body["snapshots"] >= 1

    def test_maintenance_plan_rejects_bad_min_files(self, client) -> None:
        assert client.get("/v1/maintenance/plan?min_files=1", headers=HEADERS).status_code == 422
