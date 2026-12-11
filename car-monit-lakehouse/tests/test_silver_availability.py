"""设备日可用性：在线分钟积分、心跳超时、跨日边界、幂等落表。

这些数字直接进 Gold 的 `equipment.online_rate`（分子/分母）。算错不会报错，
只会让"设备在线率"常年偏低或偏高，而且没人能从大屏上看出来——所以每个口径
都用"手算得出"的样本盯住：

- 全天在线 → 1440 分钟；
- 缺报 30 分钟 → 只记 10 分钟，其余算离线（09 §5）；
- 0 点前就在线 → 从 0 点开始记（不能等首次上报）；
- 当日没有任何上报 → **不产出行**（不是"全掉线"）。
"""

from __future__ import annotations

from datetime import date, datetime, timedelta

import pytest

from lakehouse.silver import availability as av
from lakehouse.silver import common as C

from .test_silver_support import DAY, silver_catalog

DAY_START = datetime(2026, 12, 10, 16, 0)  # 2026-12-11 00:00 上海


def status(device: str, minutes: float, state: str = "ONLINE", **over) -> dict:
    ts = DAY_START + timedelta(minutes=minutes)
    row = {
        "event_id": f"DEVICE_PLATFORM:DeviceStatus:{device}:{minutes}",
        "event_type": "DEVICE_STATUS",
        "source_system": "DEVICE_PLATFORM",
        "source_event_type": "DeviceStatus",
        "source_key": f"{device}:{minutes}",
        "source_version": "1",
        "operation": "INSERT",
        "event_time": ts,
        "business_date": DAY,
        "ingest_time": ts,
        "org_code": "ORG01",
        "quality_flags": [],
        "is_current": True,
        "is_deleted": False,
        "load_date": DAY,
        "device_id": device,
        "device_type": "GANTRY",
        "online_status": state,
        "status_code": "1",
    }
    row.update(over)
    return row


def compute(rows, **kwargs):
    return av.compute_availability(rows, business_date=DAY, **kwargs)


def only(rows) -> dict:
    assert len(rows) == 1, rows
    return rows[0]


class TestDayBounds:
    def test_shanghai_day_maps_to_utc_half_open(self) -> None:
        start, end = av.day_bounds(DAY)
        assert start == datetime(2026, 12, 10, 16, 0)
        assert end == datetime(2026, 12, 11, 16, 0)
        assert (end - start).total_seconds() == 86400


class TestOnlineSeconds:
    def test_full_day_online_with_heartbeats(self) -> None:
        """每 5 分钟一次心跳，全天在线 → 86400 秒。"""

        events = [(DAY_START + timedelta(minutes=m), "ONLINE") for m in range(0, 1441, 5)]
        start, end = av.day_bounds(DAY)
        assert av.online_seconds(events, start, end) == 86400

    def test_missing_reports_cap_at_ten_minutes(self) -> None:
        """在线后失联：每条 ONLINE 最多记 10 分钟。

        记到下一次上报会让"中午断电、晚上重启"的设备凭空多出 8 小时在线。
        这里两条上报相隔 60 分钟：0 点记 10 分钟、60 分那条再记 10 分钟，
        中间 40 分钟是离线。
        """

        start, end = av.day_bounds(DAY)
        events = [
            (DAY_START + timedelta(minutes=0), "ONLINE"),
            (DAY_START + timedelta(minutes=60), "ONLINE"),
        ]
        assert av.online_seconds(events, start, end) == 1200

    def test_offline_state_gives_no_credit(self) -> None:
        start, end = av.day_bounds(DAY)
        events = [
            (DAY_START, "OFFLINE"),
            (DAY_START + timedelta(minutes=10), "OFFLINE"),
        ]
        assert av.online_seconds(events, start, end) == 0

    def test_unknown_state_gives_no_credit(self) -> None:
        start, end = av.day_bounds(DAY)
        events = [(DAY_START, "UNKNOWN"), (DAY_START + timedelta(minutes=10), "UNKNOWN")]
        assert av.online_seconds(events, start, end) == 0

    def test_carry_in_from_previous_day(self) -> None:
        """0 点前就在线：从 0 点开始记，不能等当天首次上报。"""

        start, end = av.day_bounds(DAY)
        events = [
            (DAY_START - timedelta(minutes=5), "ONLINE"),
            (DAY_START + timedelta(minutes=5), "ONLINE"),
        ]
        # 跨日那一段补 0–5 分钟（5 分钟），+5 那条再记 10 分钟 → 共 15 分钟
        assert av.online_seconds(events, start, end) == 900

    def test_carry_in_older_than_timeout_does_not_credit(self) -> None:
        start, end = av.day_bounds(DAY)
        events = [(DAY_START - timedelta(minutes=30), "ONLINE")]
        # 0 点前那条已超过 10 分钟未续报，0 点之后不能算在线
        assert av.online_seconds(events, start, end) == 0

    def test_online_then_offline_splits(self) -> None:
        start, end = av.day_bounds(DAY)
        events = [
            (DAY_START, "ONLINE"),
            (DAY_START + timedelta(minutes=3), "OFFLINE"),
            (DAY_START + timedelta(minutes=6), "ONLINE"),
            (DAY_START + timedelta(minutes=9), "OFFLINE"),
        ]
        assert av.online_seconds(events, start, end) == 6 * 60

    def test_window_clips_to_day_end(self) -> None:
        start, end = av.day_bounds(DAY)
        events = [(end - timedelta(minutes=2), "ONLINE")]
        assert av.online_seconds(events, start, end) == 120

    def test_empty_events(self) -> None:
        start, end = av.day_bounds(DAY)
        assert av.online_seconds([], start, end) == 0


class TestComputeAvailability:
    def test_single_device_full_day(self) -> None:
        rows = [status("DEV1", m) for m in range(0, 1441, 5)]
        row = only(compute(rows))
        assert row["device_id"] == "DEV1"
        assert row["online_minutes"] == 1440
        assert row["expected_minutes"] == 1440
        assert row["actual_samples"] == 288  # 0..1440 每 5 分钟一条，1440 属于次日
        assert row["expected_samples"] == 1440
        assert row["schedule_source"] == av.SCHEDULE_DEFAULT
        assert row["org_code"] == "ORG01"

    def test_schema_columns_match_table(self) -> None:
        from lakehouse.silver.tables import TABLES

        row = only(compute([status("DEV1", 0)]))
        assert set(row) == set(TABLES["dwd_device_availability"].column_names)

    def test_partial_day_counts_only_online_minutes(self) -> None:
        rows = [status("DEV1", 0), status("DEV1", 5, "OFFLINE")]
        row = only(compute(rows))
        assert row["online_minutes"] == 5
        assert row["actual_samples"] == 2

    def test_device_without_reports_produces_no_row(self) -> None:
        """没有上报 ≠ 全天掉线：写 0/1440 等于凭空判它离线一天。"""

        assert compute([]) == []

    def test_device_with_only_pre_day_events_produces_no_row(self) -> None:
        rows = [status("DEV1", -30)]
        assert compute(rows) == []

    def test_multiple_devices_are_sorted(self) -> None:
        rows = [status("DEV2", 0), status("DEV1", 0)]
        assert [r["device_id"] for r in compute(rows)] == ["DEV1", "DEV2"]

    def test_tombstone_and_old_versions_are_ignored(self) -> None:
        rows = [
            status("DEV1", 0),
            status("DEV1", 1, "OFFLINE", is_deleted=True),
            status("DEV1", 2, "OFFLINE", is_current=False),
        ]
        row = only(compute(rows))
        assert row["actual_samples"] == 1
        assert row["online_minutes"] == 10  # 0 点起算 10 分钟心跳超时

    def test_expected_samples_follows_interval(self) -> None:
        row = only(compute([status("DEV1", 0)], sample_interval_minutes=5))
        assert row["expected_samples"] == 288

    def test_missing_org_is_flagged(self) -> None:
        row = only(compute([status("DEV1", 0, org_code=None)]))
        assert C.DIM_MISS in row["quality_flags"]

    def test_event_id_is_stable_per_device_day(self) -> None:
        """同一天重跑必须得到同一行（收敛/幂等的前提）。"""

        first = only(compute([status("DEV1", 0)]))
        second = only(compute([status("DEV1", 0)]))
        assert first["event_id"] == second["event_id"]
        assert first["event_id"] == "LAKEHOUSE:DeviceAvailability:DEV1:2026-12-11"

    def test_input_order_does_not_matter(self) -> None:
        rows = [status("DEV1", 0), status("DEV1", 4, "OFFLINE"), status("DEV1", 8)]
        assert compute(rows) == compute(list(reversed(rows)))


class TestMaterialize:
    def test_writes_one_partition(self, silver_catalog) -> None:
        rows = [status("DEV1", m) for m in range(0, 61, 5)]
        result = av.materialize(silver_catalog, business_date=DAY, rows=rows)
        assert result.devices == 1
        assert result.written == 1

        table = silver_catalog.load_table("lh_silver.dwd_device_availability")
        stored = table.scan().to_arrow().to_pylist()
        assert len(stored) == 1
        assert stored[0]["device_id"] == "DEV1"

    def test_rerun_is_idempotent(self, silver_catalog) -> None:
        rows = [status("DEV1", m) for m in range(0, 61, 5)]
        av.materialize(silver_catalog, business_date=DAY, rows=rows)
        table = silver_catalog.load_table("lh_silver.dwd_device_availability")
        before = len(table.metadata.snapshots)

        again = av.materialize(silver_catalog, business_date=DAY, rows=rows)
        assert again.unchanged is True
        assert len(table.metadata.snapshots) == before

    def test_changed_input_rewrites_partition(self, silver_catalog) -> None:
        av.materialize(silver_catalog, business_date=DAY, rows=[status("DEV1", 0)])
        av.materialize(
            silver_catalog,
            business_date=DAY,
            rows=[status("DEV1", 0), status("DEV1", 30)],
        )
        table = silver_catalog.load_table("lh_silver.dwd_device_availability")
        stored = table.scan().to_arrow().to_pylist()
        assert len(stored) == 1
        assert stored[0]["actual_samples"] == 2

    def test_result_is_serialisable(self, silver_catalog) -> None:
        result = av.materialize(silver_catalog, business_date=DAY, rows=[status("DEV1", 0)])
        payload = result.as_dict()
        assert payload["businessDate"] == "2026-12-11"
        assert payload["devices"] == 1

    def test_missing_status_table_is_an_error(self, silver_catalog) -> None:
        with pytest.raises(C.SilverError):
            av.materialize(silver_catalog, business_date=DAY)

    def test_reads_from_status_table_when_rows_not_given(self, silver_catalog) -> None:
        from lakehouse.silver.tables import TABLES, ensure_table, rows_to_arrow, table_arrow_schema

        spec = TABLES["dwd_device_status"]
        table = ensure_table(silver_catalog, spec)
        source_rows = [status("DEV1", 0), status("DEV1", 5)]
        arrow = rows_to_arrow(spec, source_rows, arrow_schema=table_arrow_schema(table))
        table.append(arrow)

        result = av.materialize(silver_catalog, business_date=DAY)
        assert result.status_rows == 2
        assert result.devices == 1
