"""写入器：快照属性、冲突重试、提交幂等、类型对齐。"""

from __future__ import annotations

import pytest
from pyiceberg.exceptions import CommitFailedException, CommitStateUnknownException
from pyiceberg.table import Table

from lakehouse import offsets as offsets_mod, schema
from lakehouse.catalog import table_name
from lakehouse.config import WriterConfig
from lakehouse.writer import BronzeWriter, WriteFailed

from .conftest import base_event, build_pipeline, make_message


def _row(cfg, table, offset: int = 0) -> dict:
    pipeline, _ = build_pipeline(cfg, table, [])
    msg = make_message(base_event(), offset=offset)
    row = pipeline._handle(msg)  # noqa: SLF001 - 测试直接验单条处理
    assert row is not None
    return row


class TestRowsToArrow:
    def test_required_fields_are_non_nullable(self, cfg, table) -> None:
        arrow = schema.rows_to_arrow([_row(cfg, table)])
        field = arrow.schema.field("ingest_id")
        assert not field.nullable
        assert arrow.num_rows == 1

    def test_empty(self, cfg, table) -> None:
        arrow = schema.rows_to_arrow([])
        assert arrow.num_rows == 0
        assert set(arrow.column_names) == set(schema.COLUMN_NAMES)

    def test_column_order_matches_table(self, cfg, table) -> None:
        arrow = schema.rows_to_arrow([_row(cfg, table)])
        assert arrow.column_names == list(schema.COLUMN_NAMES)


class TestWriter:
    def test_append_records_offsets_and_batch(self, cfg, table) -> None:
        writer = BronzeWriter(table, cfg.writer)
        row = _row(cfg, table)
        result = writer.write([row], {("traffic.raw.v1", 0): 1})
        assert result.rows == 1
        assert result.attempts == 1

        snapshot = table.current_snapshot()
        summary = snapshot.summary.additional_properties
        assert summary[offsets_mod.BATCH_KEY] == result.batch_id
        assert offsets_mod.decode_offsets(summary[offsets_mod.SUMMARY_KEY]) == {
            ("traffic.raw.v1", 0): 1
        }
        assert summary["lakehouse.rows"] == "1"

    def test_empty_rows_no_snapshot(self, cfg, table) -> None:
        writer = BronzeWriter(table, cfg.writer)
        before = len(table.snapshots())
        result = writer.write([], {})
        assert result.rows == 0
        assert len(table.snapshots()) == before

    def test_snapshot_offsets_merge_previous_partitions(self, cfg, table) -> None:
        """多副本各自提交不同分区时，最新快照必须保留其他分区已提交位点（T10）。"""
        writer = BronzeWriter(table, cfg.writer)
        writer.write([_row(cfg, table, offset=0)], {("t", 0): 1})
        writer.write([_row(cfg, table, offset=1)], {("t", 1): 5})
        summary = table.current_snapshot().summary.additional_properties
        assert offsets_mod.decode_offsets(summary[offsets_mod.SUMMARY_KEY]) == {
            ("t", 0): 1,
            ("t", 1): 5,
        }
        assert offsets_mod.offsets_from_table(table) == {("t", 0): 1, ("t", 1): 5}

    def test_retry_on_commit_conflict(self, cfg, table, monkeypatch) -> None:
        calls = {"n": 0}
        original = Table.append

        def flaky(self, df, snapshot_properties=None, branch="main"):  # noqa: ANN001
            calls["n"] += 1
            if calls["n"] == 1:
                raise CommitFailedException("concurrent commit")
            return original(self, df, snapshot_properties=snapshot_properties or {}, branch=branch)

        monkeypatch.setattr(Table, "append", flaky)
        writer = BronzeWriter(
            table, WriterConfig(max_retries=3, retry_backoff_s=0), sleep=lambda _s: None
        )
        result = writer.write([_row(cfg, table)], {("t", 0): 1})
        assert result.attempts == 2
        assert calls["n"] == 2

    def test_unknown_state_but_committed_is_not_rewritten(self, cfg, table, monkeypatch) -> None:
        original = Table.append
        calls = {"n": 0}

        def append_then_lose_response(self, df, snapshot_properties=None, branch="main"):  # noqa: ANN001
            calls["n"] += 1
            original(self, df, snapshot_properties=snapshot_properties or {}, branch=branch)
            raise CommitStateUnknownException("timeout after commit")

        monkeypatch.setattr(Table, "append", append_then_lose_response)
        writer = BronzeWriter(
            table, WriterConfig(max_retries=3, retry_backoff_s=0), sleep=lambda _s: None
        )
        result = writer.write([_row(cfg, table)], {("t", 0): 1})
        assert result.already_committed is True
        assert calls["n"] == 1, "已经落地的批次不得重写"
        assert table.scan().to_arrow().num_rows == 1

    def test_gives_up_after_max_retries(self, cfg, table, monkeypatch) -> None:
        def always_conflict(self, df, snapshot_properties=None, branch="main"):  # noqa: ANN001
            raise CommitFailedException("always")

        monkeypatch.setattr(Table, "append", always_conflict)
        writer = BronzeWriter(
            table, WriterConfig(max_retries=2, retry_backoff_s=0), sleep=lambda _s: None
        )
        with pytest.raises(WriteFailed):
            writer.write([_row(cfg, table)], {("t", 0): 1})

    def test_describe(self, cfg, table) -> None:
        writer = BronzeWriter(table, cfg.writer)
        info = writer.describe()
        assert info["identifier"] == "bronze.bronze_raw_event"
        assert info["columns"] == len(schema.COLUMNS)
        assert table_name(table) == "bronze.bronze_raw_event"
