"""Bronze 对账：Kafka 位点连续性 + 行数一致性。

对账不依赖外部系统，只看表自己：

- 每个 `(topic, partition, business_date)` 的 offset 区间内，缺了哪些位点 → **缺口**
- `max - min + 1` 与去重后 offset 数之差 → **缺口条数**
- 行数 > 去重 offset 数 → **重复投递**（正常，去重吸收）

这样即使 Kafka 早已过期（分层存储 30 天）、消费者组被重建，仍能回答
"这一天有没有丢数"。`ctl.pre_bronze_gap` 里登记过的缺口由 `tools/unified-platform/
reconcile_bronze.py` 与登记表求差，本模块只负责从湖里算出事实。
"""

from __future__ import annotations

import json
from dataclasses import dataclass, field
from datetime import date, datetime
from typing import Any, Iterable

import pyarrow.compute as pc
from pyiceberg.expressions import And, GreaterThanOrEqual, LessThanOrEqual
from pyiceberg.table import Table

from .logging import get_logger

log = get_logger("lakehouse.reconcile")

MAX_TRACKED_OFFSETS = 2_000_000


@dataclass
class PartitionStats:
    topic: str
    partition: int
    day: date
    rows: int = 0
    duplicates: int = 0
    min_offset: int | None = None
    max_offset: int | None = None
    offsets: set[int] = field(default_factory=set)
    overflow: bool = False

    def add(self, offsets: Iterable[int], rows: int, duplicates: int) -> None:
        self.rows += rows
        self.duplicates += duplicates
        for offset in offsets:
            self.min_offset = offset if self.min_offset is None else min(self.min_offset, offset)
            self.max_offset = offset if self.max_offset is None else max(self.max_offset, offset)
            if len(self.offsets) < MAX_TRACKED_OFFSETS:
                self.offsets.add(offset)
            else:
                self.overflow = True

    @property
    def expected(self) -> int:
        if self.min_offset is None or self.max_offset is None:
            return 0
        return self.max_offset - self.min_offset + 1

    @property
    def missing(self) -> int:
        if self.overflow:
            return 0
        return max(self.expected - len(self.offsets), 0)

    def missing_ranges(self, limit: int = 20) -> list[list[int]]:
        if self.overflow or self.min_offset is None or self.max_offset is None:
            return []
        ranges: list[list[int]] = []
        prev: int | None = None
        for offset in sorted(self.offsets):
            if prev is not None and offset > prev + 1:
                ranges.append([prev + 1, offset - 1])
                if len(ranges) >= limit:
                    return ranges
            prev = offset
        return ranges

    def as_dict(self) -> dict[str, Any]:
        return {
            "topic": self.topic,
            "partition": self.partition,
            "day": self.day.isoformat(),
            "rows": self.rows,
            "duplicates": self.duplicates,
            "minOffset": self.min_offset,
            "maxOffset": self.max_offset,
            "expectedOffsets": self.expected,
            "distinctOffsets": len(self.offsets),
            "missingOffsets": self.missing,
            "missingRanges": self.missing_ranges(),
            "offsetTrackingOverflow": self.overflow,
        }


@dataclass
class ReconcileReport:
    start: date
    end: date
    partitions: list[PartitionStats]
    truncated: bool = False
    scanned_rows: int = 0

    @property
    def missing_total(self) -> int:
        return sum(p.missing for p in self.partitions)

    @property
    def duplicate_total(self) -> int:
        return sum(p.duplicates for p in self.partitions)

    @property
    def ok(self) -> bool:
        return self.missing_total == 0 and not self.truncated

    def as_dict(self) -> dict[str, Any]:
        return {
            "start": self.start.isoformat(),
            "end": self.end.isoformat(),
            "ok": self.ok,
            "truncated": self.truncated,
            "scannedRows": self.scanned_rows,
            "partitions": len(self.partitions),
            "rows": sum(p.rows for p in self.partitions),
            "duplicates": self.duplicate_total,
            "missingOffsets": self.missing_total,
            "detail": [p.as_dict() for p in self.partitions],
        }

    def to_json(self) -> str:
        return json.dumps(self.as_dict(), ensure_ascii=False, indent=2)

    def to_markdown(self) -> str:
        lines = [
            f"# Bronze 对账 {self.start.isoformat()} ~ {self.end.isoformat()}",
            "",
            f"- 结论：**{'通过' if self.ok else '存在缺口'}**",
            f"- 扫描行数：{self.scanned_rows}",
            f"- 分区数：{len(self.partitions)}",
            f"- 重复行：{self.duplicate_total}",
            f"- 缺失位点：{self.missing_total}",
            "",
            "| topic | partition | day | rows | dup | min | max | expected | missing |",
            "|---|---:|---|---:|---:|---:|---:|---:|---:|",
        ]
        for p in sorted(self.partitions, key=lambda x: (x.topic, x.partition, x.day)):
            lines.append(
                f"| {p.topic} | {p.partition} | {p.day} | {p.rows} | {p.duplicates} | "
                f"{p.min_offset} | {p.max_offset} | {p.expected} | {p.missing} |"
            )
        if self.truncated:
            lines.append("")
            lines.append("> 扫描行数超过上限，缺口检测未执行，只做了计数。")
        return "\n".join(lines) + "\n"


def reconcile(
    table: Table,
    start: date,
    end: date,
    *,
    topics: Iterable[str] | None = None,
    max_rows: int = 20_000_000,
) -> ReconcileReport:
    predicate = And(
        GreaterThanOrEqual("business_date", start),
        LessThanOrEqual("business_date", end),
    )
    scan = table.scan(
        row_filter=predicate,
        selected_fields=(
            "kafka_topic",
            "kafka_partition",
            "kafka_offset",
            "business_date",
            "is_duplicate",
        ),
    )
    wanted = set(topics) if topics else None
    groups: dict[tuple[str, int, date], PartitionStats] = {}
    scanned = 0
    truncated = False

    for batch in scan.to_arrow_batch_reader():
        scanned += batch.num_rows
        if scanned > max_rows:
            truncated = True
            break
        topics_col = batch.column("kafka_topic").to_pylist()
        parts_col = batch.column("kafka_partition").to_pylist()
        offs_col = batch.column("kafka_offset").to_pylist()
        days_col = batch.column("business_date").to_pylist()
        dup_col = batch.column("is_duplicate").to_pylist()

        # 先在 arrow 里按 (topic, partition, day) 聚合，避免逐行 Python 循环
        chunk = {
            "topic": topics_col,
            "partition": parts_col,
            "offset": offs_col,
            "day": days_col,
            "dup": [1 if d else 0 for d in dup_col],
        }
        keys = list(zip(topics_col, parts_col, days_col))
        buckets: dict[tuple[str, int, date], list[int]] = {}
        dup_counts: dict[tuple[str, int, date], int] = {}
        for key, offset, dup in zip(keys, offs_col, chunk["dup"]):
            if wanted is not None and key[0] not in wanted:
                continue
            buckets.setdefault(key, []).append(int(offset))
            dup_counts[key] = dup_counts.get(key, 0) + dup
        for key, offsets in buckets.items():
            stats = groups.get(key)
            if stats is None:
                stats = PartitionStats(topic=key[0], partition=int(key[1]), day=key[2])
                groups[key] = stats
            stats.add(offsets, rows=len(offsets), duplicates=dup_counts.get(key, 0))

    report = ReconcileReport(
        start=start,
        end=end,
        partitions=list(groups.values()),
        truncated=truncated,
        scanned_rows=scanned,
    )
    log.info(
        "对账完成",
        extra={
            "start": start.isoformat(),
            "end": end.isoformat(),
            "rows": scanned,
            "missing": report.missing_total,
            "truncated": truncated,
        },
    )
    return report
