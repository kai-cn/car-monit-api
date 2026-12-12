"""双跑比对：从 Silver 重算一遍 Gold，与表里**已存的数**逐格比。

为什么需要它（而不是"再跑一次 pipeline 看结果一样"）
----------------------------------------------------
`pipeline.run()` 会先删分区再写，重跑一次永远"一样"——它比的是自己的输出。
双跑比的是**两个时点的两个事实**：表里现在存着什么，与 Silver 现在说应该是什么。

它能抓到的四类问题：

1. **Silver 迟到/补数**：事件晚到后 Silver 变了，Gold 还没重算。表里的数是"旧事实"，
   不是 bug，但必须被看见——否则看板与明细永久不一致，且没人知道从哪天开始不一致。
2. **写入残缺**：上一次重算中途失败，只写了一部分分区。这类残留行**看起来完全正常**
   （每个值都合法），只有与重算结果比行键才能发现。
3. **口径版本错配**：表里的行是 `algorithm_version=gold-batch-v0` 写的，代码已经 v1。
   差异是预期的，报告必须**先说是版本不一致**，而不是报成 400 处数值错误。
4. **非确定性求值**：同一输入两次算出不同结果（浮点累加顺序、字典序、时区边界）。

它**抓不到**的：`compute.py` 本身算错。重算与被比对的数出自同一份代码，
公式错了两边一起错。所以双跑不是"口径正确性"的证明，口径正确性靠 fixture 与业务签字
（`09 §9`、`appendix/C` 的 `阈值` 列）。这条边界写在这里，是为了防止有人把
"双跑 PASS"当成"指标对"。

阈值从 CSV 读，不在代码里写死
------------------------------
`appendix/C-指标注册表.csv` 的 `阈值规则` 列是**唯一**的容差来源（02 §10.2 语法）：
`exact` / `abs:<x>` / `pp:<x>` / `rel:<x>` / `topn:<x>` / `blocked` / `none` / `sla:<节>`。

代码里不写第二份容差。理由：容差是业务签字对象，写进代码以后，"业务把 0.01pp 放宽到 0.1pp"
就得改代码 + 发版；而写在 CSV 里，签字即生效，且 `spec_lint` 已经在查它。

遇到**无法解析**的规则一律抛错，不降级成"跳过"。一条拼错的规则如果被静默跳过，
那个指标从此再也不参与双跑，而报告是绿的——这比红危险。
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta, timezone
from typing import Any, Callable, Mapping, Sequence

from pyiceberg.catalog import Catalog
from pyiceberg.exceptions import NoSuchTableError
from pyiceberg.expressions import EqualTo

from ..logging import get_logger
from . import compute
from . import registry as reg
from .pipeline import (
    SILVER_NAMESPACE,
    STATUS_DEGRADED,
    SilverInput,
    classify_outcome,
    load_silver_inputs,
)
from .tables import GOLD_NAMESPACE, GOLD_TABLES, GoldTableSpec, table_spec

log = get_logger("lakehouse.gold.dualrun")

#: Top-N 的 N。大屏排名卡片固定展示前 10，双跑按同一口径比集合。
TOPN_SIZE = 10

#: 单表最多保留多少条差异样本。报告是给人看的，不是数据副本。
SAMPLE_LIMIT = 20

_RULE_RE = re.compile(r"^(?P<kind>[a-z]+)(?::(?P<arg>.*))?$")

#: 容差边界的浮点余量。``100.0 - 99.99`` 在二进制里是 0.010000000000005116，
#: 不加这个余量，恰好等于阈值的差异会被判成"超标"——而"≤0.01pp"的语义包含等号。
FLOAT_EPS = 1e-9


class DualRunError(RuntimeError):
    """规则无法解析、或报告无法给出结论时抛这个，不返回"看起来正常"的空报告。"""


# ---------------------------------------------------------------------------
# 阈值规则
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class Tolerance:
    """一条 `阈值规则` 的解析结果。``kind`` 决定怎么比，``arg`` 决定放宽到多少。"""

    raw: str
    kind: str
    arg: float | None

    @property
    def comparable(self) -> bool:
        """参与数值比对吗。``blocked`` / ``none`` / ``sla`` 不参与。"""

        return self.kind in ("exact", "abs", "pp", "rel", "topn")


def parse_tolerance(rule: str) -> Tolerance:
    """把 `阈值规则` 解析成 ``Tolerance``；无法解析直接抛错。

    ``sla:04-§5`` 这类带冒号又带中文的规则也要能过——所以按**第一个冒号**切，
    参数原样保留，不做类型转换以外的事。
    """

    text = (rule or "").strip()
    if not text:
        raise DualRunError("阈值规则为空：CSV 缺列或该指标没填，双跑不能猜容差")

    match = _RULE_RE.match(text)
    if match is None:
        raise DualRunError(f"阈值规则无法解析：{text!r}")

    kind = match.group("kind")
    arg_text = match.group("arg")

    if kind in ("blocked", "none"):
        return Tolerance(raw=text, kind=kind, arg=None)
    if kind == "sla":
        # 新鲜度类：比的是"多久没更新"，不是数值。双跑不判它，但要留痕。
        return Tolerance(raw=text, kind="sla", arg=None)
    if kind == "exact":
        return Tolerance(raw=text, kind="exact", arg=0.0)
    if kind == "topn":
        if arg_text is None:
            raise DualRunError(f"topn 缺参数：{text!r}")
        value = float(arg_text)
        if not 0.0 < value <= 1.0:
            raise DualRunError(f"topn 参数应在 (0,1]：{text!r}")
        return Tolerance(raw=text, kind="topn", arg=value)
    if kind in ("abs", "pp", "rel"):
        if arg_text is None:
            raise DualRunError(f"{kind} 缺参数：{text!r}")
        value = float(arg_text)
        if value < 0:
            raise DualRunError(f"{kind} 参数不得为负：{text!r}")
        return Tolerance(raw=text, kind=kind, arg=value)

    raise DualRunError(f"未知阈值规则类型 {kind!r}：{text!r}")


def diff_within(tol: Tolerance, stored: float | None, fresh: float | None) -> tuple[bool, float | None]:
    """按容差判断两个值算不算"一样"，返回 ``(是否通过, 差值)``。

    NULL 的处理是这里最容易写错的地方：``None`` 与 ``0`` **不是**一回事。
    一边有数一边没有，说明两次求值对"这条观测是否存在"判断不同，
    必须算差异；把 ``None`` 当 0 会让"缺输入"与"业务归零"互相掩盖（09 §9.5 实例 8）。
    """

    if stored is None and fresh is None:
        return True, None
    if stored is None or fresh is None:
        return False, None

    diff = float(fresh) - float(stored)
    if tol.kind == "exact":
        # 金额（分）与笔数是整数语义：浮点误差在这里不可接受，所以要求严格相等。
        return diff == 0, diff
    if tol.kind in ("abs", "pp"):
        assert tol.arg is not None
        return abs(diff) <= tol.arg + FLOAT_EPS, diff
    if tol.kind == "rel":
        assert tol.arg is not None
        base = max(abs(float(stored)), abs(float(fresh)))
        if base == 0:
            return True, diff
        return abs(diff) / base * 100.0 <= tol.arg + FLOAT_EPS, diff

    raise DualRunError(f"规则 {tol.raw!r} 不是逐格比对类型")


# ---------------------------------------------------------------------------
# 报告
# ---------------------------------------------------------------------------


@dataclass
class CellDiff:
    """一处数值差异。``stored`` 是表里的，``fresh`` 是重算的。"""

    column: str
    key: tuple[Any, ...]
    stored: float | None
    fresh: float | None
    diff: float | None
    rule: str

    def as_dict(self) -> dict[str, Any]:
        return {
            "column": self.column,
            "key": [str(k) for k in self.key],
            "stored": self.stored,
            "recomputed": self.fresh,
            "diff": self.diff,
            "rule": self.rule,
        }


@dataclass
class MetricComparison:
    """一个指标列的双跑结果。"""

    metric_id: str
    column: str
    rule: str
    compared: int = 0
    failed: int = 0
    max_abs_diff: float | None = None
    samples: list[CellDiff] = field(default_factory=list)

    @property
    def ok(self) -> bool:
        return self.failed == 0

    def as_dict(self) -> dict[str, Any]:
        return {
            "metricId": self.metric_id,
            "column": self.column,
            "rule": self.rule,
            "compared": self.compared,
            "failed": self.failed,
            "maxAbsDiff": self.max_abs_diff,
            "samples": [s.as_dict() for s in self.samples],
        }


@dataclass
class RankComparison:
    """`topn:` 类指标的结果：按窗口比 Top-N 集合重合度。

    为什么按窗口而不是全表：排名是"同一时刻谁在前十"，跨窗口混在一起排序没有意义
    （5 分钟窗口与 1 日窗口的量级差三个数量级）。
    """

    metric_id: str
    column: str
    rule: str
    windows: int = 0
    worst_overlap: float | None = None
    failed_windows: list[dict[str, Any]] = field(default_factory=list)

    @property
    def ok(self) -> bool:
        return not self.failed_windows

    def as_dict(self) -> dict[str, Any]:
        return {
            "metricId": self.metric_id,
            "column": self.column,
            "rule": self.rule,
            "windows": self.windows,
            "worstOverlap": self.worst_overlap,
            "failedWindows": self.failed_windows,
        }


@dataclass
class TableComparison:
    """一张 Gold 表的双跑结果。"""

    table: str
    stored_rows: int = 0
    recomputed_rows: int = 0
    missing_in_stored: list[tuple[Any, ...]] = field(default_factory=list)
    extra_in_stored: list[tuple[Any, ...]] = field(default_factory=list)
    metrics: list[MetricComparison] = field(default_factory=list)
    ranks: list[RankComparison] = field(default_factory=list)
    skipped: dict[str, str] = field(default_factory=dict)
    algorithm_versions: dict[str, int] = field(default_factory=dict)
    notes: list[str] = field(default_factory=list)

    @property
    def ok(self) -> bool:
        return (
            not self.missing_in_stored
            and not self.extra_in_stored
            and all(m.ok for m in self.metrics)
            and all(r.ok for r in self.ranks)
        )

    def as_dict(self) -> dict[str, Any]:
        return {
            "table": self.table,
            "storedRows": self.stored_rows,
            "recomputedRows": self.recomputed_rows,
            "missingInStored": [list(map(str, k)) for k in self.missing_in_stored],
            "extraInStored": [list(map(str, k)) for k in self.extra_in_stored],
            "metrics": [m.as_dict() for m in self.metrics],
            "ranks": [r.as_dict() for r in self.ranks],
            "skipped": dict(self.skipped),
            "algorithmVersions": dict(self.algorithm_versions),
            "notes": list(self.notes),
            "ok": self.ok,
        }


@dataclass
class DualRunReport:
    """一个业务日的双跑报告。"""

    business_date: date
    computed_at: datetime
    algorithm_version: str
    tables: dict[str, TableComparison] = field(default_factory=dict)
    notes: list[str] = field(default_factory=list)

    @property
    def ok(self) -> bool:
        return not self.notes and all(t.ok for t in self.tables.values())

    @property
    def failed_tables(self) -> tuple[str, ...]:
        return tuple(name for name, t in self.tables.items() if not t.ok)

    @property
    def total_diffs(self) -> int:
        total = 0
        for t in self.tables.values():
            total += len(t.missing_in_stored) + len(t.extra_in_stored)
            total += sum(m.failed for m in t.metrics)
            total += sum(len(r.failed_windows) for r in t.ranks)
        return total

    def as_dict(self) -> dict[str, Any]:
        return {
            "businessDate": self.business_date.isoformat(),
            "computedAt": self.computed_at.isoformat(),
            "algorithmVersion": self.algorithm_version,
            "ok": self.ok,
            "failedTables": list(self.failed_tables),
            "totalDiffs": self.total_diffs,
            "tables": {name: t.as_dict() for name, t in self.tables.items()},
            "notes": list(self.notes),
        }

    def to_markdown(self) -> str:
        """人读版。差异明细只列样本（每格最多 ``SAMPLE_LIMIT`` 条），全量在 JSON 里。"""

        head = "PASS" if self.ok else "FAIL"
        lines = [
            f"## 双跑比对 {self.business_date.isoformat()}",
            "",
            f"- 结论：**{head}**，差异 {self.total_diffs} 处",
            f"- 重算算法版本：`{self.algorithm_version}`",
            "",
            "| 表 | 表里行数 | 重算行数 | 缺行 | 多行 | 差异格 | 结论 |",
            "|---|---|---|---|---|---|---|",
        ]
        for name, table in self.tables.items():
            failed_cells = sum(m.failed for m in table.metrics)
            lines.append(
                f"| `{name}` | {table.stored_rows} | {table.recomputed_rows} "
                f"| {len(table.missing_in_stored)} | {len(table.extra_in_stored)} "
                f"| {failed_cells} | {'PASS' if table.ok else 'FAIL'} |"
            )

        details: list[str] = []
        for name, table in self.tables.items():
            for metric in table.metrics:
                if metric.ok:
                    continue
                details.append(
                    f"- `{name}` `{metric.column}`（{metric.metric_id}，规则 `{metric.rule}`）："
                    f"{metric.compared} 格中 {metric.failed} 格超差，"
                    f"最大绝对差 {metric.max_abs_diff}"
                )
                for sample in metric.samples[:3]:
                    details.append(
                        f"  - key={sample.key} 表里={sample.stored} 重算={sample.fresh} "
                        f"差={sample.diff}"
                    )
            for rank in table.ranks:
                if rank.ok:
                    continue
                details.append(
                    f"- `{name}` `{rank.column}`（{rank.metric_id}，规则 `{rank.rule}`）："
                    f"{rank.windows} 个窗口中 {len(rank.failed_windows)} 个 Top-N 集合不达标，"
                    f"最差重合度 {rank.worst_overlap}"
                )
            for note in table.notes:
                details.append(f"- `{name}`：{note}")
        for note in self.notes:
            details.append(f"- {note}")

        if details:
            lines.extend(["", "### 差异明细", *details])
        return "\n".join(lines)


@dataclass
class DualRunRangeReport:
    """多日双跑的汇总（定时化入口：一次调度覆盖一个回溯窗口）。"""

    start: date
    end: date
    days: list[DualRunReport] = field(default_factory=list)
    #: 某天重算抛异常时记这里，不让它拖垮整批——但整批结论仍是 FAIL。
    errors: dict[str, str] = field(default_factory=dict)

    @property
    def ok(self) -> bool:
        return not self.errors and all(d.ok for d in self.days)

    @property
    def total_diffs(self) -> int:
        return sum(d.total_diffs for d in self.days)

    @property
    def failed_days(self) -> tuple[str, ...]:
        return tuple(d.business_date.isoformat() for d in self.days if not d.ok)

    def as_dict(self) -> dict[str, Any]:
        return {
            "start": self.start.isoformat(),
            "end": self.end.isoformat(),
            "ok": self.ok,
            "totalDiffs": self.total_diffs,
            "failedDays": list(self.failed_days),
            "errors": dict(self.errors),
            "days": [d.as_dict() for d in self.days],
        }

    def to_markdown(self) -> str:
        head = "PASS" if self.ok else "FAIL"
        lines = [
            f"## 双跑区间 {self.start.isoformat()} ～ {self.end.isoformat()}",
            "",
            f"- 结论：**{head}**，{len(self.days)} 天，累计差异 {self.total_diffs} 处",
            "",
            "| 业务日 | 差异 | 失败表 | 结论 |",
            "|---|---:|---|---|",
        ]
        for d in self.days:
            lines.append(
                f"| {d.business_date.isoformat()} | {d.total_diffs} "
                f"| {', '.join(d.failed_tables) or '-'} | {'PASS' if d.ok else 'FAIL'} |"
            )
        for day, err in self.errors.items():
            lines.append(f"| {day} | - | 重算异常：{err} | FAIL |")
        return "\n".join(lines)


# ---------------------------------------------------------------------------
# 读取已存的 Gold
# ---------------------------------------------------------------------------


def _read_stored(
    catalog: Catalog,
    spec: GoldTableSpec,
    business_date: date,
    *,
    namespace: str = GOLD_NAMESPACE,
) -> list[dict[str, Any]]:
    """读该业务日已存的 Gold 行。

    **排除 ``is_streaming=true``**：流式行是未闭合窗口的中间结果，与批式重算比没有意义
    （表注释写明"以此为准"的是 false）。把它们算进差异，每次双跑都会红一片。
    """

    try:
        table = catalog.load_table(f"{namespace}.{spec.name}")
    except NoSuchTableError:
        return []

    scan = table.scan(row_filter=EqualTo("business_date", business_date))
    rows = scan.to_arrow().to_pylist()
    return [row for row in rows if not row.get("is_streaming")]


# ---------------------------------------------------------------------------
# Top-N 集合比对
# ---------------------------------------------------------------------------


def _topn_keys(
    rows: Sequence[Mapping[str, Any]],
    column: str,
    dim_names: Sequence[str],
    *,
    size: int = TOPN_SIZE,
) -> list[tuple[Any, ...]]:
    """按指标列降序取前 N 个实体键。并列时按维度键排序，保证两侧顺序可比。

    并列不打破会让"两个都是 500 的门架"在两次读取里顺序随机，Top-N 集合每次都不同，
    于是双跑永远红——这不是数据问题，是比较方法没定义。
    """

    def value(row: Mapping[str, Any]) -> float:
        raw = row.get(column)
        return float("-inf") if raw is None else float(raw)

    ordered = sorted(rows, key=lambda r: (-value(r), tuple(str(r.get(d)) for d in dim_names)))
    return [tuple(row.get(d) for d in dim_names) for row in ordered[:size]]


def _compare_rank(
    stored: Sequence[Mapping[str, Any]],
    fresh: Sequence[Mapping[str, Any]],
    *,
    metric_id: str,
    column: str,
    tol: Tolerance,
    dim_names: Sequence[str],
    size: int = TOPN_SIZE,
) -> RankComparison:
    """逐窗口比 Top-N 集合重合度。

    取**最差窗口**判定，不取平均：一个窗口排错（比如整段路的数据丢了）会被其余 200 个
    正常窗口平均掉，平均值 99.5% 看起来达标，而那个窗口的排名全错。
    """

    assert tol.arg is not None
    result = RankComparison(metric_id=metric_id, column=column, rule=tol.raw)

    def by_window(rows: Sequence[Mapping[str, Any]]) -> dict[Any, list[Mapping[str, Any]]]:
        buckets: dict[Any, list[Mapping[str, Any]]] = {}
        for row in rows:
            buckets.setdefault(row.get("window_start"), []).append(row)
        return buckets

    stored_windows = by_window(stored)
    fresh_windows = by_window(fresh)

    for window in sorted(stored_windows, key=str):
        left = stored_windows.get(window, [])
        right = fresh_windows.get(window, [])
        if not left and not right:
            continue
        left_keys = _topn_keys(left, column, dim_names, size=size)
        right_keys = _topn_keys(right, column, dim_names, size=size)
        if not left_keys and not right_keys:
            continue
        # 分母取两侧较大者：一侧少了一半行时，重合度不该因为"分母小"而虚高。
        base = max(len(left_keys), len(right_keys))
        overlap = len(set(left_keys) & set(right_keys)) / base if base else 1.0
        result.windows += 1
        if result.worst_overlap is None or overlap < result.worst_overlap:
            result.worst_overlap = overlap
        if overlap < tol.arg and len(result.failed_windows) < SAMPLE_LIMIT:
            result.failed_windows.append(
                {
                    "windowStart": str(window),
                    "overlap": round(overlap, 6),
                    "storedTop": [list(map(str, k)) for k in left_keys],
                    "recomputedTop": [list(map(str, k)) for k in right_keys],
                }
            )

    return result


# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------


def compare_table(
    spec: GoldTableSpec,
    stored_rows: Sequence[Mapping[str, Any]],
    fresh_rows: Sequence[Mapping[str, Any]],
    *,
    metrics: Sequence[reg.Metric],
    skipped: Mapping[str, str] | None = None,
    sample_limit: int = SAMPLE_LIMIT,
) -> TableComparison:
    """一张表的双跑比对。纯函数：不读表、不写表，可单测到每一个容差分支。"""

    comparison = TableComparison(
        table=spec.name,
        stored_rows=len(stored_rows),
        recomputed_rows=len(fresh_rows),
        skipped=dict(skipped or {}),
    )

    dim_names = tuple(c.name for c in spec.dims)

    def key_of(row: Mapping[str, Any]) -> tuple[Any, ...]:
        return (row.get("window_start"), *(row.get(d) for d in dim_names))

    stored_by_key = {key_of(row): row for row in stored_rows}
    fresh_by_key = {key_of(row): row for row in fresh_rows}

    for key in fresh_by_key:
        if key not in stored_by_key:
            if len(comparison.missing_in_stored) < sample_limit:
                comparison.missing_in_stored.append(key)
    for key in stored_by_key:
        if key not in fresh_by_key:
            if len(comparison.extra_in_stored) < sample_limit:
                comparison.extra_in_stored.append(key)

    # 版本错配先说清楚：这时候数值差异是预期的，不该报成"算错了"。
    for row in stored_rows:
        version = str(row.get("algorithm_version") or "?")
        comparison.algorithm_versions[version] = comparison.algorithm_versions.get(version, 0) + 1

    # 指标 → 列。同一列可能被多个指标共用（capture_cnt 被 flow 与 rank 共用），
    # 但容差只有一个，取第一个声明该列的指标；重复比对同一列会重复计数差异。
    column_metric: dict[str, reg.Metric] = {}
    for metric in metrics:
        impl = metric.impl
        if not impl.produces_rows:
            # blocked / deprecated 也要留痕：报告里"没这一项"与"这一项被跳过了"
            # 是两件事，前者会被读成"漏了"。
            comparison.skipped[metric.metric_id] = (
                f"{impl.kind}（不产出，规则 {metric.definition.tolerance_rule}）"
            )
            continue
        column = impl.column
        if column and column not in column_metric:
            column_metric[column] = metric

    for column, metric in column_metric.items():
        tol = parse_tolerance(metric.definition.tolerance_rule)

        if tol.kind in ("blocked", "none", "sla"):
            comparison.skipped[metric.metric_id] = f"{tol.kind}（规则 {tol.raw}）"
            continue

        if tol.kind == "topn":
            comparison.ranks.append(
                _compare_rank(
                    stored_rows,
                    fresh_rows,
                    metric_id=metric.metric_id,
                    column=column,
                    tol=tol,
                    dim_names=dim_names,
                )
            )
            continue

        metric_comparison = MetricComparison(
            metric_id=metric.metric_id, column=column, rule=tol.raw
        )
        for key, stored_row in stored_by_key.items():
            fresh_row = fresh_by_key.get(key)
            if fresh_row is None:
                continue
            stored_value = stored_row.get(column)
            fresh_value = fresh_row.get(column)
            stored_num = None if stored_value is None else float(stored_value)
            fresh_num = None if fresh_value is None else float(fresh_value)
            passed, diff = diff_within(tol, stored_num, fresh_num)
            metric_comparison.compared += 1
            if diff is not None:
                magnitude = abs(diff)
                if metric_comparison.max_abs_diff is None or magnitude > metric_comparison.max_abs_diff:
                    metric_comparison.max_abs_diff = magnitude
            if not passed:
                metric_comparison.failed += 1
                if len(metric_comparison.samples) < sample_limit:
                    metric_comparison.samples.append(
                        CellDiff(
                            column=column,
                            key=key,
                            stored=stored_num,
                            fresh=fresh_num,
                            diff=diff,
                            rule=tol.raw,
                        )
                    )
        comparison.metrics.append(metric_comparison)

    return comparison


def compare_day(
    catalog: Catalog,
    business_date: date | None = None,
    *,
    registry: reg.MetricRegistry | None = None,
    themes: Sequence[str] | None = None,
    rows_by_table: Mapping[str, Sequence[Mapping[str, Any]]] | None = None,
    clock: Callable[[], datetime] | None = None,
    algorithm_version: str = compute.ALGORITHM_VERSION,
    silver_namespace: str = SILVER_NAMESPACE,
    sample_limit: int = SAMPLE_LIMIT,
) -> DualRunReport:
    """重算一个业务日并与表里已存的数比。

    ``rows_by_table`` 给定时用它当 Silver 输入（离线回放 / 测试），否则从 catalog 读。
    """

    reg_ = registry or reg.default_metric_registry()
    now = (clock or (lambda: datetime.now(timezone.utc).replace(tzinfo=None)))()
    day = business_date or compute.shanghai_date(now)
    wanted = [table_spec(name) for name in themes] if themes else list(GOLD_TABLES)

    report = DualRunReport(business_date=day, computed_at=now, algorithm_version=algorithm_version)

    if rows_by_table is None:
        inputs = load_silver_inputs(
            catalog, business_date=day, registry=reg_, namespace=silver_namespace
        )
    else:
        # 注入路径与 pipeline.run() 用的是同一份构造逻辑（不做列校验），
        # 但双跑只读不写，所以不需要 epoch / 建表。
        inputs = SilverInput(
            rows_by_table={name: [dict(r) for r in rows] for name, rows in rows_by_table.items()},
            available_columns=None,
            missing_tables=(),
            lookback_days=0,
        )

    for spec in wanted:
        metrics = reg_.metrics_for_theme(spec.name)
        outcome = compute.compute_theme(
            spec,
            metrics,
            inputs.rows_by_table,
            business_date=day,
            computed_at=now,
            algorithm_version=algorithm_version,
            available_columns=inputs.available_columns,
        )
        stored = _read_stored(catalog, spec, day)

        if classify_outcome(outcome) == STATUS_DEGRADED:
            # 这一轮本来就不该写这张表（缺输入，pipeline 不写也不删）。
            # 此时"表里没有行"是**设计如此**，不是丢数据；把它报成差异会让双跑永远红。
            reasons = sorted({reason for reason in outcome.skipped.values()})
            report.tables[spec.name] = TableComparison(
                table=spec.name,
                stored_rows=len(stored),
                recomputed_rows=len(outcome.rows),
                skipped=dict(outcome.skipped),
                notes=[
                    "本次重算 DEGRADED，该表未写也未删（保留上一次数据），跳过数值比对："
                    + "；".join(reasons)
                ],
            )
            continue

        comparison = compare_table(
            spec,
            stored,
            [row.values for row in outcome.rows],
            metrics=metrics,
            skipped=outcome.skipped,
            sample_limit=sample_limit,
        )

        mismatched = {
            version: count
            for version, count in comparison.algorithm_versions.items()
            if version != algorithm_version
        }
        if mismatched:
            comparison.notes.append(
                f"表里有 {sum(mismatched.values())} 行由其它算法版本写入（{mismatched}），"
                f"本次重算用 {algorithm_version}；数值差异可能来自版本而非数据"
            )
        report.tables[spec.name] = comparison

    return report


def compare_range(
    catalog: Catalog,
    start: date,
    end: date,
    *,
    registry: reg.MetricRegistry | None = None,
    themes: Sequence[str] | None = None,
    rows_by_table: Mapping[date, Mapping[str, Sequence[Mapping[str, Any]]]] | None = None,
    sample_limit: int = SAMPLE_LIMIT,
    on_error: Callable[[date, Exception], bool] | None = None,
) -> DualRunRangeReport:
    """逐日双跑并汇总。定时化入口：一次调度覆盖一个回溯窗口。

    ``on_error``
        某天重算抛异常时的回调，返回 ``True`` 表示"跳过这天继续"（例如
        Silver 那天还没落地）；默认 ``None`` 表示异常直接冒泡。无论是否
        跳过，``errors`` 都会记录，整批 ``ok`` 都是 ``False``——跳过只是
        "不让一天拖垮整批"，不是"这天没问题"。
    """

    if end < start:
        raise ValueError(f"结束日 {end} 早于起始日 {start}")
    reg_ = registry or reg.default_metric_registry()
    result = DualRunRangeReport(start=start, end=end)
    day = start
    while day <= end:
        try:
            result.days.append(
                compare_day(
                    catalog,
                    day,
                    registry=reg_,
                    themes=themes,
                    rows_by_table=(
                        rows_by_table.get(day) if rows_by_table is not None else None
                    ),
                    sample_limit=sample_limit,
                )
            )
        except Exception as exc:  # noqa: BLE001 - 定时化要能跳过坏的一天
            if on_error is None or not on_error(day, exc):
                raise
            result.errors[day.isoformat()] = f"{type(exc).__name__}: {exc}"
        day += timedelta(days=1)
    return result
