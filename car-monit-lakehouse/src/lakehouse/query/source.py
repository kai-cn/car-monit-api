"""查询 API 的取数层：Iceberg 直读 + 过滤下推。

为什么不走 Trino
----------------
设计上热查询走 StarRocks、冷查询走 Trino。当前两套都还没部署，而"没有入口"
比"入口慢"严重得多，所以这里先直读 Iceberg 把接口跑通，并在 ``meta.source``
里如实标 ``CACHE``/``degraded``——不让调用方误以为这是设计路径的延迟。

直读的代价要说清楚：**排序与去重发生在内存里**，不是数据库。所以每个接口都
必须带时间窗（``envelope.MAX_SPAN`` 兜底），且分页用 keyset 而不是 offset。
大结果集请走导出（``/api/v1/lake/exports``），那条路会落 OBS 给签名 URL。
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import date, datetime
from typing import Any, Iterable, Mapping, Sequence

import pyarrow as pa
import pyarrow.compute as pc
from pyiceberg.catalog import Catalog
from pyiceberg.exceptions import NoSuchTableError
from pyiceberg.expressions import (
    And,
    EqualTo,
    GreaterThanOrEqual,
    IsNull,
    LessThan,
    Or,
)

from ..query.envelope import ApiError, too_broad, unavailable
from ..logging import get_logger

log = get_logger("lakehouse.query.source")

SILVER_NS = "lh_silver"
GOLD_NS = "lh_gold"


@dataclass(frozen=True)
class TableRef:
    namespace: str
    name: str

    @property
    def identifier(self) -> str:
        return f"{self.namespace}.{self.name}"


def _alive() -> Any:
    """``is_deleted`` 为 null 或 false 都算存活。

    只用 ``NotEqualTo("is_deleted", True)`` 是不够的：Iceberg 里 ``null != true``
    求值为 null，不满足谓词——于是"还没被标删"的行会被整片过滤掉，
    表现为"数据明明写进去了却查不到"。
    """

    return Or(IsNull("is_deleted"), EqualTo("is_deleted", False))


def _current() -> Any:
    return Or(IsNull("is_current"), EqualTo("is_current", True))


def alive_filter(*extra: Any) -> Any:
    parts = [_alive(), _current(), *extra]
    parts = [p for p in parts if p is not None]
    return parts[0] if len(parts) == 1 else And(*parts)


class IcebergSource:
    """按表名读 Iceberg，统一处理"表不存在"的语义。"""

    def __init__(self, catalog: Catalog) -> None:
        self.catalog = catalog

    def has_table(self, ref: TableRef) -> bool:
        try:
            self.catalog.load_table(ref.identifier)
            return True
        except NoSuchTableError:
            return False
        except Exception as exc:  # noqa: BLE001 - 元数据/网络错误不能伪装成表不存在
            raise unavailable(f"读取 {ref.identifier} 元数据失败：{exc}") from exc

    def require(self, ref: TableRef) -> Any:
        try:
            return self.catalog.load_table(ref.identifier)
        except Exception as exc:  # noqa: BLE001
            raise unavailable(
                f"{ref.identifier} 尚未产出（{exc}）。这不是空结果——"
                "该主题还没有数据写入，请检查上游物化是否已跑过"
            ) from exc

    def scan(
        self,
        ref: TableRef,
        *,
        row_filter: Any = None,
        columns: Sequence[str] | None = None,
    ) -> pa.Table:
        table = self.require(ref)
        kwargs: dict[str, Any] = {}
        if row_filter is not None:
            kwargs["row_filter"] = row_filter
        if columns:
            kwargs["selected_fields"] = tuple(columns)
        try:
            return table.scan(**kwargs).to_arrow()
        except Exception as exc:  # noqa: BLE001
            raise unavailable(f"扫描 {ref.identifier} 失败：{exc}") from exc

    def rows(
        self,
        ref: TableRef,
        *,
        row_filter: Any = None,
        columns: Sequence[str] | None = None,
        max_rows: int = 100_000,
    ) -> list[dict[str, Any]]:
        """流式读取并限制单次请求物化到内存的行数。

        不能先 to_arrow().to_pylist() 再检查大小：那时内存峰值已经发生。
        超限返回 413，不允许悄悄截断，否则 API 会把不完整数据伪装成完整结果。
        """

        table = self.require(ref)
        kwargs: dict[str, Any] = {}
        if row_filter is not None:
            kwargs["row_filter"] = row_filter
        if columns:
            kwargs["selected_fields"] = tuple(columns)
        if max_rows < 0:
            raise ValueError("max_rows 不能为负")
        try:
            reader = table.scan(**kwargs).to_arrow_batch_reader()
            result: list[dict[str, Any]] = []
            for batch in reader:
                result.extend(batch.to_pylist())
                if len(result) > max_rows:
                    raise too_broad(
                        f"{ref.identifier} 匹配行数超过单次查询上限 {max_rows}；"
                        "请缩小时间窗或使用异步导出/Trino 查询"
                    )
            return result
        except ApiError:
            raise
        except Exception as exc:  # noqa: BLE001
            raise unavailable(f"扫描 {ref.identifier} 失败：{exc}") from exc


# ---------------------------------------------------------------------------
# 排序 / 分页
# ---------------------------------------------------------------------------
def sort_rows(
    rows: Iterable[Mapping[str, Any]],
    keys: Sequence[tuple[str, bool]],
) -> list[dict[str, Any]]:
    """按 ``[(列, 是否降序)]`` 多键排序，**NULL 永远排最后**。

    实现上从最次要的键往前逐轮稳定排序（Python 的 sort 是稳定的），
    而不是拼一个复合 key：复合 key 里混升降序要包一层取反对象，
    一旦某列是 None，``None < None`` 直接 TypeError。
    每轮把 NULL 摘出来再拼回尾部，升降序都成立。
    """

    out = list(rows)
    for name, desc in reversed(keys):
        present = [r for r in out if r.get(name) is not None]
        missing = [r for r in out if r.get(name) is None]
        present.sort(key=lambda r: r.get(name), reverse=desc)
        out = [*present, *missing]
    return out


def apply_cursor(
    rows: Sequence[Mapping[str, Any]],
    cursor: Sequence[Any] | None,
    keys: Sequence[tuple[str, bool]],
) -> list[Mapping[str, Any]]:
    """keyset 分页：丢掉"严格排在游标之后"的行。

    不能用 ``rows.index(cursor_row)``：游标行本身可能已被下游删除，
    那样会整页丢光。只比排序键，不依赖行还在。
    """

    if not cursor:
        return list(rows)
    return [row for row in rows if _after(row, cursor, keys)]


def _after(row: Mapping[str, Any], cursor: Sequence[Any], keys: Sequence[tuple[str, bool]]) -> bool:
    for (name, desc), expected in zip(keys, cursor):
        actual = row.get(name)
        if expected is None:
            # 游标落在 NULL 区（NULL 排最后）→ 后面不会再有非 NULL 行
            return False
        if actual is None:
            return False
        if actual == expected:
            continue
        return actual < expected if desc else actual > expected
    return False  # 排序键完全相等：视为同一行，跳过


def page(
    rows: Sequence[Mapping[str, Any]],
    *,
    size: int,
    keys: Sequence[tuple[str, bool]],
) -> tuple[list[Mapping[str, Any]], str | None]:
    """切一页并给出下一页游标。多取一条用来判断"还有没有"。"""

    if len(rows) <= size:
        return list(rows), None
    head = list(rows[:size])
    last = head[-1]
    # 末行的排序键里有 NULL 就没法做 keyset（NULL 区无法用 ">" 续读），
    # 直接收尾比给一个会重复返回同一页的游标好。
    values = [last.get(name) for name, _ in keys]
    if any(v is None for v in values):
        return head, None
    from .envelope import encode_cursor

    return head, encode_cursor(values)


# ---------------------------------------------------------------------------
# 常用过滤条件
# ---------------------------------------------------------------------------
def time_range(column: str, start: datetime, end: datetime) -> Any:
    return And(GreaterThanOrEqual(column, start), LessThan(column, end))


def business_date_in(dates: Sequence[date]) -> Any:
    """按业务日裁剪。分区列是 ``business_date``，这是唯一能让扫描量降下来的谓词。"""

    from pyiceberg.expressions import In

    if not dates:
        return None
    return In("business_date", list(dates))
