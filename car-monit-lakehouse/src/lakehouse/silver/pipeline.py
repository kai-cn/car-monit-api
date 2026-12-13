"""Silver 物化管线：Bronze 行 → 标准化 → 版本收敛 → 写 Iceberg。

为什么"重跑幂等"要按分区覆盖写，而不是 append
--------------------------------------------
Silver 的语义是"每个 `event_id` 一行当前状态"（见 `versioning`）。如果按批 append，
同一批重跑一次就会多出一份相同的行，`Bronze↔Silver` 对账立刻爆差异，而且没有任何
办法区分"重复写入"和"真的多了一条事件"。

所以每次写之前：
1. 读出**受影响业务日**的现有行；
2. 与本次新算出的行**一起**做版本收敛（迟到/乱序靠这一步兜住）；
3. 用 `overwrite(business_date = d)` 把这一天的分区整体换成收敛结果。

这样"同输入重跑"得到逐字节相同的分区（内容不变时连快照都不新增），
而"迟到数据补进来"也能正确地把旧版本换成新版本。

DELETE 只写墓碑
--------------
`is_deleted=true` 的行保留在表里，不物理删除：Gold 重算受影响分区时需要知道
"这里原本有一条、现在没了"，物理删掉会让重算把它当成"从未存在过"，指标凭空少一块。
"""

from __future__ import annotations

import json
import time
from dataclasses import dataclass, field
from datetime import date
from typing import Any, Callable, Iterable, Mapping, Sequence

from pyiceberg.catalog import Catalog
from pyiceberg.expressions import EqualTo
from pyiceberg.table import Table

from ..logging import get_logger
from ..registry import Registry, load_registry
from . import common as C
from .standardize import BronzeRecord, Standardizer
from .tables import (
    TABLES,
    TableSpec,
    ensure_silver_tables,
    rows_to_arrow,
    table_arrow_schema,
)
from .versioning import merge

log = get_logger("lakehouse.silver.pipeline")


@dataclass
class SilverRunResult:
    """一次 Silver 物化的结果。`written` 是**落表后**的行数，不是输入行数。"""

    business_dates: tuple[date, ...] = ()
    tables: dict[str, int] = field(default_factory=dict)
    read: int = 0
    written: int = 0
    unchanged: int = 0
    tombstones: int = 0
    rejected: tuple[dict[str, Any], ...] = ()
    superseded: int = 0
    conflicts: int = 0
    unknown_version: int = 0
    elapsed_s: float = 0.0

    @property
    def ok(self) -> bool:
        return not self.rejected

    def as_dict(self) -> dict[str, Any]:
        return {
            "businessDates": [d.isoformat() for d in self.business_dates],
            "read": self.read,
            "written": self.written,
            "unchanged": self.unchanged,
            "tombstones": self.tombstones,
            "rejected": len(self.rejected),
            "superseded": self.superseded,
            "conflicts": self.conflicts,
            "unknownVersion": self.unknown_version,
            "tables": dict(self.tables),
            "elapsedSeconds": round(self.elapsed_s, 3),
        }


def _fingerprint(rows: Iterable[Mapping[str, Any]]) -> list[str]:
    """行集合的确定性指纹：用于判断"这次重跑到底有没有变化"。

    用序列化后的字符串比较而不是 `==` 比 dict：从 Arrow 读回来的 `Decimal`
    与刚算出来的 `Decimal` 标度可能不同（`0.00` vs `0`），但序列化后一致；
    而 `Decimal("0.00") == Decimal("0")` 为真，混用两种比较会出现
    "内容不同却判成相同"的漏写。
    """

    return sorted(
        json.dumps(dict(row), ensure_ascii=False, sort_keys=True, default=str) for row in rows
    )


class SilverPipeline:
    """Silver 物化。构造时不建表，`run` 只建本次真正要写的表。"""

    def __init__(
        self,
        catalog: Catalog,
        *,
        registry: Registry | None = None,
        protector: Any = None,
        tokenizer: Any = None,
        dimensions: Mapping[str, Sequence[Mapping[str, Any]]] | None = None,
        bronze_table: Table | None = None,
        standardizer: Standardizer | None = None,
        clock: Callable[[], float] = time.time,
    ) -> None:
        self.catalog = catalog
        self.registry = registry or load_registry()
        self.protector = protector
        self.tokenizer = tokenizer
        self.standardizer = standardizer or Standardizer(
            registry=self.registry, tokenizer=tokenizer, dimensions=dimensions
        )
        self.bronze_table = bronze_table
        self._clock = clock

    # ------------------------------------------------------------------
    def run(
        self,
        rows: Iterable[Mapping[str, Any]] | None = None,
        business_date: date | None = None,
        limit: int | None = None,
    ) -> SilverRunResult:
        """物化一批 Bronze 行；`rows=None` 时从 Bronze 表按业务日读。

        `rows` 给的是 **Bronze 行**（列名同 `schema.COLUMNS`）：`payload` 是 dict
        或 `payload_cipher` 是密文，两种都支持。给 dict 是为了让单测/fixture 不必
        先造一张 Bronze 表。
        """

        started = self._clock()
        source_rows = (
            list(rows) if rows is not None else self._read_bronze(business_date, limit)
        )

        result = SilverRunResult(read=len(source_rows))
        grouped: dict[str, list[dict[str, Any]]] = {}
        rejected: list[dict[str, Any]] = []

        for raw in source_rows:
            try:
                record = BronzeRecord.from_row(raw, protector=self.protector)
                table_name, row = self.standardizer.build(record)
            except C.SilverError as exc:
                rejected.append(
                    {
                        "code": exc.code,
                        "message": exc.message,
                        "eventId": raw.get("event_id"),
                        "sourceSystem": raw.get("source_system"),
                        "sourceEventType": raw.get("source_event_type"),
                        "detail": exc.detail,
                    }
                )
                continue
            if business_date is not None and row.get("business_date") != business_date:
                # 显式指定了业务日就只写这一天；否则会把别的分区顺手改掉
                continue
            grouped.setdefault(table_name, []).append(row)

        result.rejected = tuple(rejected)
        if not grouped:
            result.elapsed_s = self._clock() - started
            return result

        tables = ensure_silver_tables(self.catalog, only=list(grouped))
        touched: set[date] = set()
        for table_name in sorted(grouped):
            spec = TABLES[table_name]
            table = tables[table_name]
            written, unchanged, stats = self._write_table(
                spec, table, grouped[table_name]
            )
            result.tables[table_name] = written
            result.written += written
            result.unchanged += unchanged
            result.superseded += stats["superseded"]
            result.conflicts += stats["conflicts"]
            result.unknown_version += stats["unknown_version"]
            result.tombstones += stats["tombstones"]
            touched.update(stats["dates"])

        result.business_dates = tuple(sorted(touched))
        result.elapsed_s = self._clock() - started
        log.info("Silver 物化完成", extra=result.as_dict())
        return result

    # ------------------------------------------------------------------
    def _read_bronze(
        self, business_date: date | None, limit: int | None = None
    ) -> list[dict[str, Any]]:
        if self.bronze_table is None:
            raise C.SilverError(
                "PIPELINE",
                "未提供 Bronze 表且没有传入 rows；无法物化 Silver",
            )
        # limit 只能走构造参数（0.12 的 DataScan.limit 是字段不是方法）。
        # 全量 700 万行一次性 to_pylist 会吃掉十几 GB，压测时按行数截断。
        kwargs: dict[str, Any] = {}
        if business_date is not None:
            kwargs["row_filter"] = EqualTo("business_date", business_date)
        if limit:
            kwargs["limit"] = limit
        return self.bronze_table.scan(**kwargs).to_arrow().to_pylist()

    def _write_table(
        self,
        spec: TableSpec,
        table: Table,
        incoming: list[dict[str, Any]],
    ) -> tuple[int, int, dict[str, Any]]:
        """按业务日分区收敛 + 覆盖写；返回 `(写入行数, 未变化行数, 统计)`。"""

        by_date: dict[date, list[dict[str, Any]]] = {}
        for row in incoming:
            by_date.setdefault(row["business_date"], []).append(row)

        written = 0
        unchanged = 0
        superseded = 0
        conflicts = 0
        unknown = 0
        tombstones = 0

        for day in sorted(by_date):
            existing = table.scan(
                row_filter=EqualTo("business_date", day)
            ).to_arrow().to_pylist()
            converged = merge(existing, by_date[day])
            superseded += converged.superseded
            conflicts += converged.conflicts
            unknown += converged.unknown_version

            if _fingerprint(converged.rows) == _fingerprint(existing):
                # 内容一模一样：不写。否则每跑一次就多一个快照，
                # "重跑幂等"在快照数上就露馅了。
                unchanged += len(converged.rows)
                continue

            arrow = rows_to_arrow(
                spec, converged.rows, arrow_schema=table_arrow_schema(table)
            )
            table.overwrite(
                arrow,
                overwrite_filter=EqualTo("business_date", day),
                snapshot_properties={
                    "lakehouse.silver.rows": str(len(converged.rows)),
                    "lakehouse.silver.algorithm": C.ALGORITHM_VERSION,
                    "lakehouse.silver.business_date": day.isoformat(),
                },
            )
            written += len(converged.rows)
            tombstones += sum(1 for row in converged.rows if row.get("is_deleted"))

        return (
            written,
            unchanged,
            {
                "superseded": superseded,
                "conflicts": conflicts,
                "unknown_version": unknown,
                "tombstones": tombstones,
                "dates": set(by_date),
            },
        )


__all__ = ["SilverPipeline", "SilverRunResult"]
