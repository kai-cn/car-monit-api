"""对账：缺口识别、重复统计、截断保护。"""

from __future__ import annotations

from datetime import date

from lakehouse.config import WriterConfig
from lakehouse.dedupe import DedupeCache
from lakehouse.reconcile import reconcile
from lakehouse.writer import BronzeWriter

from .conftest import base_event, build_pipeline, make_message


def _write_offsets(cfg, table, offsets: list[int], dedupe: DedupeCache | None = None) -> None:
    pipeline, _ = build_pipeline(cfg, table, [], dedupe=dedupe)
    writer = BronzeWriter(table, cfg.writer)
    batch = []
    for offset in offsets:
        row = pipeline._handle(make_message(base_event(), offset=offset))  # noqa: SLF001
        assert row is not None
        batch.append(row)
    writer.write(batch, {("traffic.raw.v1", 0): max(offsets) + 1})


class TestReconcile:
    def test_no_gap(self, cfg, table) -> None:
        _write_offsets(cfg, table, [0, 1, 2, 3])
        report = reconcile(table, date(2026, 12, 11), date(2026, 12, 11))
        assert report.ok
        assert report.missing_total == 0
        assert report.scanned_rows == 4

    def test_gap_detected(self, cfg, table) -> None:
        _write_offsets(cfg, table, [0, 1, 3, 4])
        report = reconcile(table, date(2026, 12, 11), date(2026, 12, 11))
        assert not report.ok
        assert report.missing_total == 1
        stats = report.partitions[0]
        assert stats.missing_ranges() == [[2, 2]]
        assert stats.expected == 5
        assert stats.min_offset == 0 and stats.max_offset == 4

    def test_multiple_gaps(self, cfg, table) -> None:
        _write_offsets(cfg, table, [0, 3, 4, 9])
        report = reconcile(table, date(2026, 12, 11), date(2026, 12, 11))
        assert report.missing_total == 6  # 1,2 与 5,6,7,8
        assert report.partitions[0].missing_ranges() == [[1, 2], [5, 8]]

    def test_duplicates_counted_not_missing(self, cfg, table) -> None:
        cache = DedupeCache()
        _write_offsets(cfg, table, [0, 1], dedupe=cache)
        _write_offsets(cfg, table, [0, 1], dedupe=cache)  # 重放，同一去重缓存
        report = reconcile(table, date(2026, 12, 11), date(2026, 12, 11))
        assert report.ok
        assert report.scanned_rows == 4
        assert report.duplicate_total == 2

    def test_other_day_ignored(self, cfg, table) -> None:
        _write_offsets(cfg, table, [0, 1])
        report = reconcile(table, date(2026, 12, 12), date(2026, 12, 12))
        assert report.partitions == []
        assert report.ok

    def test_markdown_report_contains_table(self, cfg, table) -> None:
        _write_offsets(cfg, table, [0, 2])
        text = reconcile(table, date(2026, 12, 11), date(2026, 12, 11)).to_markdown()
        assert "Bronze 对账" in text
        assert "traffic.raw.v1" in text
        assert "存在缺口" in text
