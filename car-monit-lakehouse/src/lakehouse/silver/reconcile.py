"""Bronze ↔ Silver 覆盖对账：一条 Bronze 事件到底有没有进 Silver。

为什么单独一个模块而不是改 `lakehouse/reconcile.py`
--------------------------------------------------
`reconcile.py` 是 Bronze 位点连续性对账（Kafka offset 有没有断），它是 T-05/T-09
都在依赖的稳定实现，写域表明确列了"禁止改动"。Silver 段的对账问的是另一个问题
——**行数守恒**——换一个入口比在一个文件里塞两种口径安全。

为什么按 `(来源, 表)` 比"去重事件数"而不是比行
--------------------------------------------
Bronze 是 append-only：同一条事件可能有多条投递（重复、补数、REPAIR）。
Silver 是"一个 `event_id` 一行"。所以正确的等式是：

    Bronze 的 COUNT(DISTINCT event_id)  ==  Silver 的行数

直接比行数会把"重复投递被正确吸收"误报成缺口，那种对账没人会看第二次。

差异怎么归因
------------
- `bronze > silver`：**未物化**。可能原因：Silver 作业没跑那一天、行被拒收
  （`DQ-001/002/006`）、映射缺失。`rejected` 参数可把已知拒收数抵扣掉，
  剩下的才是真缺口。
- `silver > bronze`：**多出来的行**。通常是把 `business_date` 算错（时区边界）
  或事件 ID 撞了。这一类比"少行"更危险：多出来的行会被 Gold 当成真实流量。

未知差异 = 验收失败（T-15）。所以 `ok` 要求每一张表的差异都为 0，
不设"容忍比例"——0.01% 是 T-09 的**观测值**，不是允许漏数的额度。
"""

from __future__ import annotations

import json
from dataclasses import dataclass, field
from datetime import date
from typing import Any, Iterable, Mapping, Sequence

import pyarrow.compute as pc
from pyiceberg.catalog import Catalog
from pyiceberg.exceptions import NoSuchTableError
from pyiceberg.expressions import And, GreaterThanOrEqual, LessThanOrEqual
from pyiceberg.table import Table

from ..logging import get_logger
from .tables import SOURCE_TABLE

log = get_logger("lakehouse.silver.reconcile")

#: 逐条列出缺失事件 ID 的行数上限。超过就只报计数：
#: 一天 1 亿行时把 ID 全塞进 Python set 会先把对账作业自己 OOM 掉。
MISSING_SAMPLE_LIMIT = 2_000_000
#: 每张表最多列多少个缺失样本（够定位问题即可）。
MISSING_SAMPLE_SIZE = 20


@dataclass
class TableCoverage:
    table: str
    bronze_rows: int = 0
    bronze_events: int = 0
    silver_rows: int = 0
    tombstones: int = 0
    rejected: int = 0
    missing_sample: tuple[str, ...] = ()

    @property
    def missing(self) -> int:
        """未物化事件数（扣掉已登记拒收）。"""

        return self.bronze_events - self.silver_rows - self.rejected

    @property
    def surplus(self) -> int:
        return max(self.silver_rows + self.rejected - self.bronze_events, 0)

    @property
    def ratio(self) -> float:
        if self.bronze_events == 0:
            return 0.0
        return abs(self.missing) / self.bronze_events

    @property
    def ok(self) -> bool:
        return self.missing == 0

    def as_dict(self) -> dict[str, Any]:
        return {
            "table": self.table,
            "bronzeRows": self.bronze_rows,
            "bronzeEvents": self.bronze_events,
            "silverRows": self.silver_rows,
            "tombstones": self.tombstones,
            "rejected": self.rejected,
            "missing": self.missing,
            "surplus": self.surplus,
            "ratio": round(self.ratio, 6),
            "missingSample": list(self.missing_sample),
        }


@dataclass
class SilverReconcileReport:
    start: date
    end: date
    tables: list[TableCoverage] = field(default_factory=list)
    unmapped_sources: dict[str, int] = field(default_factory=dict)
    scanned_bronze_rows: int = 0
    notes: list[str] = field(default_factory=list)

    @property
    def missing_total(self) -> int:
        return sum(t.missing for t in self.tables)

    @property
    def surplus_total(self) -> int:
        return sum(t.surplus for t in self.tables)

    @property
    def bronze_events(self) -> int:
        return sum(t.bronze_events for t in self.tables)

    @property
    def ok(self) -> bool:
        return (
            self.missing_total == 0
            and self.surplus_total == 0
            and not self.unmapped_sources
        )

    def as_dict(self) -> dict[str, Any]:
        return {
            "start": self.start.isoformat(),
            "end": self.end.isoformat(),
            "ok": self.ok,
            "scannedBronzeRows": self.scanned_bronze_rows,
            "bronzeEvents": self.bronze_events,
            "missing": self.missing_total,
            "surplus": self.surplus_total,
            "unmappedSources": dict(self.unmapped_sources),
            "notes": list(self.notes),
            "detail": [t.as_dict() for t in self.tables],
        }

    def to_json(self) -> str:
        return json.dumps(self.as_dict(), ensure_ascii=False, indent=2)

    def to_markdown(self) -> str:
        lines = [
            f"# Bronze↔Silver 对账 {self.start.isoformat()} ~ {self.end.isoformat()}",
            "",
            f"- 结论：**{'通过' if self.ok else '存在差异'}**",
            f"- Bronze 扫描行数：{self.scanned_bronze_rows}",
            f"- Bronze 去重事件数：{self.bronze_events}",
            f"- 未物化：{self.missing_total}｜多出行：{self.surplus_total}",
            "",
            "| 表 | Bronze 行 | Bronze 事件 | Silver 行 | 墓碑 | 拒收 | 未物化 | 多出 |",
            "|---|---:|---:|---:|---:|---:|---:|---:|",
        ]
        for t in sorted(self.tables, key=lambda x: x.table):
            lines.append(
                f"| {t.table} | {t.bronze_rows} | {t.bronze_events} | {t.silver_rows} | "
                f"{t.tombstones} | {t.rejected} | {t.missing} | {t.surplus} |"
            )
        if self.unmapped_sources:
            lines += ["", "## 未映射来源（Bronze 有、SOURCE_TABLE 没有）", ""]
            for key, count in sorted(self.unmapped_sources.items()):
                lines.append(f"- `{key}`：{count} 条")
        if self.notes:
            lines += ["", "## 说明", ""]
            lines.extend(f"- {note}" for note in self.notes)
        return "\n".join(lines) + "\n"


def _bronze_counts(
    table: Table,
    start: date,
    end: date,
    *,
    sample: bool,
    max_rows: int,
) -> tuple[dict[str, tuple[int, int, tuple[str, ...]]], dict[str, int], int]:
    """→ `({表: (行数, 去重事件数, 缺失样本)}, {未映射来源: 条数}, 扫描行数)`。

    用 Arrow 的 `count_distinct` 而不是 Python `set`：一天 1 亿行时 set 会先把
    对账作业自己 OOM 掉，而对账作业挂了比"少报一个缺口"更糟。
    """

    predicate = And(
        GreaterThanOrEqual("business_date", start),
        LessThanOrEqual("business_date", end),
    )
    scan = table.scan(
        row_filter=predicate,
        selected_fields=("event_id", "source_system", "source_event_type"),
    )
    frames: dict[str, list[Any]] = {}
    unmapped: dict[str, int] = {}
    scanned = 0

    for batch in scan.to_arrow_batch_reader():
        scanned += batch.num_rows
        if scanned > max_rows:
            raise ValueError(f"Bronze 扫描行数超过上限 {max_rows}，请缩小日期范围")
        systems = batch.column("source_system").to_pylist()
        types = batch.column("source_event_type").to_pylist()
        ids = batch.column("event_id")
        # 按来源分组后一次性交给 pyarrow 去重，避免逐行 Python 循环
        buckets: dict[str, list[int]] = {}
        for index, key in enumerate(zip(systems, types)):
            source = f"{key[0]}.{key[1]}"
            target = SOURCE_TABLE.get(source)
            if target is None:
                unmapped[source] = unmapped.get(source, 0) + 1
                continue
            buckets.setdefault(target, []).append(index)
        for target, indices in buckets.items():
            frames.setdefault(target, []).append(ids.take(indices))

    out: dict[str, tuple[int, int, tuple[str, ...]]] = {}
    for target, chunks in frames.items():
        import pyarrow as pa

        pieces: list[Any] = []
        for chunk in chunks:
            # `take` 返回 Array、`column` 返回 ChunkedArray，两种都要接
            pieces.extend(chunk.chunks if hasattr(chunk, "chunks") else [chunk])
        merged = pa.chunked_array(pieces)
        distinct = int(pc.count_distinct(merged).as_py())
        sample_ids: tuple[str, ...] = ()
        if sample and distinct <= MISSING_SAMPLE_LIMIT:
            sample_ids = tuple(sorted(set(merged.to_pylist()))[:MISSING_SAMPLE_SIZE])
        out[target] = (len(merged), distinct, sample_ids)
    return out, unmapped, scanned


def _silver_counts(
    catalog: Catalog,
    table: str,
    start: date,
    end: date,
    *,
    namespace: str = "lh_silver",
) -> tuple[int, int, set[str]]:
    """→ `(行数, 墓碑数, 事件 ID 集合)`；表不存在时返回 `(0, 0, set())`。"""

    try:
        silver = catalog.load_table(f"{namespace}.{table}")
    except NoSuchTableError:
        return 0, 0, set()
    predicate = And(
        GreaterThanOrEqual("business_date", start),
        LessThanOrEqual("business_date", end),
    )
    arrow = silver.scan(
        row_filter=predicate, selected_fields=("event_id", "is_deleted")
    ).to_arrow()
    ids = set(arrow.column("event_id").to_pylist()) if arrow.num_rows else set()
    deleted = (
        int(pc.sum(pc.cast(arrow.column("is_deleted"), "int64")).as_py() or 0)
        if arrow.num_rows
        else 0
    )
    return arrow.num_rows, deleted, ids


def reconcile_silver(
    bronze: Table,
    *,
    catalog: Catalog,
    start: date,
    end: date,
    rejected: Mapping[str, int] | None = None,
    sample_missing: bool = True,
    max_rows: int = 20_000_000,
) -> SilverReconcileReport:
    """比对 Bronze 去重事件数与 Silver 行数。

    `rejected` 给的是"这一天被 DQ 规则拒收的事件数（按表）"：它们**不该**出现在
    Silver 里，所以要从缺口里扣掉。没有这份登记时，拒收和真缺口无法区分——
    这正是 `pipeline.rejected` 要落 DLQ 而不是只打日志的原因。
    """

    bronze_counts, unmapped, scanned = _bronze_counts(
        bronze, start, end, sample=sample_missing, max_rows=max_rows
    )
    rejected = dict(rejected or {})
    report = SilverReconcileReport(
        start=start, end=end, unmapped_sources=unmapped, scanned_bronze_rows=scanned
    )

    for table, (rows, distinct, sample_ids) in sorted(bronze_counts.items()):
        silver_rows, tombstones, silver_ids = _silver_counts(catalog, table, start, end)
        coverage = TableCoverage(
            table=table,
            bronze_rows=rows,
            bronze_events=distinct,
            silver_rows=silver_rows,
            tombstones=tombstones,
            rejected=rejected.get(table, 0),
        )
        if sample_ids:
            coverage.missing_sample = tuple(
                event_id for event_id in sample_ids if event_id not in silver_ids
            )[:MISSING_SAMPLE_SIZE]
        report.tables.append(coverage)

    # 反向检查：Silver 有、Bronze 窗口内没有的表（跨日写错或事件 ID 撞了）
    for table in sorted(set(SOURCE_TABLE.values())):
        if any(t.table == table for t in report.tables):
            continue
        silver_rows, tombstones, _ = _silver_counts(catalog, table, start, end)
        if silver_rows:
            report.tables.append(
                TableCoverage(table=table, silver_rows=silver_rows, tombstones=tombstones)
            )
            report.notes.append(
                f"{table}: Silver 有 {silver_rows} 行，但 Bronze 窗口内没有对应来源"
            )

    if rejected:
        report.notes.append(
            "已按 rejected 参数抵扣拒收："
            + ", ".join(f"{k}={v}" for k, v in sorted(rejected.items()))
        )

    log.info("Bronze↔Silver 对账完成", extra=report.as_dict())
    return report


__all__ = [
    "MISSING_SAMPLE_LIMIT",
    "MISSING_SAMPLE_SIZE",
    "SilverReconcileReport",
    "TableCoverage",
    "reconcile_silver",
]
