"""Silver 物化管线：落表、幂等、迟到、墓碑、按日裁剪、拒收计数。

这一层是 Silver 唯一会**写 Iceberg** 的地方，所以断言全部落在"表里到底有什么"：
行数、行内容、快照数。只断言 `result.written` 是不够的——计数对而分区写错，
对账时才看得出来。
"""

from __future__ import annotations

from datetime import date, datetime, timedelta

import pytest

from lakehouse.registry import load_registry
from lakehouse.silver import common as C
from lakehouse.silver.pipeline import SilverPipeline
from lakehouse.silver.tables import TABLES, ensure_table

from .test_silver_support import (
    DAY,
    FakeTokenizer,
    at,
    bronze_row,
    silver_catalog,  # noqa: F401 - 以导入方式复用 fixture
    silver_rows,
    source_row,
)

SOURCES = [
    "HUAWEI_IOTDA.GantryCapture",
    "HUAWEI_IOTDA.StationCapture",
    "HUAWEI_IOTDA.ProvCapture",
    "HUAWEI_IOTDA.ServiceAreaCapture",
    "HUAWEI_IOTDA.BorderWeighingCapture",
    "HUAWEI_IOTDA.FeeRecord",
    "HUAWEI_IOTDA.FeeStationEnter",
    "HUAWEI_IOTDA.FeeStationExit",
    "GPS_PLATFORM.VehicleLocation",
    "INCIDENT_PLATFORM.TrafficIncident",
    "DEVICE_PLATFORM.DeviceStatus",
    "ETC_CENTER.TollSettlement",
]


def pipeline(catalog) -> SilverPipeline:
    return SilverPipeline(
        catalog,
        registry=load_registry(),
        tokenizer=FakeTokenizer(),
        clock=lambda: 0.0,
    )


def snapshots(catalog, table: str) -> int:
    return len(catalog.load_table(f"lh_silver.{table}").metadata.snapshots)


def write_one(catalog, key: str = "HUAWEI_IOTDA.GantryCapture", **kwargs):
    return pipeline(catalog).run([source_row(key, **kwargs)])


class TestSingleRun:
    def test_writes_to_the_right_table(self, silver_catalog) -> None:
        result = write_one(silver_catalog)
        assert result.ok is True
        assert result.read == 1
        assert result.written == 1
        assert result.tables == {"dwd_gantry_capture": 1}
        assert len(silver_rows(silver_catalog, "dwd_gantry_capture")) == 1

    def test_all_twelve_sources_land(self, silver_catalog) -> None:
        rows = [source_row(key, minutes=index) for index, key in enumerate(SOURCES)]
        result = pipeline(silver_catalog).run(rows)
        assert result.rejected == ()
        assert result.written == len(SOURCES)
        assert set(result.tables) == {
            "dwd_gantry_capture",
            "dwd_station_capture",
            "dwd_boundary_capture",
            "dwd_service_area_capture",
            "dwd_weigh_event",
            "dwd_toll_transaction",
            "dwd_toll_entry",
            "dwd_toll_exit",
            "dwd_vehicle_location",
            "dwd_incident",
            "dwd_device_status",
            "dwd_toll_settlement",
        }

    def test_row_content_survives_the_round_trip(self, silver_catalog) -> None:
        write_one(silver_catalog, minutes=30)
        row = silver_rows(silver_catalog, "dwd_gantry_capture")[0]
        assert row["event_id"] == "HUAWEI_IOTDA:GantryCapture:1"
        assert row["gantry_id"] == "G001"
        assert row["org_code"] == "ORG01"
        assert row["business_date"] == DAY
        assert row["plate_masked"] == "赣B***85"
        assert row["quality_flags"] == []
        assert row["is_current"] is True

    def test_result_is_serialisable(self, silver_catalog) -> None:
        payload = write_one(silver_catalog).as_dict()
        assert payload["businessDates"] == [DAY.isoformat()]
        assert payload["read"] == 1


class TestIdempotency:
    def test_rerun_does_not_add_a_snapshot(self, silver_catalog) -> None:
        """同输入重跑：内容不变时连快照都不新增，否则"幂等"在快照数上就露馅。"""

        write_one(silver_catalog)
        before = snapshots(silver_catalog, "dwd_gantry_capture")
        result = write_one(silver_catalog)
        assert result.unchanged == 1
        assert result.written == 0
        assert snapshots(silver_catalog, "dwd_gantry_capture") == before

    def test_rerun_keeps_row_count(self, silver_catalog) -> None:
        write_one(silver_catalog)
        write_one(silver_catalog)
        assert len(silver_rows(silver_catalog, "dwd_gantry_capture")) == 1

    def test_different_day_does_not_touch_the_other_partition(self, silver_catalog) -> None:
        write_one(silver_catalog, minutes=10)
        write_one(silver_catalog, minutes=10, days=1, business_date=date(2026, 12, 12))
        assert len(silver_rows(silver_catalog, "dwd_gantry_capture")) == 2

    def test_business_date_filter_skips_other_days(self, silver_catalog) -> None:
        row = source_row("HUAWEI_IOTDA.GantryCapture", days=1, business_date=date(2026, 12, 12))
        result = pipeline(silver_catalog).run([row], business_date=DAY)
        assert result.written == 0
        assert silver_rows(silver_catalog, "dwd_gantry_capture") == []


class TestVersioning:
    def test_late_lower_version_does_not_overwrite(self, silver_catalog) -> None:
        row = source_row("HUAWEI_IOTDA.GantryCapture", laneid="L9")
        row["source_version"] = "5"
        pipeline(silver_catalog).run([row])

        late = source_row("HUAWEI_IOTDA.GantryCapture", laneid="L1")
        late["source_version"] = "4"
        result = pipeline(silver_catalog).run([late])

        assert result.superseded == 1
        assert silver_rows(silver_catalog, "dwd_gantry_capture")[0]["lane_code"] == "L9"

    def test_higher_version_replaces_content(self, silver_catalog) -> None:
        first = source_row("HUAWEI_IOTDA.GantryCapture", laneid="L1")
        first["source_version"] = "5"
        pipeline(silver_catalog).run([first])

        newer = source_row("HUAWEI_IOTDA.GantryCapture", laneid="L9")
        newer["source_version"] = "6"
        pipeline(silver_catalog).run([newer])

        rows = silver_rows(silver_catalog, "dwd_gantry_capture")
        assert len(rows) == 1
        assert rows[0]["lane_code"] == "L9"

    def test_delete_writes_tombstone_not_physical_delete(self, silver_catalog) -> None:
        """物理删除会让 Gold 重算把"这里原本有一条"当成"从未存在过"。"""

        write_one(silver_catalog)
        tombstone = source_row("HUAWEI_IOTDA.GantryCapture")
        tombstone["operation"] = "DELETE"
        tombstone["tombstone"] = True
        tombstone["source_version"] = "2"
        result = pipeline(silver_catalog).run([tombstone])

        rows = silver_rows(silver_catalog, "dwd_gantry_capture")
        assert len(rows) == 1
        assert rows[0]["is_deleted"] is True
        assert result.tombstones == 1


class TestRejection:
    def test_rejected_rows_are_counted_and_not_written(self, silver_catalog) -> None:
        bad = source_row("HUAWEI_IOTDA.GantryCapture")
        bad["event_time"] = None
        good = source_row("HUAWEI_IOTDA.StationCapture")
        result = pipeline(silver_catalog).run([bad, good])

        assert result.read == 2
        assert len(result.rejected) == 1
        assert result.rejected[0]["code"] == "DQ-002"
        assert result.ok is False
        assert result.written == 1
        assert silver_rows(silver_catalog, "dwd_gantry_capture") == []

    def test_all_rejected_writes_nothing(self, silver_catalog) -> None:
        bad = source_row("HUAWEI_IOTDA.GantryCapture")
        bad["event_id"] = ""
        result = pipeline(silver_catalog).run([bad])
        assert result.written == 0
        assert result.business_dates == ()
        assert silver_rows(silver_catalog, "dwd_gantry_capture") == []

    def test_rejection_reason_carries_context(self, silver_catalog) -> None:
        bad = source_row("HUAWEI_IOTDA.FeeRecord", fee="-5")
        result = pipeline(silver_catalog).run([bad])
        reason = result.rejected[0]
        assert reason["sourceSystem"] == "HUAWEI_IOTDA"
        assert reason["sourceEventType"] == "FeeRecord"
        assert reason["detail"]["column"] == "fee_amount_fen"


class TestEmptyInput:
    def test_empty_batch_is_a_noop(self, silver_catalog) -> None:
        result = pipeline(silver_catalog).run([])
        assert result.read == 0 and result.written == 0
        assert result.ok is True

    def test_missing_bronze_table_is_an_error(self, silver_catalog) -> None:
        with pytest.raises(C.SilverError) as exc:
            pipeline(silver_catalog).run(None)
        assert exc.value.code == "PIPELINE"


class TestReadFromBronze:
    def test_reads_only_the_requested_day(self, silver_catalog) -> None:
        from lakehouse.silver.tables import rows_to_arrow, table_arrow_schema

        bronze_spec = TABLES["dwd_device_status"]
        # 用 Silver 表冒充 Bronze：本用例只验"按 business_date 裁剪读取"这条路径
        bronze = ensure_table(silver_catalog, bronze_spec)
        arrow = rows_to_arrow(
            bronze_spec,
            [
                {
                    "event_id": "e1",
                    "event_type": "DEVICE_STATUS",
                    "source_system": "DEVICE_PLATFORM",
                    "source_event_type": "DeviceStatus",
                    "source_key": "DEV-1",
                    "event_time": at(0),
                    "business_date": DAY,
                    "ingest_time": at(0),
                    "quality_flags": [],
                    "is_current": True,
                    "is_deleted": False,
                    "load_date": DAY,
                }
            ],
            arrow_schema=table_arrow_schema(bronze),
        )
        bronze.append(arrow)

        p = SilverPipeline(silver_catalog, registry=load_registry(), bronze_table=bronze)
        assert len(p._read_bronze(DAY)) == 1
        assert p._read_bronze(date(2026, 12, 12)) == []
