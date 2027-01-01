"""位点：编码、从快照恢复、批次幂等集合。"""

from __future__ import annotations

from datetime import datetime

from lakehouse import offsets as om
from lakehouse.config import WriterConfig
from lakehouse.writer import BronzeWriter

from .conftest import build_pipeline, make_message, base_event


def test_encode_decode_roundtrip() -> None:
    data = {("traffic.raw.v1", 0): 101, ("traffic.raw.v1", 1): 7, ("other", 3): 0}
    text = om.encode_offsets(data)
    assert '"0":101' in text
    assert om.decode_offsets(text) == data


def test_encode_is_stable() -> None:
    a = om.encode_offsets({("t", 1): 2, ("t", 0): 1})
    b = om.encode_offsets({("t", 0): 1, ("t", 1): 2})
    assert a == b


def test_decode_garbage_returns_empty() -> None:
    assert om.decode_offsets("not json") == {}
    assert om.decode_offsets(None) == {}
    assert om.decode_offsets('{"t": "bad"}') == {}


def test_offsets_from_table_uses_latest_snapshot(cfg, table) -> None:
    pipeline, _ = build_pipeline(cfg, table, [])
    writer = BronzeWriter(table, cfg.writer)
    row = pipeline._handle(make_message(base_event(), offset=0))  # noqa: SLF001
    writer.write([row], {("traffic.raw.v1", 0): 1})
    assert om.offsets_from_table(table) == {("traffic.raw.v1", 0): 1}

    row2 = pipeline._handle(make_message(base_event(), offset=1))  # noqa: SLF001
    writer.write([row2], {("traffic.raw.v1", 0): 2})
    assert om.offsets_from_table(table) == {("traffic.raw.v1", 0): 2}


def test_batch_ids_contains_committed(cfg, table) -> None:
    pipeline, _ = build_pipeline(cfg, table, [])
    writer = BronzeWriter(table, cfg.writer)
    row = pipeline._handle(make_message(base_event(), offset=0))  # noqa: SLF001
    result = writer.write([row], {("t", 0): 1})
    assert result.batch_id in om.batch_ids(table)


def test_latest_batch_shape(cfg, table) -> None:
    pipeline, _ = build_pipeline(cfg, table, [])
    writer = BronzeWriter(table, cfg.writer)
    row = pipeline._handle(make_message(base_event(), offset=0))  # noqa: SLF001
    writer.write([row], {("t", 0): 1})
    latest = om.latest_batch(table)
    assert latest["rows"] == "1"
    assert latest["offsets"] == {("t", 0): 1}


def test_merge_takes_max() -> None:
    merged = om.merge_offsets({("t", 0): 5}, {("t", 0): 9, ("t", 1): 1})
    assert merged == {("t", 0): 9, ("t", 1): 1}


def test_offsets_from_table_merges_recent_snapshots(cfg, table) -> None:
    """并发重试可能把较低位点写进新快照，汇总必须按分区取最近快照最大值。"""
    from lakehouse import schema

    pipeline, _ = build_pipeline(cfg, table, [])
    writer = BronzeWriter(table, cfg.writer)
    row = pipeline._handle(make_message(base_event(), offset=0))  # noqa: SLF001
    writer.write([row], {("t", 0): 5, ("t", 1): 3})
    # 模拟基于旧快照的属性提交：分区 0 回退到 2、缺分区 1
    table.append(
        schema.rows_to_arrow([row]),
        snapshot_properties={om.SUMMARY_KEY: om.encode_offsets({("t", 0): 2})},
    )
    assert om.offsets_from_table(table) == {("t", 0): 5, ("t", 1): 3}
    assert om.latest_batch(table)["offsets"] == {("t", 0): 5, ("t", 1): 3}
