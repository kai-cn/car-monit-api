"""Gold 物化管线：读 ``lh_silver.dwd_*``，写 9 张 ``lh_gold.dws_*``。

为什么单独一层，而不是在 ``compute.py`` 里顺手写表
--------------------------------------------------
``compute.py`` 是纯函数（行 → 行），可以离线重放、可以单测到每一个窗口边界；
``pipeline.py`` 只做"取数 / 落表 / 门禁"三件事。混在一起以后，任何一次
"重算某天"都会顺带触发一次全量扫描，而且**重算幂等**会变成"看这次跑得对不对"，
而不是"由写入语义保证"。

三条不妥协的语义
----------------
1. **重算幂等由写入语义保证**，不靠"算得一样"。
   同一 ``business_date`` 重算时，先按
   ``business_date = D AND window_start ∈ [D 零点, D+1 零点)`` 删掉该业务日全部行，
   再 append 本次结果——**同一次 commit 内完成**（``Table.overwrite``）。
   为什么不用 MERGE/upsert：Gold 是宽表，一个键一行；某次重算少了一个门架时，
   upsert 会留下上一次的旧行，而旧行看起来完全正常（只是多了个门架），
   对账时会被当成"新实现多算了一个门架"。
   为什么过滤器要同时带 ``window_start`` 区间：5m/1h 表按 ``days(window_start)``
   分区，只按 ``business_date`` 过滤无法裁掉分区，会退化成整表扫描。

2. **epoch 过期拒绝写入，且 fail-closed**。
   Gold 单写入者由 leader 选举保证（T-04 的 ``ctl.leader_epoch``）。旧 leader
   在网络分区恢复后仍会醒来，此时它手上的 ``epoch`` 已经落后。写入端必须
   自己校验 ``epoch >= current``：读不到当前 epoch 时同样拒绝（宁可这次不写，
   也不要两个 leader 都写）。只在开始时校验一次是不够的——一次全量重算可能
   跑几十分钟，所以**每张表提交前都再校验一次**。

3. **缺输入不得伪装成 0**（00 §3.2 / 09 §9.5 实例 8）。
   三态区分，不是两态：

   - ``WRITTEN``：算出了行，已覆盖写入；
   - ``EMPTY``：输入齐全但该日确实没有事件（窗口内无数据）→ 该日行被清空，
     这是"业务归零"，是事实；
   - ``DEGRADED``：Silver 缺表或缺字段 → **不写、不删**，保留上一次的结果并
     把原因记进 ``GoldRunResult``。删掉旧数据等于用"没有数据"覆盖"上一次的真数据"，
     事故现场就没了。

   ``DEGRADED`` 与 ``EMPTY`` 的区别就是"缺输入"和"输入为空"的区别——这两个
   在报表上长得一模一样，所以必须在类型层面分开。

边界
----
不 import ``lakehouse.silver``：C 线只按表名+列名消费 B 线写出的 Iceberg 表
（``parallel-dev/00-本轮分工.md`` §3）。镜像契约在 ``gold/tables.py``，
漂移由 ``tests/test_gold_tables.py`` 守着。
"""

from __future__ import annotations

from dataclasses import dataclass, field
from datetime import date, datetime, timedelta, timezone
from typing import Any, Callable, Iterable, Mapping, Sequence

from pyiceberg.catalog import Catalog
from pyiceberg.exceptions import NoSuchTableError
from pyiceberg.expressions import And, EqualTo, GreaterThanOrEqual, LessThan, LessThanOrEqual
from pyiceberg.table import Table

from . import compute
from . import registry as reg
from .tables import (
    GOLD_TABLES,
    QUALITY_INPUT_MISSING,
    GoldTableSpec,
    ensure_gold_tables,
    rows_to_arrow,
    table_spec,
)

SILVER_NAMESPACE = "lh_silver"

# 一次 run 的结果三态。见模块 docstring 第 3 条。
STATUS_WRITTEN = "WRITTEN"
STATUS_EMPTY = "EMPTY"
STATUS_DEGRADED = "DEGRADED"

# ``compute`` 的跳过原因前缀。用前缀而不是整串匹配，是因为原因里还带着
# 具体缺了哪张表/哪个字段（排查时唯一有用的信息）。
_INPUT_PROBLEM_MARKERS = ("缺表", "缺字段")

EpochSource = Callable[[], "int | None"]


class EpochExpired(RuntimeError):
    """本进程持有的 epoch 已过期（别的实例已接管），拒绝写入。"""


class GoldPipelineError(RuntimeError):
    """管线前置条件不成立。"""


# ---------------------------------------------------------------------------
# 结果对象
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class TableOutcome:
    """一张 Gold 表的物化结果。"""

    table: str
    status: str
    rows: int
    skipped: Mapping[str, str] = field(default_factory=dict)
    quality: Mapping[str, int] = field(default_factory=dict)
    metrics: tuple[str, ...] = ()
    snapshot_id: int | None = None

    @property
    def ok(self) -> bool:
        return self.status != STATUS_DEGRADED

    def as_dict(self) -> dict[str, Any]:
        return {
            "table": self.table,
            "status": self.status,
            "rows": self.rows,
            "metrics": list(self.metrics),
            "skipped": dict(self.skipped),
            "quality": dict(self.quality),
            "snapshotId": self.snapshot_id,
        }


@dataclass(frozen=True)
class GoldRunResult:
    """一次 Gold 物化的完整结果。

    ``ok`` 只在**没有任何 DEGRADED 主题**时为真。不要用 ``rows == 0`` 判断失败：
    节假日全省零流量是合法结果，缺输入才是不合法结果。
    """

    business_date: date
    computed_at: datetime
    algorithm_version: str
    epoch: int | None
    tables: Mapping[str, TableOutcome]

    @property
    def total_rows(self) -> int:
        return sum(t.rows for t in self.tables.values())

    @property
    def degraded_tables(self) -> tuple[str, ...]:
        return tuple(sorted(n for n, t in self.tables.items() if t.status == STATUS_DEGRADED))

    @property
    def skipped_metrics(self) -> dict[str, str]:
        out: dict[str, str] = {}
        for outcome in self.tables.values():
            out.update(outcome.skipped)
        return out

    @property
    def ok(self) -> bool:
        return not self.degraded_tables

    def table(self, name: str) -> TableOutcome:
        key = reg.normalise_theme(name)
        return self.tables[key]

    def as_dict(self) -> dict[str, Any]:
        return {
            "businessDate": self.business_date.isoformat(),
            "computedAt": self.computed_at.isoformat(),
            "algorithmVersion": self.algorithm_version,
            "epoch": self.epoch,
            "ok": self.ok,
            "totalRows": self.total_rows,
            "degradedTables": list(self.degraded_tables),
            "tables": {name: outcome.as_dict() for name, outcome in self.tables.items()},
        }


# ---------------------------------------------------------------------------
# Silver 输入
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class SilverInput:
    """一次读取到的 Silver 输入快照。

    ``missing_tables`` 与 ``rows_by_table`` 是**互补**的：表不在 ``rows_by_table``
    里就等于"没有输入"，``compute`` 会把它记成 ``INPUT_MISSING`` 而不是"算出 0"。
    """

    rows_by_table: Mapping[str, list[dict[str, Any]]]
    available_columns: Mapping[str, frozenset[str]] | None
    missing_tables: tuple[str, ...]
    lookback_days: int

    def window_start(self, business_date: date) -> date:
        return business_date - timedelta(days=self.lookback_days)


def source_tables(registry: reg.MetricRegistry | None = None) -> tuple[str, ...]:
    """Gold 层所有指标声明的 Silver 输入表（去重保序）。"""

    reg_ = registry or reg.default_metric_registry()
    names: dict[str, None] = {}
    for metric in reg_.metrics_for_layer(reg.LAYER_GOLD):
        for table in metric.impl.source_tables:
            names.setdefault(table, None)
    return tuple(names)


def lookback_days_for(
    metrics: Iterable[reg.Metric],
) -> int:
    """该主题需要向前回看几天（同比 366、本月累计 31、环比 1）。

    读少了会怎样：基期行不在内存里，``pct_change`` 会得到 ``BASELINE_MISSING``，
    整列变 NULL——而 NULL 的语义是"基期确实没有数据"，于是"读漏了"被伪装成
    "去年没有数据"。所以这里取**最大值**，不取平均，也不逐指标分别读。
    """

    return max((m.impl.lookback_days for m in metrics), default=0)


def load_silver_inputs(
    catalog: Catalog,
    *,
    business_date: date,
    registry: reg.MetricRegistry | None = None,
    tables: Sequence[str] | None = None,
    namespace: str = SILVER_NAMESPACE,
) -> SilverInput:
    """按分区裁剪读取 Silver 事实表。

    只读 ``[business_date - lookback, business_date]`` 这段 ``business_date``，
    因为 Silver 按 ``days(business_date)`` 分区，谓词能真正裁掉文件。
    表不存在**不是异常**：本轮 9 张 Silver 表里有 3 张（设备可用性、事件处置、
    车辆轨迹）还没落地（见 ``tables.SILVER_PENDING_TABLES`` 的说明），
    把它们当异常会让 Gold 整天跑不起来；当 ``INPUT_MISSING`` 才能"少一张卡片"
    而不是"整块大屏白屏"。
    """

    reg_ = registry or reg.default_metric_registry()
    wanted = tuple(tables) if tables is not None else source_tables(reg_)

    lookback = 0
    for metric in reg_.metrics_for_layer(reg.LAYER_GOLD):
        if any(t in wanted for t in metric.impl.source_tables):
            lookback = max(lookback, metric.impl.lookback_days)

    start = business_date - timedelta(days=lookback)
    rows_by_table: dict[str, list[dict[str, Any]]] = {}
    available: dict[str, frozenset[str]] = {}
    missing: list[str] = []

    for name in wanted:
        try:
            table = catalog.load_table(f"{namespace}.{name}")
        except NoSuchTableError:
            missing.append(name)
            continue
        available[name] = frozenset(f.name for f in table.schema().fields)
        scan = table.scan(
            row_filter=And(
                GreaterThanOrEqual("business_date", start),
                LessThanOrEqual("business_date", business_date),
            )
        )
        rows_by_table[name] = scan.to_arrow().to_pylist()

    return SilverInput(
        rows_by_table=rows_by_table,
        available_columns=available,
        missing_tables=tuple(missing),
        lookback_days=lookback,
    )


def _injected_inputs(rows_by_table: Mapping[str, Sequence[Mapping[str, Any]]]) -> SilverInput:
    """测试/回放注入：不做列校验，按行键推断缺字段。

    ``available_columns=None`` 是有意的：注入方给的就是"全部已知列"，
    再拿一份物理 schema 去比对只会在 fixture 少写一个无关列时误报。
    """

    return SilverInput(
        rows_by_table={name: [dict(r) for r in rows] for name, rows in rows_by_table.items()},
        available_columns=None,
        missing_tables=(),
        lookback_days=0,
    )


# ---------------------------------------------------------------------------
# 写入
# ---------------------------------------------------------------------------


def overwrite_filter(spec: GoldTableSpec, business_date: date):
    """该业务日的行过滤器：``business_date = D AND window_start ∈ [D, D+1)``。

    两个条件都要：``business_date`` 定义"哪一天"，``window_start`` 区间让
    Iceberg 能按分区裁剪（5m/1h 表按 ``days(window_start)`` 分区）。
    """

    start = compute.shanghai_midnight_utc(business_date)
    end = start + timedelta(days=1)
    return And(
        EqualTo("business_date", business_date),
        GreaterThanOrEqual("window_start", start),
        LessThan("window_start", end),
    )


def write_partition(
    table: Table,
    spec: GoldTableSpec,
    rows: Sequence[Mapping[str, Any]],
    *,
    business_date: date,
    snapshot_properties: Mapping[str, str] | None = None,
) -> int | None:
    """用"删该日 + 写该日"覆盖写入，返回新快照 ID。

    空结果也要删：某天原本有 3 行，重算后正确结果是 0 行，如果不删就会留下
    3 行幽灵数据，而且它们的时间戳看起来完全正常。
    """

    props = dict(snapshot_properties or {})
    filter_ = overwrite_filter(spec, business_date)
    arrow = rows_to_arrow(spec, rows)
    if arrow.num_rows == 0:
        table.delete(delete_filter=filter_, snapshot_properties=props)
    else:
        table.overwrite(arrow, overwrite_filter=filter_, snapshot_properties=props)
    snapshot = table.current_snapshot()
    return snapshot.snapshot_id if snapshot else None


# ---------------------------------------------------------------------------
# 管线
# ---------------------------------------------------------------------------


class GoldPipeline:
    """Gold 单写入者物化器。

    ``epoch_source`` 返回当前 leader epoch（``ctl.leader_epoch.epoch``）。
    生产传 DB 查询，测试传 lambda；不传表示"离线单进程"，不做 fencing
    （离线重算工具也需要能跑，但它不能连生产库写——这是部署约束，不是代码约束）。
    """

    def __init__(
        self,
        catalog: Catalog,
        *,
        registry: reg.MetricRegistry | None = None,
        epoch_source: EpochSource | None = None,
        clock: Callable[[], datetime] | None = None,
        algorithm_version: str = compute.ALGORITHM_VERSION,
        silver_namespace: str = SILVER_NAMESPACE,
    ) -> None:
        self.catalog = catalog
        self.registry = registry or reg.default_metric_registry()
        self.epoch_source = epoch_source
        self.algorithm_version = algorithm_version
        self.silver_namespace = silver_namespace
        self._clock = clock or (lambda: datetime.now(timezone.utc).replace(tzinfo=None))

    # -- 门禁 ----------------------------------------------------------
    def _guard_epoch(self, epoch: int | None, where: str) -> None:
        """``epoch >= current`` 才允许写；读不到 current 一律拒绝。"""

        if epoch is None or self.epoch_source is None:
            return
        current = self.epoch_source()
        if current is None:
            raise EpochExpired(f"{where}: 读不到 leader epoch，按 fail-closed 拒绝写入")
        if int(epoch) < int(current):
            raise EpochExpired(
                f"{where}: 本进程 epoch={epoch} 已落后于 current={current}，"
                "说明已有新 leader 接管，拒绝写入（旧 leader 只读）"
            )

    # -- 主流程 --------------------------------------------------------
    def run(
        self,
        business_date: date | None = None,
        rows_by_table: Mapping[str, Sequence[Mapping[str, Any]]] | None = None,
        epoch: int | None = None,
        *,
        themes: Sequence[str] | None = None,
    ) -> GoldRunResult:
        """物化一个业务日的 Gold。

        ``rows_by_table`` 给定时跳过读取 Silver（fixture 注入 / 离线重放），
        但仍然走同一套求值与写入路径——否则"测试通过"证明不了"生产路径对"。
        """

        self._guard_epoch(epoch, "开始")
        now = self._clock()
        day = business_date or compute.shanghai_date(now)

        wanted = [table_spec(t) for t in themes] if themes else list(GOLD_TABLES)

        if rows_by_table is None:
            inputs = load_silver_inputs(
                self.catalog,
                business_date=day,
                registry=self.registry,
                namespace=self.silver_namespace,
            )
        else:
            inputs = _injected_inputs(rows_by_table)

        tables = ensure_gold_tables(self.catalog, tables=[s.name for s in wanted])

        outcomes: dict[str, TableOutcome] = {}
        for spec in wanted:
            metrics = self.registry.metrics_for_theme(spec.name)
            outcome = compute.compute_theme(
                spec,
                metrics,
                inputs.rows_by_table,
                business_date=day,
                computed_at=now,
                algorithm_version=self.algorithm_version,
                available_columns=inputs.available_columns,
            )
            status = classify_outcome(outcome)
            rows = [row.values for row in outcome.rows]
            quality: dict[str, int] = {}
            for row in outcome.rows:
                flag = str(row.values.get("quality_flag") or "OK")
                quality[flag] = quality.get(flag, 0) + 1

            snapshot_id: int | None = None
            if status != STATUS_DEGRADED:
                # 每张表提交前再校验一次：全量重算可能跑几十分钟，
                # 期间换 leader 是常态，不是异常。
                self._guard_epoch(epoch, f"{spec.name} 提交前")
                snapshot_id = write_partition(
                    tables[spec.name],
                    spec,
                    rows,
                    business_date=day,
                    snapshot_properties={
                        "lakehouse.business_date": day.isoformat(),
                        "lakehouse.algorithm_version": self.algorithm_version,
                        "lakehouse.epoch": "" if epoch is None else str(epoch),
                        "lakehouse.rows": str(len(rows)),
                    },
                )

            outcomes[spec.name] = TableOutcome(
                table=spec.identifier,
                status=status,
                rows=len(rows),
                skipped=dict(outcome.skipped),
                quality=quality,
                metrics=tuple(m.metric_id for m in metrics if m.impl.produces_rows),
                snapshot_id=snapshot_id,
            )

        return GoldRunResult(
            business_date=day,
            computed_at=now,
            algorithm_version=self.algorithm_version,
            epoch=epoch,
            tables=outcomes,
        )


def classify_outcome(outcome: compute.ComputeOutcome) -> str:
    """三态判定：输入问题 → DEGRADED；否则零行 → EMPTY；否则 WRITTEN。

    公开给双跑用：双跑必须先知道"这一轮该不该写"，才能判断"表里没有行"是
    数据问题还是**故意的**（DEGRADED 不写不删）。判错方向会把"按设计跳过"
    报成"丢了 1 行"，于是双跑永远红、没人再看它。
    """

    reasons = list(outcome.skipped.values())
    if any(any(marker in reason for marker in _INPUT_PROBLEM_MARKERS) for reason in reasons):
        return STATUS_DEGRADED
    return STATUS_WRITTEN if outcome.rows else STATUS_EMPTY


#: 兼容旧名：内部调用点保留 ``_classify`` 读起来更短，但对外只认 ``classify_outcome``。
_classify = classify_outcome


# ---------------------------------------------------------------------------
# 便利函数
# ---------------------------------------------------------------------------


def run_gold(
    catalog: Catalog,
    business_date: date | None = None,
    *,
    epoch: int | None = None,
    rows_by_table: Mapping[str, Sequence[Mapping[str, Any]]] | None = None,
    epoch_source: EpochSource | None = None,
    clock: Callable[[], datetime] | None = None,
    registry: reg.MetricRegistry | None = None,
) -> GoldRunResult:
    """一行调用版本，给 CLI / 调度器用。"""

    return GoldPipeline(
        catalog,
        registry=registry,
        epoch_source=epoch_source,
        clock=clock,
    ).run(business_date=business_date, rows_by_table=rows_by_table, epoch=epoch)


__all__ = [
    "EpochExpired",
    "GoldPipeline",
    "GoldPipelineError",
    "GoldRunResult",
    "SilverInput",
    "STATUS_DEGRADED",
    "STATUS_EMPTY",
    "STATUS_WRITTEN",
    "TableOutcome",
    "classify_outcome",
    "load_silver_inputs",
    "lookback_days_for",
    "overwrite_filter",
    "run_gold",
    "source_tables",
    "write_partition",
]
