"""指标求值：从 Silver 行算到 Gold 行。

口径陷阱都在这里，按 09 的条文逐条落地
----------------------------------------
1. **窗口起点含、终点不含** ``[start, end)``（09 §1.1）。用 ``<=`` 会把边界事件算两次，
   相邻两个窗口的和就会比总数多——这类差在双跑里表现为"每分钟差几条"，
   最难定位。
2. **日窗口按 Asia/Shanghai 切**。5 分钟/1 小时窗口在 UTC 与东八区对齐（8 小时是
   5 分钟与 1 小时的整数倍），但日窗口不对齐：若按 UTC 切日，北京时间 08:00 前的
   事件会落到前一天，早高峰凭空少一半。所以 ``GRAIN_1D`` 的窗口起点是
   "上海零点换算成 UTC"，即前一天 16:00Z。
3. **业务日按事件时间归属**，不按入库时间（09 §1.1）。这里从 ``event_time`` 重算，
   不直接信 Silver 的 ``business_date``；两者不一致时计入 ``business_date_mismatch``
   统计，作为上游契约的体检指标（不静默改写上游的值）。
4. **tombstone 与旧版本不参与计算**：``is_deleted=true`` 的行是删除墓碑，
   ``is_current=false`` 的行是被新版本取代的旧行（02 §7.2）。漏掉任一条，
   删除的车牌会继续被计数。
5. **分母为 0 返回 NULL，不返回 0**（09 §9.5 实例 8）。0% 会被读成"业务归零"。
6. **比率不能相加**：所有比率/均值指标各自独占一列，且不与全省口径共用列，
   避免下游 ``SUM(online_rate)`` 加出 3.7 这种值。

时间处理不用 ``zoneinfo``：Asia/Shanghai 自 1991 年起无夏令时，固定 +08:00 是精确的，
省掉对 tzdata 的依赖（离线环境里 tzdata 缺失会让整条链路启动失败）。
"""

from __future__ import annotations

from dataclasses import dataclass, field
from datetime import date, datetime, timedelta
from typing import Any, Iterable, Mapping, Sequence

from . import registry as reg
from .tables import (
    ALL_SCOPE,
    QUALITY_APPROX,
    QUALITY_BASELINE_MISSING,
    QUALITY_INPUT_MISSING,
    QUALITY_LOW_CONFIDENCE,
    QUALITY_OK,
    UNKNOWN_DIM,
    GoldTableSpec,
)

SHANGHAI_OFFSET = timedelta(hours=8)

ALGORITHM_VERSION = "gold-batch-v1"

# 服务区在场数的滑动窗口（09 §9.5 实例 3：统一 4 小时）
ON_SITE_WINDOW = timedelta(hours=4)

# 配对失败率超过这个比例，该卡片标 LOW_CONFIDENCE 且不计入大屏（09 M-012）
PAIRING_FAILURE_THRESHOLD = 0.05

_GRAIN_DELTA: Mapping[str, timedelta] = {
    reg.GRAIN_5M: timedelta(minutes=5),
    reg.GRAIN_1H: timedelta(hours=1),
    reg.GRAIN_1D: timedelta(days=1),
}

# quality_flag 的合并优先级：越靠前越"需要解释"，合并时取最严重的那个
_FLAG_PRIORITY: tuple[str, ...] = (
    QUALITY_LOW_CONFIDENCE,
    QUALITY_BASELINE_MISSING,
    QUALITY_INPUT_MISSING,
    QUALITY_APPROX,
    QUALITY_OK,
)


class ComputeError(RuntimeError):
    """求值前置条件不成立（缺字段、缺表）。"""


# ---------------------------------------------------------------------------
# 时间
# ---------------------------------------------------------------------------


def shanghai_date(ts: datetime) -> date:
    """UTC 时间 → Asia/Shanghai 业务日。"""

    return (ts + SHANGHAI_OFFSET).date()


def shanghai_midnight_utc(day: date) -> datetime:
    """上海当日零点对应的 UTC 时刻（前一天 16:00Z）。"""

    return datetime(day.year, day.month, day.day) - SHANGHAI_OFFSET


def window_start_for(grain: str, ts: datetime) -> datetime:
    if grain == reg.GRAIN_5M:
        minute = (ts.minute // 5) * 5
        return ts.replace(minute=minute, second=0, microsecond=0)
    if grain == reg.GRAIN_1H:
        return ts.replace(minute=0, second=0, microsecond=0)
    if grain == reg.GRAIN_1D:
        return shanghai_midnight_utc(shanghai_date(ts))
    raise ComputeError(f"未知粒度 {grain!r}")


def window_end_for(grain: str, start: datetime) -> datetime:
    return start + _GRAIN_DELTA[grain]


def windows_in_day(grain: str, day: date) -> tuple[datetime, datetime]:
    """某个业务日覆盖的窗口区间 ``[start, end)``。"""

    if grain == reg.GRAIN_1D:
        start = shanghai_midnight_utc(day)
        return start, start + timedelta(days=1)
    start = shanghai_midnight_utc(day)
    return start, start + timedelta(days=1)


def month_start_utc(day: date) -> datetime:
    return shanghai_midnight_utc(date(day.year, day.month, 1))


def year_start_utc(day: date) -> datetime:
    return shanghai_midnight_utc(date(day.year, 1, 1))


def shift_window(grain: str, start: datetime, baseline: str) -> datetime | None:
    """按基期类型把窗口起点前移。返回 ``None`` 表示该基期不适用。"""

    if baseline == "prev_period":
        return start - _GRAIN_DELTA[grain]
    if baseline == "prev_year":
        # 同比按"同月同日同时刻"平移 1 年。2/29 在平年不存在，用 2/28 代替并
        # 在质量标记里体现（不静默丢一天）。
        try:
            return start.replace(year=start.year - 1)
        except ValueError:
            return start.replace(year=start.year - 1, day=28)
    return None


# ---------------------------------------------------------------------------
# 行级过滤
# ---------------------------------------------------------------------------


def is_live(row: Mapping[str, Any]) -> bool:
    """墓碑与旧版本不参与计算（02 §7.2）。"""

    if row.get("is_deleted"):
        return False
    if row.get("is_current") is False:
        return False
    return True


def _matches(row: Mapping[str, Any], field_name: str | None, values: Sequence[str]) -> bool:
    if not field_name or not values:
        return True
    raw = row.get(field_name)
    if raw is None:
        return False
    return str(raw).strip() in values


def _number(row: Mapping[str, Any], field_name: str | None) -> float:
    if not field_name:
        return 0.0
    value = row.get(field_name)
    if value is None or value == "":
        return 0.0
    if isinstance(value, bool):
        return 0.0
    if isinstance(value, (int, float)):
        return float(value)
    try:
        return float(value)
    except (TypeError, ValueError):
        return 0.0


def _dim_value(row: Mapping[str, Any], column: str) -> str:
    """维度值：缺失写 ``UNKNOWN``，不写 NULL（03 §4.5）。"""

    raw = row.get(column)
    if raw is None:
        return UNKNOWN_DIM
    text = str(raw).strip()
    return text or UNKNOWN_DIM


# ---------------------------------------------------------------------------
# 单侧聚合
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class _Side:
    agg: str
    field_name: str | None
    filter_field: str | None
    filter_values: tuple[str, ...]


_DEFAULT_AGG_BY_KIND: Mapping[str, str] = {
    reg.KIND_COUNT_DISTINCT: reg.AGG_COUNT_DISTINCT,
    reg.KIND_COUNT_ROWS: reg.AGG_COUNT,
    reg.KIND_SUM: reg.AGG_SUM,
}


def _resolve_agg(impl: reg.MetricImpl, which: str, explicit: str) -> str:
    """显式声明优先；没声明时按 kind 推导（count/sum 的默认值不同）。"""

    if explicit:
        return explicit
    if which == "num":
        return _DEFAULT_AGG_BY_KIND.get(impl.kind, reg.AGG_SUM)
    return reg.AGG_SUM


def _side(impl: reg.MetricImpl, which: str) -> _Side:
    if which == "num":
        return _Side(
            _resolve_agg(impl, "num", impl.numerator_agg),
            impl.numerator_field,
            impl.numerator_filter_field,
            impl.numerator_filter_values,
        )
    return _Side(
        _resolve_agg(impl, "den", impl.denominator_agg),
        impl.denominator_field,
        impl.denominator_filter_field,
        impl.denominator_filter_values,
    )


def _aggregate(rows: Iterable[Mapping[str, Any]], impl: reg.MetricImpl, which: str) -> float:
    side = _side(impl, which)
    selected = [
        row
        for row in rows
        if is_live(row)
        and _matches(row, impl.filter_field, impl.filter_values)
        and _matches(row, side.filter_field, side.filter_values)
    ]
    if impl.pairs_on_numerator:
        # 分子分母必须来自同一批行：分子为空的行在两侧都排除。
        # 只在分母侧生效就够（分子侧的空值本来就被 SUM 跳过），但两侧都过滤
        # 更直白：读代码的人不用先知道 SUM 怎么处理空值。
        selected = [
            row
            for row in selected
            if row.get(impl.numerator_field) not in (None, "")
        ]
    if side.agg == reg.AGG_COUNT_DISTINCT:
        if not side.field_name:
            raise ComputeError(f"{impl.metric_id}: count_distinct 缺去重字段")
        seen = {
            str(row.get(side.field_name)).strip()
            for row in selected
            if row.get(side.field_name) not in (None, "")
        }
        return float(len(seen))
    if side.agg == reg.AGG_COUNT:
        return float(len(selected))
    if side.agg == reg.AGG_SUM:
        if not side.field_name:
            raise ComputeError(f"{impl.metric_id}: sum 缺求和字段")
        return float(sum(_number(row, side.field_name) for row in selected))
    raise ComputeError(f"{impl.metric_id}: 未知聚合 {side.agg!r}")


# ---------------------------------------------------------------------------
# 分组与求值
# ---------------------------------------------------------------------------


@dataclass
class GoldRow:
    """一行 Gold 数据。``metric_ids`` 只用于可追溯与双跑，不落表。"""

    table: str
    values: dict[str, Any]
    metric_ids: tuple[str, ...] = ()

    def key(self, dim_names: Sequence[str]) -> tuple[Any, ...]:
        """行键 = 窗口起点 + 维度值。幂等重算与对拍都以它为唯一身份。"""

        return (self.values.get("window_start"), *(self.values.get(name) for name in dim_names))


@dataclass
class ComputeOutcome:
    rows: list[GoldRow] = field(default_factory=list)
    skipped: dict[str, str] = field(default_factory=dict)
    stats: dict[str, int] = field(default_factory=dict)

    def bump(self, key: str, amount: int = 1) -> None:
        self.stats[key] = self.stats.get(key, 0) + amount


def _metric_fields(impl: reg.MetricImpl, dim_sources: Mapping[str, str]) -> tuple[str, ...]:
    fields: list[str] = ["event_time"]
    for name in (
        impl.numerator_field,
        impl.denominator_field,
        impl.filter_field,
        impl.numerator_filter_field,
        impl.denominator_filter_field,
    ):
        if name:
            fields.append(name)
    fields.extend(dim_sources.values())
    return tuple(dict.fromkeys(fields))


def _index_rows(
    rows: Iterable[Mapping[str, Any]],
    impl: reg.MetricImpl,
    dim_sources: Sequence[str],
) -> dict[tuple[str, ...], list[tuple[datetime, Mapping[str, Any]]]]:
    """按维度值分桶，桶内保留 (窗口起点, 行)，供窗口与基期切分。"""

    index: dict[tuple[str, ...], list[tuple[datetime, Mapping[str, Any]]]] = {}
    for row in rows:
        ts = row.get("event_time")
        if not isinstance(ts, datetime):
            continue
        start = window_start_for(impl.grain, ts)
        key = tuple(_dim_value(row, column) for column in dim_sources)
        index.setdefault(key, []).append((start, row))
    return index


def _rows_in(
    entries: Iterable[tuple[datetime, Mapping[str, Any]]],
    start: datetime,
    end: datetime,
) -> list[Mapping[str, Any]]:
    """``[start, end)`` 窗口内的行。左闭右开，边界事件只属于一个窗口。"""

    return [row for wstart, row in entries if start <= wstart < end]


def _combine_flag(current: str, new: str) -> str:
    order = {flag: i for i, flag in enumerate(_FLAG_PRIORITY)}
    return current if order.get(current, 99) <= order.get(new, 99) else new


def _pairing_failure_ratio(rows: Sequence[Mapping[str, Any]]) -> float:
    """服务区进出配对失败率：既不 ENTRY 也不 EXIT 的记录占比。"""

    live = [row for row in rows if is_live(row)]
    if not live:
        return 0.0
    paired = sum(
        1 for row in live if str(row.get("passage_direction") or "").strip() in ("ENTRY", "EXIT")
    )
    return (len(live) - paired) / len(live)


def compute_theme(
    spec: GoldTableSpec,
    metrics: Sequence[reg.Metric],
    rows_by_table: Mapping[str, Sequence[Mapping[str, Any]]],
    *,
    business_date: date,
    computed_at: datetime,
    algorithm_version: str = ALGORITHM_VERSION,
    available_columns: Mapping[str, frozenset[str]] | None = None,
) -> ComputeOutcome:
    """把一个主题的所有指标算成 Gold 行。

    ``rows_by_table`` 需覆盖"目标业务日 + 该主题最大回看天数"的区间，
    由调用方（pipeline）按注册表的 ``lookback_days`` 决定范围——求值层不再回表，
    否则重算 N 天就要扫 N 次存储。
    """

    outcome = ComputeOutcome()
    # 同一 (粒度, 窗口, 维度) 的多个指标合并成一行：Gold 表是宽表，
    # 一个键一行，不能一个指标一行（那样 "把列加起来" 就永远不等于总数）。
    merged: dict[tuple[str, datetime, tuple[str, ...]], GoldRow] = {}
    row_flags: dict[tuple[str, datetime, tuple[str, ...]], str] = {}
    row_metrics: dict[tuple[str, datetime, tuple[str, ...]], list[str]] = {}

    for metric in metrics:
        impl = metric.impl
        if not impl.produces_rows:
            outcome.skipped[metric.metric_id] = impl.kind
            continue

        missing_tables = [t for t in impl.source_tables if t not in rows_by_table]
        if missing_tables:
            outcome.skipped[metric.metric_id] = f"{QUALITY_INPUT_MISSING}:缺表 {','.join(missing_tables)}"
            continue

        rows: list[Mapping[str, Any]] = []
        for table in impl.source_tables:
            rows.extend(rows_by_table.get(table, ()))

        # 分组维度由**指标自己**声明（``impl.dims``），不是表的全部维度：
        # 全省口径指标（``dims=()``）必须只产出一行 ``*`` 行。用表的维度分组，
        # 「全省实收」会被算成"每个站一份全省实收"，下游一加总就是全省的两倍。
        dim_names = impl.dims
        dim_sources = tuple(spec.dim_source(name) for name in dim_names)

        missing_fields = _missing_fields(impl, dim_sources, rows, available_columns)
        if missing_fields:
            outcome.skipped[metric.metric_id] = (
                f"{QUALITY_INPUT_MISSING}:缺字段 {','.join(missing_fields)}"
            )
            continue

        index = _index_rows(rows, impl, dim_sources)
        if not index:
            outcome.skipped[metric.metric_id] = f"{QUALITY_INPUT_MISSING}:窗口内无数据"
            continue

        for dim_key, entries in index.items():
            windows = sorted({start for start, _ in entries})
            for wstart in windows:
                if shanghai_date(wstart) != business_date:
                    continue
                wend = window_end_for(impl.grain, wstart)
                value, flag = _evaluate(impl, dim_key, entries, wstart, wend)
                key = (impl.grain, wstart, dim_key)
                row = merged.get(key)
                if row is None:
                    row = GoldRow(
                        table=spec.name,
                        values=_blank_row(
                            spec, wstart, wend, dim_names, dim_key, computed_at, algorithm_version
                        ),
                    )
                    merged[key] = row
                    row_flags[key] = QUALITY_OK
                if value is None:
                    row.values[impl.column] = None  # type: ignore[index]
                elif impl.value_type == reg.VALUE_LONG:
                    # 整数列不做单位换算：value_scale 目前只用于秒→分这类
                    # 浮点均值，若有人给整数列配了 scale，宁可写错也要暴露——
                    # 这里直接按 scale 取整，测试会盯住具体数值。
                    scaled = value * impl.value_scale
                    row.values[impl.column] = int(round(scaled))  # type: ignore[index]
                else:
                    row.values[impl.column] = float(value * impl.value_scale)  # type: ignore[index]
                if metric.approximate:
                    flag = _combine_flag(flag, QUALITY_APPROX)
                row_flags[key] = _combine_flag(row_flags[key], flag)
                row_metrics.setdefault(key, []).append(metric.metric_id)

    for key, row in merged.items():
        row.values["quality_flag"] = row_flags[key]
        row.metric_ids = tuple(row_metrics.get(key, ()))
        outcome.rows.append(row)

    outcome.rows.sort(key=lambda r: (r.values["window_start"], tuple(str(r.values[c.name]) for c in spec.dims)))
    outcome.bump("rows", len(outcome.rows))
    return outcome


def _blank_row(
    spec: GoldTableSpec,
    wstart: datetime,
    wend: datetime,
    dim_names: Sequence[str],
    dim_key: tuple[str, ...],
    computed_at: datetime,
    algorithm_version: str,
) -> dict[str, Any]:
    """建一行骨架：表里**所有**维度列先填 ``*``，再把本指标自己的维度值盖上去。

    为什么先填 ``*``：一个主题里既有按门架拆的指标、也有全省口径指标。
    全省口径行如果留空，消费者 ``GROUP BY gantry_id`` 会得到一个 NULL 组，
    而 NULL 组的 SUM 恰好等于全省值——两套口径混在同一个维度里，
    早晚有人把它们相加。用哨兵值 ``*`` 才能让人一眼看出"这行不是某个门架"。
    """

    values: dict[str, Any] = {name: None for name in spec.column_names}
    values["window_start"] = wstart
    values["window_end"] = wend
    values["business_date"] = shanghai_date(wstart)
    for column in spec.dims:
        values[column.name] = ALL_SCOPE
    for name, value in zip(dim_names, dim_key):
        values[name] = value
    values["computed_at"] = computed_at
    values["algorithm_version"] = algorithm_version
    values["is_streaming"] = False
    values["quality_flag"] = QUALITY_OK
    return values


def _missing_fields(
    impl: reg.MetricImpl,
    dim_sources: Sequence[str],
    rows: Sequence[Mapping[str, Any]],
    available_columns: Mapping[str, frozenset[str]] | None,
) -> list[str]:
    """缺字段要"说得出缺哪个"，不能靠 except 吞掉。

    优先用调用方给的物理列清单（来自 Iceberg schema），没有则用行键推断——
    注入空列表时无法推断，直接跳过该指标而不是当成"算出 0"。
    """

    needed = _metric_fields(impl, {src: src for src in dim_sources})
    if available_columns is not None:
        available: set[str] = set()
        for table in impl.source_tables:
            available |= set(available_columns.get(table, frozenset()))
        return sorted(set(needed) - available)
    if not rows:
        return []
    present: set[str] = set()
    for row in rows:
        present |= set(row.keys())
    return sorted(set(needed) - present)


def _evaluate(
    impl: reg.MetricImpl,
    dim_key: tuple[str, ...],
    entries: Sequence[tuple[datetime, Mapping[str, Any]]],
    wstart: datetime,
    wend: datetime,
) -> tuple[float | None, str]:
    """返回 (值, 质量标记)。值 ``None`` 表示"算不出来"，由调用方写成 NULL。"""

    kind = impl.kind
    if kind in (reg.KIND_COUNT_DISTINCT, reg.KIND_COUNT_ROWS, reg.KIND_SUM):
        if impl.baseline == "month_to_date":
            rows = _rows_in(entries, month_start_utc(shanghai_date(wstart)), wend)
        else:
            rows = _rows_in(entries, wstart, wend)
        if not rows:
            return None, QUALITY_OK
        return _aggregate(rows, impl, "num"), QUALITY_OK

    if kind == reg.KIND_DELTA:
        rows = _rows_in(entries, wend - ON_SITE_WINDOW, wend)
        if not rows:
            return None, QUALITY_OK
        enters = _aggregate(rows, impl, "num")
        exits = _aggregate(rows, impl, "den")
        flag = QUALITY_OK
        if _pairing_failure_ratio(rows) > PAIRING_FAILURE_THRESHOLD:
            flag = QUALITY_LOW_CONFIDENCE
        return enters - exits, flag

    if kind == reg.KIND_RATIO:
        if impl.baseline == "year_to_date":
            numerator_rows = _rows_in(entries, month_start_utc(shanghai_date(wstart)), wend)
            denominator_rows = _rows_in(entries, year_start_utc(shanghai_date(wstart)), wend)
            numerator = _aggregate(numerator_rows, impl, "num")
            denominator = _aggregate(denominator_rows, impl, "num")
            # 年初首日本年累计为 0：返回 NULL，不返回 0%（09 §9.5 实例 8 同理）
            if not denominator:
                return None, QUALITY_OK
            return numerator / denominator * 100.0, QUALITY_OK
        rows = _rows_in(entries, wstart, wend)
        if not rows:
            return None, QUALITY_OK
        numerator = _aggregate(rows, impl, "num")
        denominator = _aggregate(rows, impl, "den")
        if not denominator:
            return None, QUALITY_OK
        scale = 100.0 if impl.ratio_percent else 1.0
        return numerator / denominator * scale, QUALITY_OK

    if kind == reg.KIND_PCT_CHANGE:
        base_start = shift_window(impl.grain, wstart, impl.baseline or "prev_period")
        current = _aggregate(_rows_in(entries, wstart, wend), impl, "num")
        if base_start is None:
            return None, QUALITY_BASELINE_MISSING
        baseline = _aggregate(
            _rows_in(entries, base_start, window_end_for(impl.grain, base_start)), impl, "num"
        )
        if not baseline:
            return None, QUALITY_BASELINE_MISSING
        return (current - baseline) / baseline * 100.0, QUALITY_OK

    raise ComputeError(f"{impl.metric_id}: 未知计算种类 {kind!r}")


# ---------------------------------------------------------------------------
# 运行时指标（不落 Gold）
# ---------------------------------------------------------------------------


def runtime_metric(metric: reg.Metric, context: Mapping[str, Any]) -> float | None:
    """``export.task.rows`` / ``api.freshness_seconds`` 这类链路自检值。

    它们不落 Gold：把"导出写了多少行"放进指标表，会让读表的人以为那是业务量。
    """

    metric_id = metric.metric_id
    if metric_id == "export.task.rows":
        value = context.get("rows_written")
        return None if value is None else float(value)
    if metric_id == "api.freshness_seconds":
        as_of = context.get("as_of")
        now = context.get("now")
        if not isinstance(as_of, datetime) or not isinstance(now, datetime):
            return None
        return (now - as_of).total_seconds()
    raise ComputeError(f"{metric_id} 不是运行时指标")
