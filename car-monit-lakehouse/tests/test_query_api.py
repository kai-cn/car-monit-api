"""湖仓查询 API：契约外形、分页、过滤、降级语义。

重点不在"接口能返回 200"，而在三件容易做错的事：

1. **空结果与不可用必须分开**。表没产出要 503，不能 200 + ``[]``。
2. **分页不能错位**。keyset 游标要能续、要能识别被篡改。
3. **全省汇总行不能和明细行相加**。Gold 用 ``*`` 表示"不按维度拆"，
   两者混在一起求和会让数字翻倍且看起来完全正常。
"""

from __future__ import annotations

import base64
import json
from datetime import date, datetime, timedelta, timezone
from typing import Any

import pytest
from fastapi.testclient import TestClient

from lakehouse.api import ServiceContext, create_app
from lakehouse.envelope import ContractValidator
from lakehouse.gold.pipeline import GoldPipeline
from lakehouse.metrics import Metrics
from lakehouse.registry import load_registry

from .test_gold_support import (
    DAY,
    full_rows,
    gold_catalog,  # noqa: F401 - fixture 复用
    make_silver_table,
)

BASE = "/api/v1/lake"
# 业务日 2026-12-11（上海）= 2026-12-10T16:00Z 起，测试窗口按 UTC 写
START = "2026-12-10T16:00:00Z"
END = "2026-12-10T17:00:00Z"


def _ts(minutes: int) -> datetime:
    return datetime(2026, 12, 10, 16, 0, 0, tzinfo=timezone.utc) + timedelta(minutes=minutes)


def _capture(event_id: str, minutes: int, **over: Any) -> dict[str, Any]:
    row = {
        "event_id": event_id,
        "event_type": "GANTRY_PASS",
        "event_time": _ts(minutes),
        "business_date": DAY,
        "plate_masked": "赣A***12",
        "plate_color_code": 0,
        "vehicle_type_code": "CAR",
        "facility_id": "G000001",
        "facility_code": "G1",
        "road_code": "R001",
        "section_code": "S001",
        "org_code": "O001",
        "travel_direction": "UP",
        "passage_direction": "NONE",
        "longitude": 115.9,
        "latitude": 28.7,
        "speed_kph": 88.0,
        "media_id": "m1",
        "quality_flags": ["OK"],
        "is_current": True,
        "is_deleted": False,
    }
    row.update(over)
    return row


@pytest.fixture()
def seeded(gold_catalog):  # noqa: ANN001, ANN201
    """Silver 抓拍/收费/轨迹 + Gold 9 主题，全部落在同一个 catalog。"""

    make_silver_table(
        gold_catalog,
        "dwd_gantry_capture",
        [
            _capture("e1", 1),
            _capture("e2", 3, plate_masked="赣B***34", vehicle_type_code="TRUCK", media_id=None),
            _capture("e3", 5, plate_masked="赣A***56", road_code="R002"),
        ],
    )
    make_silver_table(
        gold_catalog,
        "dwd_toll_transaction",
        [
            _capture(
                "t1",
                2,
                event_type="TOLL_TRANSACTION",
                plate_masked="赣C***99",
                fee_amount_fen=7000,
                weight_kg=None,
                facility_id="ST1",
            )
        ],
    )
    make_silver_table(
        gold_catalog,
        "dwd_vehicle_trajectory",
        [
            {
                "cid": "c1",
                "plate_masked": "赣A***12",
                "enter_time": _ts(1),
                "exit_time": _ts(40),
                "enter_station": "ST1",
                "exit_station": "ST2",
                "point_count": 4,
                "completion_status": "COMPLETE",
                "route_scope": "WITHIN_PROVINCE",
                "trajectory_version": 1,
                "business_date": DAY,
                "is_current": True,
                "is_deleted": False,
            }
        ],
    )
    make_silver_table(
        gold_catalog,
        "dwd_trajectory_point",
        [
            {
                "cid": "c1",
                "point_uuid": f"p{i}",
                "point_time": _ts(1 + i * 10),
                "lon": 115.9 + i * 0.001,
                "lat": 28.7 + i * 0.001,
                "point_type": "GANTRY",
                "business_date": DAY,
                "is_current": True,
                "is_deleted": False,
            }
            for i in range(4)
        ],
    )
    GoldPipeline(gold_catalog).run(business_date=DAY, rows_by_table=full_rows())
    return gold_catalog


def _client(catalog: Any, **over: Any) -> TestClient:
    from lakehouse.config import Config

    cfg = Config(env="test", state_dir="/tmp/lakehouse-test")
    ctx = ServiceContext(
        cfg=cfg,
        catalog=catalog,
        table=None,  # type: ignore[arg-type] - 查询路由不碰 bronze 表
        metrics=Metrics(),
        registry=load_registry(),
        validator=ContractValidator(registry=load_registry()),
        **over,
    )
    return TestClient(create_app(ctx))


# ---------------------------------------------------------------------------
# 抓拍
# ---------------------------------------------------------------------------
class TestCaptures:
    def test_envelope_shape(self, seeded) -> None:
        resp = _client(seeded).get(f"{BASE}/captures", params={"startTime": START, "endTime": END})
        assert resp.status_code == 200, resp.text
        body = resp.json()
        assert body["code"] == "OK"
        assert body["requestId"]
        for key in ("asOf", "freshnessSeconds", "source", "degraded", "approximate"):
            assert key in body["meta"]
        assert isinstance(body["data"], list)
        assert body["data"]
        # 当前路由直扫 Iceberg，不能因 Trino 已部署就谎报 TRINO 数据来源。
        assert body["meta"]["source"] == "CACHE"
        assert body["meta"]["degraded"] is True

    def test_sorted_desc_by_event_time(self, seeded) -> None:
        rows = _client(seeded).get(
            f"{BASE}/captures", params={"startTime": START, "endTime": END}
        ).json()["data"]
        times = [r["eventTime"] for r in rows]
        assert times == sorted(times, reverse=True)

    def test_merges_multiple_event_types(self, seeded) -> None:
        rows = _client(seeded).get(
            f"{BASE}/captures", params={"startTime": START, "endTime": END}
        ).json()["data"]
        assert {r["eventType"] for r in rows} == {"GANTRY_PASS", "TOLL_TRANSACTION"}

    def test_query_source_enforces_streaming_row_budget(self, seeded) -> None:
        from lakehouse.query.envelope import ApiError
        from lakehouse.query.source import IcebergSource, TableRef

        source = IcebergSource(seeded)
        with pytest.raises(ApiError) as exc:
            source.rows(TableRef("lh_silver", "dwd_gantry_capture"), max_rows=2)
        assert exc.value.status_code == 413
        assert exc.value.code == "QUERY_TOO_BROAD"

    def test_one_table_scan_failure_must_not_return_partial_success(self, seeded, monkeypatch) -> None:
        from lakehouse.query.envelope import unavailable
        from lakehouse.query.source import IcebergSource

        original = IcebergSource.rows

        def fail_toll_table(self, ref, **kwargs):  # noqa: ANN001, ANN003
            if ref.name == "dwd_toll_transaction":
                raise unavailable("simulated catalog scan failure")
            return original(self, ref, **kwargs)

        monkeypatch.setattr(IcebergSource, "rows", fail_toll_table)
        response = _client(seeded).get(
            f"{BASE}/captures", params={"startTime": START, "endTime": END}
        )
        assert response.status_code == 503
        assert response.json()["code"] == "UNAVAILABLE"

    def test_event_type_filter(self, seeded) -> None:
        rows = _client(seeded).get(
            f"{BASE}/captures",
            params={"startTime": START, "endTime": END, "eventType": "TOLL_TRANSACTION"},
        ).json()["data"]
        assert [r["eventId"] for r in rows] == ["t1"]

    def test_plate_wildcard(self, seeded) -> None:
        rows = _client(seeded).get(
            f"{BASE}/captures", params={"startTime": START, "endTime": END, "plate": "赣A*"}
        ).json()["data"]
        assert {r["eventId"] for r in rows} == {"e1", "e3"}

    def test_has_media_filter(self, seeded) -> None:
        rows = _client(seeded).get(
            f"{BASE}/captures", params={"startTime": START, "endTime": END, "hasMedia": "false"}
        ).json()["data"]
        assert [r["eventId"] for r in rows] == ["e2"]

    def test_pagination_continues_without_overlap(self, seeded) -> None:
        first = _client(seeded).get(
            f"{BASE}/captures", params={"startTime": START, "endTime": END, "pageSize": 2}
        ).json()
        assert len(first["data"]) == 2
        assert first["meta"]["nextCursor"]

        second = _client(seeded).get(
            f"{BASE}/captures",
            params={
                "startTime": START,
                "endTime": END,
                "pageSize": 2,
                "cursor": first["meta"]["nextCursor"],
            },
        ).json()
        ids1 = {r["eventId"] for r in first["data"]}
        ids2 = {r["eventId"] for r in second["data"]}
        assert ids1.isdisjoint(ids2)
        assert second["meta"]["nextCursor"] is None

    def test_tampered_cursor_is_400(self, seeded) -> None:
        good = _client(seeded).get(
            f"{BASE}/captures", params={"startTime": START, "endTime": END, "pageSize": 1}
        ).json()["meta"]["nextCursor"]
        token, _, _ = good.rpartition(".")
        forged = f"{token}.deadbeef1234"
        resp = _client(seeded).get(
            f"{BASE}/captures",
            params={"startTime": START, "endTime": END, "cursor": forged},
        )
        assert resp.status_code == 400
        assert resp.json()["code"] == "BAD_REQUEST"

    def test_window_too_wide_is_400(self, seeded) -> None:
        resp = _client(seeded).get(
            f"{BASE}/captures",
            params={"startTime": "2026-01-01T00:00:00Z", "endTime": "2026-12-11T00:00:00Z"},
        )
        assert resp.status_code == 400
        assert "上限" in resp.json()["message"]

    def test_reversed_window_is_400(self, seeded) -> None:
        resp = _client(seeded).get(
            f"{BASE}/captures", params={"startTime": END, "endTime": START}
        )
        assert resp.status_code == 400

    def test_plain_plate_is_forbidden(self, seeded) -> None:
        resp = _client(seeded).get(
            f"{BASE}/captures",
            params={"startTime": START, "endTime": END, "includePlainPlate": "true"},
        )
        assert resp.status_code == 403
        assert resp.json()["code"] == "FORBIDDEN"

    def test_detail(self, seeded) -> None:
        body = _client(seeded).get(f"{BASE}/captures/e1").json()
        assert body["data"]["eventId"] == "e1"
        assert body["data"]["platePlain"] is None  # 永远不返回明文

    def test_detail_404(self, seeded) -> None:
        resp = _client(seeded).get(f"{BASE}/captures/nope")
        assert resp.status_code == 404
        assert resp.json()["code"] == "NOT_FOUND"

    def test_no_capture_table_at_all_is_503(self, gold_catalog) -> None:  # noqa: ANN001
        """一张抓拍表都没有时，不能返回 200 + []——那是"今天没车"的样子。"""

        resp = _client(gold_catalog).get(
            f"{BASE}/captures", params={"startTime": START, "endTime": END}
        )
        assert resp.status_code == 503
        assert "Silver 物化" in resp.json()["message"]

    def test_missing_table_is_503_not_empty_200(self, gold_catalog) -> None:  # noqa: ANN001
        """点名要一类还没产出的数据，必须是 503。200+[] 会被当成"今天没车"。"""

        resp = _client(gold_catalog).get(
            f"{BASE}/captures",
            params={"startTime": START, "endTime": END, "eventType": "WEIGH_PASS"},
        )
        assert resp.status_code == 503
        assert resp.json()["code"] == "UNAVAILABLE"


# ---------------------------------------------------------------------------
# 轨迹
# ---------------------------------------------------------------------------
class TestTrajectories:
    def test_list(self, seeded) -> None:
        body = _client(seeded).get(
            f"{BASE}/trajectories",
            params={"startTime": START, "endTime": END, "plate": "赣A*"},
        ).json()
        assert [r["cid"] for r in body["data"]] == ["c1"]
        assert body["data"][0]["pointCount"] == 4

    def test_detail_with_points(self, seeded) -> None:
        body = _client(seeded).get(f"{BASE}/trajectories/c1").json()
        assert len(body["data"]["points"]) == 4
        assert body["data"]["truncated"] is False
        assert body["data"]["points"][0]["type"] == "GANTRY"

    def test_max_points_truncates(self, seeded) -> None:
        body = _client(seeded).get(f"{BASE}/trajectories/c1", params={"maxPoints": 2}).json()
        assert len(body["data"]["points"]) == 2
        assert body["data"]["truncated"] is True
        # 首尾必须保留，否则轨迹会被截成半条线
        assert body["data"]["points"][0]["t"] < body["data"]["points"][-1]["t"]

    def test_polyline_format(self, seeded) -> None:
        body = _client(seeded).get(f"{BASE}/trajectories/c1", params={"format": "polyline"}).json()
        assert body["data"]["polyline"]
        assert len(body["data"]["points"]) == 4

    def test_detail_404(self, seeded) -> None:
        assert _client(seeded).get(f"{BASE}/trajectories/none").status_code == 404


# ---------------------------------------------------------------------------
# 指标
# ---------------------------------------------------------------------------
class TestMetrics:
    def test_traffic_series_separates_all_scope(self, seeded) -> None:
        """``*`` 汇总行必须单独成 series：和明细相加会把数字翻倍。"""

        body = _client(seeded).get(
            f"{BASE}/metrics/traffic",
            params={"metric": "gantry_flow", "startTime": START, "endTime": END, "granularity": "5m"},
        ).json()
        assert body["data"]["metric"] == "gantry_flow"
        dim_ids = [s["dimId"] for s in body["data"]["series"]]
        assert any("*" in d for d in dim_ids)
        assert body["meta"]["granularityAdjusted"] is False

    def test_coarser_granularity_is_aggregated(self, seeded) -> None:
        body = _client(seeded).get(
            f"{BASE}/metrics/traffic",
            params={"metric": "gantry_flow", "startTime": START, "endTime": END, "granularity": "1h"},
        ).json()
        assert body["meta"]["granularityAdjusted"] is True
        # 1h 聚合后每个 series 只剩一个点
        assert all(len(s["points"]) == 1 for s in body["data"]["series"])

    def test_finer_than_natural_is_400(self, seeded) -> None:
        resp = _client(seeded).get(
            f"{BASE}/metrics/traffic",
            params={
                "metric": "section_flow",
                "startTime": START,
                "endTime": END,
                "granularity": "5m",
            },
        )
        assert resp.status_code == 400
        assert "最细" in resp.json()["message"]

    def test_toll_1h_is_400_until_table_exists(self, seeded) -> None:
        resp = _client(seeded).get(
            f"{BASE}/metrics/toll",
            params={"metric": "toll_fee", "startTime": START, "endTime": END, "granularity": "1h"},
        )
        assert resp.status_code == 400
        assert "1h" in resp.json()["message"]

    def test_toll_1d(self, seeded) -> None:
        body = _client(seeded).get(
            f"{BASE}/metrics/toll",
            params={"metric": "toll_fee", "startTime": START, "endTime": END},
        ).json()
        assert body["meta"]["currency"] == "CNY"
        assert body["data"]["granularity"] == "1d"

    def test_catalog_lists_all_metrics(self, seeded) -> None:
        body = _client(seeded).get(f"{BASE}/metrics/catalog").json()
        assert len(body["data"]) > 20
        item = body["data"][0]
        assert {"metricId", "theme", "kind", "available"} <= set(item)

    def test_missing_gold_table_is_503(self, gold_catalog) -> None:  # noqa: ANN001
        resp = _client(gold_catalog).get(
            f"{BASE}/metrics/traffic",
            params={"metric": "gantry_flow", "startTime": START, "endTime": END},
        )
        assert resp.status_code == 503


# ---------------------------------------------------------------------------
# 字典 / 媒体 / 元数据
# ---------------------------------------------------------------------------
class TestMeta:
    def test_dictionary_static(self, seeded) -> None:
        body = _client(seeded).get(f"{BASE}/dictionaries/plate_color").json()
        assert body["data"][0]["code"] == "0"

    def test_dictionary_unknown_is_400(self, seeded) -> None:
        assert _client(seeded).get(f"{BASE}/dictionaries/nope").status_code == 400

    def test_media_without_catalog_is_503(self, seeded) -> None:
        """没有图片目录就签不出 URL：键里有日期分区，光凭 mediaId 拼不出来。"""

        resp = _client(seeded).get(f"{BASE}/media/m1/url")
        assert resp.status_code == 503
        assert "图片目录" in resp.json()["message"]

    def test_media_unknown_id_is_404(self, seeded) -> None:
        from lakehouse.media.catalog import InMemoryImageCatalog

        resp = _client(seeded, media_catalog=InMemoryImageCatalog()).get(f"{BASE}/media/m1/url")
        assert resp.status_code == 404

    def test_media_deleted_is_410(self, seeded) -> None:
        from lakehouse.media.catalog import ImageRecord, InMemoryImageCatalog

        catalog = InMemoryImageCatalog()
        catalog.put(
            ImageRecord(
                image_id="m1",
                object_key="capture/2026/12/11/00/m1.jpg",
                bucket="b",
                status="DELETED",
                content_type="image/jpeg",
            )
        )
        resp = _client(seeded, media_catalog=catalog).get(f"{BASE}/media/m1/url")
        assert resp.status_code == 410
        assert resp.json()["code"] == "GONE"

    def test_media_with_store(self, seeded) -> None:
        from lakehouse.media.catalog import ImageRecord, InMemoryImageCatalog

        class Store:
            def presign(self, key: str, ttl_seconds: int) -> str:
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
        body = _client(seeded, media_catalog=catalog, media_store=Store()).get(
            f"{BASE}/media/m1/url"
        ).json()
        assert body["data"]["url"].startswith("https://obs.example/capture/2026/12/11/00/m1.jpg")
        assert body["data"]["expiresAt"]
        assert body["data"]["contentType"] == "image/jpeg"

    def test_freshness_catalog_failure_is_not_reported_as_missing(self, seeded, monkeypatch) -> None:
        from lakehouse.query.envelope import unavailable
        from lakehouse.query.source import IcebergSource

        original = IcebergSource.has_table

        def fail_catalog(self, ref):  # noqa: ANN001
            if ref.name == "dwd_gantry_capture":
                raise unavailable("simulated catalog outage")
            return original(self, ref)

        monkeypatch.setattr(IcebergSource, "has_table", fail_catalog)
        response = _client(seeded).get(f"{BASE}/meta/freshness")
        assert response.status_code == 503
        assert response.json()["code"] == "UNAVAILABLE"

    def test_media_presign_must_accept_policy_ttl(self, seeded) -> None:
        from lakehouse.media.catalog import ImageRecord, InMemoryImageCatalog

        class LegacyStore:
            def presign(self, key: str) -> str:
                return f"https://obs.example/{key}"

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
        response = _client(seeded, media_catalog=catalog, media_store=LegacyStore()).get(
            f"{BASE}/media/m1/url"
        )
        assert response.status_code == 503

    def test_freshness_reports_missing_and_ok(self, seeded) -> None:
        rows = _client(seeded).get(f"{BASE}/meta/freshness").json()["data"]
        status = {r["dataset"]: r["status"] for r in rows}
        assert status["lh_silver.dwd_gantry_capture"] == "OK"
        assert status["lh_silver.dwd_station_capture"] == "MISSING"

    def test_quality(self, seeded) -> None:
        rows = _client(seeded).get(
            f"{BASE}/meta/quality", params={"date": DAY.isoformat()}
        ).json()["data"]
        gantry = next(r for r in rows if r["dataset"].endswith("dwd_gantry_capture"))
        assert gantry["rows"] == 3
        assert gantry["flaggedRatio"] == 1.0

    def test_recompute_without_queue_is_503(self, seeded) -> None:
        resp = _client(seeded).post(f"{BASE}/admin/recompute", json={"date": DAY.isoformat()})
        assert resp.status_code == 503

    def test_recompute_enqueues(self, seeded) -> None:
        calls: list[dict[str, Any]] = []

        def queue(payload: dict[str, Any]) -> dict[str, Any]:
            calls.append(payload)
            return {"jobId": "job-1", "status": "QUEUED"}

        resp = _client(seeded, recompute_queue=queue).post(
            f"{BASE}/admin/recompute", json={"date": DAY.isoformat()}
        )
        assert resp.status_code == 202
        assert resp.json()["data"]["jobId"] == "job-1"
        assert calls == [{"date": DAY.isoformat()}]

    def test_recompute_bad_date_is_400(self, seeded) -> None:
        def queue(payload: dict[str, Any]) -> dict[str, Any]:
            return {"jobId": "x"}

        resp = _client(seeded, recompute_queue=queue).post(
            f"{BASE}/admin/recompute", json={"date": "not-a-date"}
        )
        assert resp.status_code == 400
