"""维护：快照过期、孤儿清理、小文件合并。"""

from __future__ import annotations

import os
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

import pytest

from lakehouse.config import WriterConfig
from lakehouse.maintenance import (
    MaintenanceError,
    compact_partition,
    compaction_plan,
    expire_snapshots,
    plan_orphans,
    plan_snapshots,
    remove_orphans,
    spark_compaction_sql,
)
from lakehouse.writer import BronzeWriter

from .conftest import base_event, build_pipeline, make_message


def _write_batches(cfg, table, batches: int = 3, rows_per_batch: int = 2) -> None:
    pipeline, _ = build_pipeline(cfg, table, [])
    writer = BronzeWriter(table, cfg.writer)
    offset = 0
    for _ in range(batches):
        batch = []
        for _ in range(rows_per_batch):
            row = pipeline._handle(make_message(base_event(), offset=offset))  # noqa: SLF001
            assert row is not None
            batch.append(row)
            offset += 1
        writer.write(batch, {("traffic.raw.v1", 0): offset})


class TestSnapshots:
    def test_plan_keeps_last_n(self, cfg, table) -> None:
        _write_batches(cfg, table, batches=4)
        plan = plan_snapshots(
            table,
            older_than_days=0,
            retain_last=2,
            now=datetime.now(timezone.utc) + timedelta(seconds=1),
        )
        assert plan.total == 4
        assert len(plan.keep) == 2
        assert len(plan.expire) == 2

    def test_expire_is_dry_run_by_default(self, cfg, table) -> None:
        _write_batches(cfg, table, batches=3)
        before = len(table.snapshots())
        result = expire_snapshots(table, older_than_days=0, retain_last=1, execute=False)
        assert result["executed"] is False
        assert len(table.snapshots()) == before

    def test_expire_execute_reduces_snapshots(self, cfg, table) -> None:
        _write_batches(cfg, table, batches=4)
        result = expire_snapshots(table, older_than_days=0, retain_last=1, execute=True)
        assert result["executed"] is True
        table.refresh()
        assert len(table.snapshots()) <= 2
        # 数据不能少
        assert table.scan().to_arrow().num_rows == 8


class TestOrphans:
    def test_stray_file_is_found_and_removed(self, cfg, table) -> None:
        _write_batches(cfg, table, batches=1)
        location = table.location().replace("file://", "")
        stray = Path(location) / "data" / "event_time_day=2026-12-11" / "stray.parquet"
        stray.parent.mkdir(parents=True, exist_ok=True)
        stray.write_bytes(b"orphan")
        old = (datetime.now(timezone.utc) - timedelta(days=10)).timestamp()
        os.utime(stray, (old, old))

        plan = plan_orphans(table, min_age_days=7)
        assert any(item["path"].endswith("stray.parquet") for item in plan["orphans"])

        result = remove_orphans(table, min_age_days=7, execute=True)
        assert result["removed"] == 1
        assert not stray.exists()

    def test_recent_file_is_not_orphan(self, cfg, table) -> None:
        _write_batches(cfg, table, batches=1)
        location = table.location().replace("file://", "")
        fresh = Path(location) / "data" / "event_time_day=2026-12-11" / "fresh.parquet"
        fresh.parent.mkdir(parents=True, exist_ok=True)
        fresh.write_bytes(b"new")
        plan = plan_orphans(table, min_age_days=7)
        assert not any(item["path"].endswith("fresh.parquet") for item in plan["orphans"])


class TestCompaction:
    def test_plan_detects_small_files(self, cfg, table) -> None:
        _write_batches(cfg, table, batches=4, rows_per_batch=1)
        plan = compaction_plan(table, min_files=3, target_bytes=268435456)
        assert plan["candidates"] >= 1
        assert plan["plan"][0]["files"] >= 3

    def test_execute_requires_exclusive(self, cfg, table) -> None:
        _write_batches(cfg, table, batches=1)
        with pytest.raises(MaintenanceError):
            compact_partition(table, day=date(2026, 12, 11), execute=True, exclusive=False)

    def test_dry_run_reports_without_changes(self, cfg, table) -> None:
        _write_batches(cfg, table, batches=2)
        before = len(table.snapshots())
        plan = compact_partition(table, day=date(2026, 12, 11), execute=False)
        assert plan["rows"] == 4
        assert plan["executed"] is False
        assert len(table.snapshots()) == before

    def test_execute_merges_files(self, cfg, table) -> None:
        _write_batches(cfg, table, batches=4, rows_per_batch=1)
        files_before = len(table.inspect.files().to_pylist())
        assert files_before >= 4

        result = compact_partition(table, day=date(2026, 12, 11), execute=True, exclusive=True)
        assert result["executed"] is True
        table.refresh()
        files_after = len(table.inspect.files().to_pylist())
        assert files_after < files_before
        assert table.scan().to_arrow().num_rows == 4

    def test_compaction_carries_forward_kafka_checkpoint(self, cfg, table) -> None:
        from lakehouse.offsets import latest_batch, offsets_from_table

        _write_batches(cfg, table, batches=3, rows_per_batch=1)
        before = offsets_from_table(table)
        assert before == {("traffic.raw.v1", 0): 3}

        compact_partition(table, day=date(2026, 12, 11), execute=True, exclusive=True)
        table.refresh()
        assert offsets_from_table(table) == before
        assert latest_batch(table)["offsets"] == before
        assert latest_batch(table)["batchId"]

    def test_spark_sql_mentions_procedures(self) -> None:
        sql = spark_compaction_sql()
        assert any("rewrite_data_files" in line for line in sql)
        assert any("rewrite_manifests" in line for line in sql)
        assert any("expire_snapshots" in line for line in sql)
