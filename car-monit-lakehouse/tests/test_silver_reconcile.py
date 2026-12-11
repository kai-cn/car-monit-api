"""Bronze↔Silver 覆盖对账：真跑一遍 ingest → silver → 对账。

对账工具最大的风险是"自己算错了还说通过"，所以这里不用构造好的计数，
而是用真实的 Bronze 表（走 ingest 管线）和真实的 Silver 表（走物化管线），
再故意制造三种差异看它能不能红：

1. 少一行（未物化）→ `missing > 0` 且 `ok is False`；
2. 多一行（事件 ID 撞了 / 跨日写错）→ `surplus > 0`；
3. 已登记拒收 → 抵扣后 `ok is True`（拒收不是缺口）。
"""

from __future__ import annotations

from datetime import date, datetime

import pytest

from lakehouse.silver import reconcile as rec
from lakehouse.silver.pipeline import SilverPipeline
from lakehouse.silver.tables import TABLES, ensure_table, rows_to_arrow, table_arrow_schema

from .conftest import base_event, build_pipeline, make_message, rows
from .test_silver_support import silver_catalog

DAY = date(2026, 12, 11)


def ingest(cfg, table, count: int = 2) -> None:
    # eventId 必须符合契约的 `SYSTEM:EventType:key` 形状，否则会被 Bronze 拒收
    events = [
        base_event(eventId=f"HUAWEI_IOTDA:GantryCapture:k{index}", sourceKey=f"k{index}")
        for index in range(count)
    ]
    messages = [make_message(event, offset=index) for index, event in enumerate(events)]
    pipeline, _ = build_pipeline(cfg, table, messages)
    pipeline.run(max_batches=10, idle_timeout_s=0.2)


def bronze_day(table) -> date:
    stored = rows(table)
    assert stored, "Bronze 里没有行"
    return stored[0]["business_date"]


def materialize(cfg, catalog, table, day: date) -> None:
    """真实路径：Bronze 的 payload 是密文，必须带 protector，否则整批被拒收。"""

    from lakehouse.crypto import PayloadProtector

    pipeline = SilverPipeline(
        catalog,
        bronze_table=table,
        protector=PayloadProtector.from_config(cfg.crypto),
    )
    result = pipeline.run(business_date=day)
    assert result.rejected == (), result.rejected


class TestHappyPath:
    def test_counts_match_after_materialize(self, cfg, table, silver_catalog) -> None:
        ingest(cfg, table, 2)
        day = bronze_day(table)
        materialize(cfg, silver_catalog, table, day)

        report = rec.reconcile_silver(table, catalog=silver_catalog, start=day, end=day)
        assert report.ok is True
        assert report.missing_total == 0 and report.surplus_total == 0
        assert report.bronze_events == 2
        assert [t.silver_rows for t in report.tables] == [2]

    def test_duplicate_delivery_is_not_a_gap(self, cfg, table, silver_catalog) -> None:
        """同一条事件投递两次：Bronze 两行、Silver 一行，对账必须通过。"""

        event = base_event(eventId="HUAWEI_IOTDA:GantryCapture:k1", sourceKey="k1")
        messages = [make_message(event, offset=0), make_message(event, offset=1)]
        pipeline, _ = build_pipeline(cfg, table, messages)
        pipeline.run(max_batches=10, idle_timeout_s=0.2)

        day = bronze_day(table)
        materialize(cfg, silver_catalog, table, day)
        report = rec.reconcile_silver(table, catalog=silver_catalog, start=day, end=day)
        assert report.ok is True
        coverage = report.tables[0]
        assert coverage.bronze_rows == 2
        assert coverage.bronze_events == 1
        assert coverage.silver_rows == 1


class TestMissing:
    def test_nothing_materialized_is_a_gap(self, cfg, table, silver_catalog) -> None:
        ingest(cfg, table, 2)
        day = bronze_day(table)
        report = rec.reconcile_silver(table, catalog=silver_catalog, start=day, end=day)

        assert report.ok is False
        assert report.missing_total == 2
        assert "存在差异" in report.to_markdown()

    def test_missing_sample_lists_the_event_ids(self, cfg, table, silver_catalog) -> None:
        ingest(cfg, table, 2)
        day = bronze_day(table)
        report = rec.reconcile_silver(table, catalog=silver_catalog, start=day, end=day)
        assert report.tables[0].missing_sample
        assert set(report.tables[0].missing_sample) <= {
            "HUAWEI_IOTDA:GantryCapture:k0",
            "HUAWEI_IOTDA:GantryCapture:k1",
        }

    def test_registered_rejections_offset_the_gap(self, cfg, table, silver_catalog) -> None:
        """拒收的事件不该出现在 Silver：登记后差异归零，不再算缺口。"""

        ingest(cfg, table, 2)
        day = bronze_day(table)
        report = rec.reconcile_silver(
            table,
            catalog=silver_catalog,
            start=day,
            end=day,
            rejected={"dwd_gantry_capture": 2},
        )
        assert report.missing_total == 0
        assert report.ok is True
        assert any("rejected" in note for note in report.notes)


class TestSurplus:
    def test_extra_silver_row_is_reported(self, cfg, table, silver_catalog) -> None:
        """Silver 多出来的行比少行更危险：它会被 Gold 当成真实流量。"""

        ingest(cfg, table, 1)
        day = bronze_day(table)
        materialize(cfg, silver_catalog, table, day)

        spec = TABLES["dwd_gantry_capture"]
        silver = ensure_table(silver_catalog, spec)
        extra = silver.scan().to_arrow().to_pylist()[0]
        extra["event_id"] = "ghost"
        silver.append(
            rows_to_arrow(spec, [extra], arrow_schema=table_arrow_schema(silver))
        )

        report = rec.reconcile_silver(table, catalog=silver_catalog, start=day, end=day)
        assert report.ok is False
        assert report.surplus_total == 1

    def test_silver_rows_without_bronze_source_are_flagged(
        self, cfg, table, silver_catalog
    ) -> None:
        """Silver 有数据但 Bronze 窗口内没有该来源：说明分区或业务日算错了。"""

        day = DAY
        spec = TABLES["dwd_station_capture"]
        silver = ensure_table(silver_catalog, spec)
        arrow = rows_to_arrow(
            spec,
            [
                {
                    "event_id": "ghost",
                    "event_type": "STATION_PASS",
                    "source_system": "HUAWEI_IOTDA",
                    "source_event_type": "StationCapture",
                    "source_key": "k",
                    "event_time": datetime(2026, 12, 11, 1, 0),
                    "business_date": day,
                    "ingest_time": datetime(2026, 12, 11, 1, 0),
                    "quality_flags": [],
                    "is_current": True,
                    "is_deleted": False,
                    "load_date": day,
                }
            ],
            arrow_schema=table_arrow_schema(silver),
        )
        silver.append(arrow)

        report = rec.reconcile_silver(table, catalog=silver_catalog, start=day, end=day)
        assert report.ok is False
        assert any("Silver 有" in note for note in report.notes)


class TestReport:
    def test_markdown_has_one_row_per_table(self, cfg, table, silver_catalog) -> None:
        ingest(cfg, table, 2)
        day = bronze_day(table)
        materialize(cfg, silver_catalog, table, day)
        report = rec.reconcile_silver(table, catalog=silver_catalog, start=day, end=day)
        text = report.to_markdown()
        assert "| dwd_gantry_capture |" in text
        assert "通过" in text

    def test_json_is_serialisable(self, cfg, table, silver_catalog) -> None:
        ingest(cfg, table, 1)
        day = bronze_day(table)
        report = rec.reconcile_silver(table, catalog=silver_catalog, start=day, end=day)
        assert '"ok"' in report.to_json()

    def test_scan_limit_raises_instead_of_silently_truncating(
        self, cfg, table, silver_catalog
    ) -> None:
        ingest(cfg, table, 2)
        day = bronze_day(table)
        with pytest.raises(ValueError):
            rec.reconcile_silver(
                table, catalog=silver_catalog, start=day, end=day, max_rows=1
            )

    def test_empty_window_is_ok(self, silver_catalog, table) -> None:
        report = rec.reconcile_silver(
            table, catalog=silver_catalog, start=date(2026, 1, 1), end=date(2026, 1, 2)
        )
        assert report.ok is True
        assert report.tables == []
