"""指标注册表：``appendix/C-指标注册表.csv`` 的运行时视图 + 计算实现绑定。

为什么要有这一层
----------------
35 个指标的口径（分子/分母/去重键/阈值/近似标记）散落在 8 个旧 Controller 里，
每一处都是"上一次改口径时漏改的另一半"。事故形态固定：分母补了 ``type='NORMAL'``，
分子没补，两个数看起来都对，加起来对不上（09 §9.5 实例 4 就是这么来的）。

所以本模块只做一件事：**CSV 是唯一口径源，代码只声明"怎么算"，不声明"算多少"**。

- 分子/分母/去重键/阈值/近似/status 全部从 CSV 逐字读入，代码里不出现第二份；
- 代码侧只登记"这个 metricId 用哪张 Silver 表、按什么字段、什么粒度聚合"，
  这份登记表（``_IMPLS``）与 CSV 的 metricId 必须**双向一一对应**：
  CSV 有而代码没有 → ``load_metric_registry()`` 直接抛错（不许有指标没实现）；
  代码有而 CSV 没有 → 同样抛错（不许私造指标）。
- ``metricId`` 逐字比对，不做大小写归一、不做别名——别名是口径分叉的第一步。

``BLOCKED_BUSINESS`` / ``DEPRECATED`` 的处理也是口径的一部分
-----------------------------------------------------------
- 旧实现里 ``service_area.customer_average_price`` 是硬编码 31.04、``cash_consume_ratio``
  是 1.84、``electronic_payment_ratio`` 是 3.06。这三个数字没有任何来源，
  写进 Gold 就等于把"不知道"包装成"知道"。本模块把它们登记为 ``blocked``：
  有实现（实现就是"拒绝产出"），但不产出任何列、任何行。
- ``bigscreen.toll.yd_percentage`` 注册表标 ``DEPRECATED``，阈值 ``none``，
  登记为 ``deprecated``：同样不产出。保留登记是为了让"曾经有过这个数"可追溯，
  而不是为了继续算它。
"""

from __future__ import annotations

import csv
from dataclasses import dataclass
from functools import lru_cache
from pathlib import Path
from typing import Any, Iterator

from ..registry import repo_root

REGISTRY_RELPATH = Path("docs/unified-platform/appendix/C-指标注册表.csv")

# ---------------------------------------------------------------------------
# 9 个 Gold 主题（03 §4.4）。主题名 = Gold 表名去掉 lh_gold. 前缀。
# ---------------------------------------------------------------------------
THEME_GANTRY_5M = "dws_gantry_traffic_5m"
THEME_STATION_5M = "dws_station_traffic_5m"
THEME_SECTION_1H = "dws_section_traffic_1h"
THEME_BOUNDARY_1D = "dws_boundary_traffic_1d"
THEME_SERVICE_AREA_1H = "dws_service_area_traffic_1h"
THEME_TOLL_FEE_1D = "dws_toll_fee_1d"
THEME_EQUIPMENT_1D = "dws_equipment_availability_1d"
THEME_INCIDENT_1D = "dws_incident_1d"
THEME_TRAJECTORY_1D = "dws_trajectory_1d"

THEMES: tuple[str, ...] = (
    THEME_GANTRY_5M,
    THEME_STATION_5M,
    THEME_SECTION_1H,
    THEME_BOUNDARY_1D,
    THEME_SERVICE_AREA_1H,
    THEME_TOLL_FEE_1D,
    THEME_EQUIPMENT_1D,
    THEME_INCIDENT_1D,
    THEME_TRAJECTORY_1D,
)

# 不落 Gold 的指标层：导出与新鲜度在 API/导出链路运行时算，进 Gold 反而会
# 让"指标表"混进"链路自检值"，读的人分不清哪个是业务数（00 §3.2 只冻结 9 张表）。
LAYER_GOLD = "gold"
LAYER_API = "api"

# ---------------------------------------------------------------------------
# 计算种类。每一种对应 compute.py 里唯一的求值分支，
# 加一种就要在 compute.py 里补一个分支并补负向用例，不许"顺手"塞进别处。
# ---------------------------------------------------------------------------
KIND_COUNT_DISTINCT = "count_distinct"  # COUNT(DISTINCT 去重键)
KIND_COUNT_ROWS = "count_rows"  # COUNT(*) [WHERE filter]
KIND_SUM = "sum"  # SUM(字段)
KIND_RATIO = "ratio"  # 分子/分母（可为加权均值）
KIND_DELTA = "delta"  # 分子 - 分母（在场数）
KIND_PCT_CHANGE = "pct_change"  # (本期-基期)/基期 × 100
KIND_BLOCKED = "blocked"  # 业务口径未定，拒绝产出
KIND_DEPRECATED = "deprecated"  # 已废弃，拒绝产出
KIND_RUNTIME = "runtime"  # 运行时自检值，由调用方注入上下文

KINDS: tuple[str, ...] = (
    KIND_COUNT_DISTINCT,
    KIND_COUNT_ROWS,
    KIND_SUM,
    KIND_RATIO,
    KIND_DELTA,
    KIND_PCT_CHANGE,
    KIND_BLOCKED,
    KIND_DEPRECATED,
    KIND_RUNTIME,
)

# 单侧聚合方式。空字符串表示"按 kind 推导"，只有语义与 kind 默认值不同时才显式写。
AGG_SUM = "sum"
AGG_COUNT = "count"
AGG_COUNT_DISTINCT = "count_distinct"

AGGS: tuple[str, ...] = (AGG_SUM, AGG_COUNT, AGG_COUNT_DISTINCT)

VALUE_LONG = "long"
VALUE_DOUBLE = "double"

GRAIN_5M = "5m"
GRAIN_1H = "1h"
GRAIN_1D = "1d"
GRAIN_NONE = "none"

GRAINS: tuple[str, ...] = (GRAIN_5M, GRAIN_1H, GRAIN_1D, GRAIN_NONE)


class MetricRegistryError(RuntimeError):
    """注册表与实现不一致。宁可启动失败，也不要带着缺口算数。"""


# ---------------------------------------------------------------------------
# CSV 行
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class MetricDef:
    """CSV 里的一行，字段逐字保留（含"分子"这种给人看的自然语言描述）。"""

    metric_id: str
    name_cn: str
    endpoint: str
    legacy_ref: str
    legacy_formula: str
    unit: str
    numerator: str
    denominator: str
    distinct_key: str
    timezone: str
    approximate: bool
    tolerance_text: str
    tolerance_rule: str
    owner: str
    version: str
    status: str

    @property
    def blocked(self) -> bool:
        return self.status.startswith("BLOCKED")

    @property
    def deprecated(self) -> bool:
        return self.status.upper() == "DEPRECATED"


# ---------------------------------------------------------------------------
# 代码侧实现声明
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class MetricImpl:
    """"怎么算"的声明。刻意不含阈值：阈值只能来自 CSV。"""

    metric_id: str
    layer: str
    theme: str | None
    column: str | None
    value_type: str
    grain: str
    dims: tuple[str, ...]
    kind: str
    source_tables: tuple[str, ...] = ()
    numerator_field: str | None = None
    denominator_field: str | None = None
    filter_field: str | None = None
    filter_values: tuple[str, ...] = ()
    # 分子/分母各自的聚合方式与过滤条件。
    # 为什么必须分开：trajectory.complete_rate 的分子是"COMPLETE 的轨迹"，
    # 分母是"全部轨迹"，共用一个 filter 会把分母也过滤掉，算出恒等于 1.0 的假完美值。
    numerator_agg: str = ""
    denominator_agg: str = ""
    numerator_filter_field: str | None = None
    numerator_filter_values: tuple[str, ...] = ()
    denominator_filter_field: str | None = None
    denominator_filter_values: tuple[str, ...] = ()
    # 比率是否以百分数表达（×100）。pp 类阈值的指标必须是百分数。
    ratio_percent: bool = False
    # 求值结果 → 列声明单位的**入库**换算。只用于"源字段单位与列单位不同"的情形：
    # 例如 ``handle_seconds`` / ``stay_seconds`` 求和后是秒，而列声明是分钟。
    # 为什么不用 display_divisor：那个是"分 → 万元"这类**展示**换算，
    # 刻意不参与入库（金额入库永远是整数分，见 09 §1.4）；
    # 秒→分是口径本身的换算，不换算就等于把 900 秒记成 900 分钟。
    value_scale: float = 1.0
    # 分子单位 → CSV 声明单位的换算除数。金额统一以"分"入库（09 §1.4），
    # 展示成"万元/亿元"只发生在展示层，入库值永不做浮点除法，避免 0 分差被吃掉。
    display_divisor: float = 1.0
    # 需要向前回看的自然日数：环比 1 天、本月累计 31 天、同比 366 天。
    # 写 0 表示只用目标窗口内的数据。
    lookback_days: int = 0
    baseline: str | None = None
    # 分子为空的行**不进分母**。
    # 为什么需要：``incident.avg_handle_minutes`` 的分子是 ``handle_seconds``
    # （未解除事件为空）、分母是 ``COUNT(DISTINCT incident_id)``。SUM 会跳过空值
    # 但 COUNT 不会，于是"未解除事件"被算成"处置了 0 分钟"，平均值被系统性拉低，
    # 而且看起来完全正常（09 §9.5 的同类事故：分子分母不同集合）。
    # 置 True 时，分子字段为空的行在**两侧**都被排除，保证"同一个集合求平均"。
    pairs_on_numerator: bool = False
    note: str = ""

    @property
    def produces_rows(self) -> bool:
        return self.kind not in (KIND_BLOCKED, KIND_DEPRECATED, KIND_RUNTIME)


# ---------------------------------------------------------------------------
# 合并视图
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class Metric:
    definition: MetricDef
    impl: MetricImpl

    @property
    def metric_id(self) -> str:
        return self.definition.metric_id

    @property
    def theme(self) -> str | None:
        return self.impl.theme

    @property
    def column(self) -> str | None:
        return self.impl.column

    @property
    def kind(self) -> str:
        return self.impl.kind

    @property
    def approximate(self) -> bool:
        return self.definition.approximate

    def to_display(self, value: float | int | None) -> float | None:
        """入库值 → CSV 声明单位。金额只有在这里才除以 100/1e4/1e8。"""
        if value is None:
            return None
        divisor = self.impl.display_divisor
        if divisor == 1.0:
            return float(value)
        return float(value) / divisor


@dataclass(frozen=True)
class MetricRegistry:
    source_path: Path
    metrics: tuple[Metric, ...]

    def __iter__(self) -> Iterator[Metric]:
        return iter(self.metrics)

    def __len__(self) -> int:
        return len(self.metrics)

    def get(self, metric_id: str) -> Metric:
        for m in self.metrics:
            if m.metric_id == metric_id:
                return m
        raise MetricRegistryError(f"未登记的指标 {metric_id}")

    def by_id(self) -> dict[str, Metric]:
        return {m.metric_id: m for m in self.metrics}

    def metrics_for_theme(self, theme: str) -> tuple[Metric, ...]:
        key = normalise_theme(theme)
        return tuple(m for m in self.metrics if m.theme == key)

    def metrics_for_layer(self, layer: str) -> tuple[Metric, ...]:
        return tuple(m for m in self.metrics if m.impl.layer == layer)

    def materialized(self) -> tuple[Metric, ...]:
        """真正会写进 Gold 表的指标（排除 blocked/deprecated/runtime）。"""
        return tuple(m for m in self.metrics if m.impl.produces_rows)


def normalise_theme(theme: str) -> str:
    """接受 ``lh_gold.dws_x`` / ``dws_x`` / ``x`` 三种写法，但**不做**模糊匹配。

    只去掉库前缀，不做大小写与别名归一：写错主题名就抛错，不要"猜一个最像的"。
    """

    raw = theme.strip()
    if raw.startswith("lh_gold."):
        raw = raw[len("lh_gold.") :]
    if not raw.startswith("dws_"):
        candidate = f"dws_{raw}"
        if candidate in THEMES:
            return candidate
        raise MetricRegistryError(f"未知 Gold 主题 {theme!r}，可选：{', '.join(THEMES)}")
    # 带 dws_ 前缀也必须查表：写错一个字符（dws_gantry_traffic_5）不能靠
    # "前缀对就放行"混过去，否则错误会推迟到建表时才炸。
    if raw in THEMES:
        return raw
    raise MetricRegistryError(f"未知 Gold 主题 {theme!r}，可选：{', '.join(THEMES)}")


# ---------------------------------------------------------------------------
# 实现登记表
# ---------------------------------------------------------------------------
# 字段说明见 MetricImpl。这里的每个条目都要能在 CSV 找到同名 metricId，
# 反之亦然（load_metric_registry 双向校验）。
#
# 关于"共享列"：traffic.rank.gantry 与 traffic.flow.series 是同一个度量
# （门架抓拍事件数）的两种呈现（列表 vs 排名），因此共用 capture_cnt 列。
# 允许共享的前提是"度量的（粒度, 维度, 过滤, 聚合）完全一致"，
# 这条前提由 _validate_shared_columns 在加载时强制校验——一旦有人只改了
# 排名口径的过滤条件，两个指标就会在共享列上互相污染，必须当场失败。

_IMPLS: tuple[MetricImpl, ...] = (
    # ---------------- 门架 5 分钟 ----------------
    MetricImpl(
        metric_id="highway.overview.total_flow",
        layer=LAYER_GOLD,
        theme=THEME_GANTRY_5M,
        column="total_flow_cnt",
        value_type=VALUE_LONG,
        grain=GRAIN_5M,
        dims=(),  # 全省口径，不按门架拆；见 compute.ALL_SCOPE
        kind=KIND_COUNT_DISTINCT,
        source_tables=("dwd_gantry_capture",),
        numerator_field="event_id",
        note="大屏「全省总流量」是去重后的事件数，不是各来源抓拍数的和——"
        "各来源有重叠门架，直接相加会重复计数（CSV 旧公式列已注明「需按指标口径去重」）。",
    ),
    MetricImpl(
        metric_id="traffic.flow.series",
        layer=LAYER_GOLD,
        theme=THEME_GANTRY_5M,
        column="capture_cnt",
        value_type=VALUE_LONG,
        grain=GRAIN_5M,
        dims=("gantry_id", "travel_direction"),
        kind=KIND_COUNT_DISTINCT,
        source_tables=("dwd_gantry_capture",),
        numerator_field="event_id",
    ),
    MetricImpl(
        metric_id="traffic.rank.gantry",
        layer=LAYER_GOLD,
        theme=THEME_GANTRY_5M,
        column="capture_cnt",
        value_type=VALUE_LONG,
        grain=GRAIN_5M,
        dims=("gantry_id", "travel_direction"),
        kind=KIND_COUNT_DISTINCT,
        source_tables=("dwd_gantry_capture",),
        numerator_field="event_id",
        note="排名是读取侧排序，存储与 traffic.flow.series 同列；"
        "阈值 topn:0.99 由双跑比对在集合层面校验（gold/dualrun.py 的 _compare_rank）。",
    ),
    MetricImpl(
        metric_id="traffic.flow.passenger",
        layer=LAYER_GOLD,
        theme=THEME_GANTRY_5M,
        column="passenger_cnt",
        value_type=VALUE_LONG,
        grain=GRAIN_5M,
        dims=("gantry_id", "travel_direction"),
        kind=KIND_COUNT_ROWS,
        source_tables=("dwd_gantry_capture",),
        filter_field="vehicle_type_code",
        filter_values=("CAR", "BUS"),  # 09 §1.6：CAR≤9 座、BUS>9 座，都算客车
        display_divisor=10_000.0,  # 辆 → 万辆（CSV 单位列）
        note="CSV 单位写「万辆」、分子写「客车事件数」：入库保持整数辆，"
        "只在展示时除 1e4。旧实现用「占比×总流量」反推，比例四舍五入后无法复原，"
        "这正是双跑会差几辆的根因。",
    ),
    MetricImpl(
        metric_id="traffic.flow.truck",
        layer=LAYER_GOLD,
        theme=THEME_GANTRY_5M,
        column="truck_cnt",
        value_type=VALUE_LONG,
        grain=GRAIN_5M,
        dims=("gantry_id", "travel_direction"),
        kind=KIND_COUNT_ROWS,
        source_tables=("dwd_gantry_capture",),
        filter_field="vehicle_type_code",
        filter_values=("TRUCK",),
        display_divisor=10_000.0,
        note="只算 TRUCK（09 M-003）。02 §7.3 的 heavy_cnt 是 TRUCK+BUS，"
        "两者不是一回事，所以分列存，禁止互相顶替。",
    ),
    # ---------------- 收费站 5 分钟 ----------------
    MetricImpl(
        metric_id="traffic.rank.toll",
        layer=LAYER_GOLD,
        theme=THEME_STATION_5M,
        column="capture_cnt",
        value_type=VALUE_LONG,
        grain=GRAIN_5M,
        dims=("station_id", "passage_direction"),
        kind=KIND_COUNT_DISTINCT,
        source_tables=("dwd_station_capture",),
        numerator_field="event_id",
    ),
    # ---------------- 路段 1 小时 ----------------
    MetricImpl(
        metric_id="traffic.rank.section",
        layer=LAYER_GOLD,
        theme=THEME_SECTION_1H,
        column="capture_cnt",
        value_type=VALUE_LONG,
        grain=GRAIN_1H,
        dims=("section_code", "travel_direction"),
        kind=KIND_COUNT_DISTINCT,
        source_tables=("dwd_gantry_capture",),
        numerator_field="event_id",
        note="路段流量按门架事实聚合（09 M-006 定义为断面流量，取路段内门架）。"
        "v1.2 已删除「门架求和」歧义，所以这里不再引入第二个去重键。",
    ),
    # ---------------- 省界 1 日 ----------------
    MetricImpl(
        metric_id="traffic.rank.boundary",
        layer=LAYER_GOLD,
        theme=THEME_BOUNDARY_1D,
        column="capture_cnt",
        value_type=VALUE_LONG,
        grain=GRAIN_1D,
        dims=("boundary_id",),
        kind=KIND_COUNT_DISTINCT,
        source_tables=("dwd_boundary_capture",),
        numerator_field="event_id",
    ),
    MetricImpl(
        metric_id="boundary.cross_province_flow",
        layer=LAYER_GOLD,
        theme=THEME_BOUNDARY_1D,
        column="distinct_vehicle_cnt",
        value_type=VALUE_LONG,
        grain=GRAIN_1D,
        dims=("boundary_id",),
        kind=KIND_COUNT_DISTINCT,
        source_tables=("dwd_boundary_capture",),
        numerator_field="plate_key",  # CSV 去重键：plateToken+日
        note="CSV 标「近似」：跨日/跨窗口去重应走 HLL，本实现是窗口内精确去重，"
        "对外必须带 approximate=true（09 §1.3）。",
    ),
    MetricImpl(
        metric_id="boundary.weight_total",
        layer=LAYER_GOLD,
        theme=THEME_BOUNDARY_1D,
        column="weight_kg_total",
        value_type=VALUE_LONG,
        grain=GRAIN_1D,
        # 全省口径（仅 * 行）：dws_boundary_traffic_1d 没有 weigh_point_id 列，
        # 称重点粒度无处可放。若按 weigh_point_id 分组，所有称重行会落进
        # 同一个 UNKNOWN 维度行——一个看起来像"某个省界"的假维度值。
        # 需要称重点明细时读 Silver，不要在这里加列（加列要改 03 §4.4）。
        dims=(),
        kind=KIND_SUM,
        source_tables=("dwd_weigh_event",),
        numerator_field="weight_kg",
        note="CSV 去重键是称重 datauuid，但 Gold 表按省界日粒度落库："
        "本列只给全省合计（* 行），按省界拆需要 weigh_event 带 boundary_id（当前 Silver 不带）。",
    ),
    # ---------------- 服务区 1 小时 ----------------
    MetricImpl(
        metric_id="service_area.yesterday_revenue",
        layer=LAYER_GOLD,
        theme=THEME_SERVICE_AREA_1H,
        column="revenue_fen",
        value_type=VALUE_LONG,
        grain=GRAIN_1D,
        dims=("service_area_id",),
        kind=KIND_SUM,
        # 第三轮改读营收事实表（ADR-068）：营收不是过车事件的属性，
        # 写进 dwd_service_area_capture 会被过车次数重复计入（SUM 放大 N 倍）。
        source_tables=("dwd_service_area_revenue",),
        numerator_field="revenue_fen",
        display_divisor=1_000_000.0,  # 分 → 万元
        note="营收来自收银/结算，不是抓拍：独立成日粒度事实表"
        "dwd_service_area_revenue。该表当前**无生产者**（12 个来源没有营收源），"
        "所以本指标仍为 INPUT_MISSING——这是数据缺口，不是契约违约，"
        "绝不填 0（填 0 等于宣布「昨天服务区一分钱没收到」）。",
    ),
    MetricImpl(
        metric_id="service_area.on_site_estimate",
        layer=LAYER_GOLD,
        theme=THEME_SERVICE_AREA_1H,
        column="on_site_cnt",
        value_type=VALUE_LONG,
        grain=GRAIN_1H,
        dims=("service_area_id",),
        kind=KIND_DELTA,
        source_tables=("dwd_service_area_capture",),
        numerator_agg=AGG_COUNT,
        numerator_filter_field="passage_direction",
        numerator_filter_values=("ENTRY",),
        denominator_agg=AGG_COUNT,
        denominator_filter_field="passage_direction",
        denominator_filter_values=("EXIT",),
        lookback_days=1,  # 4 小时滑动窗口跨 1h 桶，回看 1 天足够
        note="v1.2 改为 4 小时滑动窗口（09 §9.5 实例 3），不是「累计进入-离开」；"
        "配对失败率 >5% 标 LOW_CONFIDENCE。",
    ),
    MetricImpl(
        metric_id="service_area.avg_stay_minutes",
        layer=LAYER_GOLD,
        theme=THEME_SERVICE_AREA_1H,
        column="avg_stay_minutes",
        value_type=VALUE_DOUBLE,
        grain=GRAIN_1H,
        dims=("service_area_id",),
        kind=KIND_RATIO,
        source_tables=("dwd_service_area_capture",),
        numerator_field="stay_seconds",
        denominator_field="plate_key",
        denominator_agg=AGG_COUNT_DISTINCT,
        value_scale=1.0 / 60.0,  # 秒 → 分钟
        note="分母是车辆数（去重 plate_key），不是事件数；一车多事件会拉低均值。"
        "分子是秒，列声明是分钟，所以入库前必须 ÷60——旧实现直接拿秒当分钟，"
        "算出来的「平均停留 600」在报表上会被读成 10 小时。",
    ),
    MetricImpl(
        metric_id="service_area.customer_average_price",
        layer=LAYER_GOLD,
        theme=THEME_SERVICE_AREA_1H,
        column=None,
        value_type=VALUE_DOUBLE,
        grain=GRAIN_NONE,
        dims=(),
        kind=KIND_BLOCKED,
        note="旧实现 ServiceCloudServiceImpl:70 硬编码 31.04，无来源。",
    ),
    MetricImpl(
        metric_id="service_area.cash_consume_ratio",
        layer=LAYER_GOLD,
        theme=THEME_SERVICE_AREA_1H,
        column=None,
        value_type=VALUE_DOUBLE,
        grain=GRAIN_NONE,
        dims=(),
        kind=KIND_BLOCKED,
        note="旧实现 ServiceCloudServiceImpl:71 硬编码 1.84，无来源。",
    ),
    MetricImpl(
        metric_id="service_area.electronic_payment_ratio",
        layer=LAYER_GOLD,
        theme=THEME_SERVICE_AREA_1H,
        column=None,
        value_type=VALUE_DOUBLE,
        grain=GRAIN_NONE,
        dims=(),
        kind=KIND_BLOCKED,
        note="旧实现 ServiceCloudServiceImpl:72 硬编码 3.06，无来源。",
    ),
    # ---------------- 收费 1 日 ----------------
    MetricImpl(
        metric_id="highway.overview.received_fee",
        layer=LAYER_GOLD,
        theme=THEME_TOLL_FEE_1D,
        column="province_fee_fen",
        value_type=VALUE_LONG,
        grain=GRAIN_1D,
        dims=(),
        kind=KIND_SUM,
        source_tables=("dwd_toll_transaction",),
        numerator_field="fee_amount_fen",
        filter_field="transaction_type",
        filter_values=("NORMAL",),
        note="全省实收与 toll.summary.received_fee 分列：一个不分组、一个按站×机构，"
        "共用一列会让「把明细加起来对总数」变成不可能。",
    ),
    MetricImpl(
        metric_id="toll.summary.received_fee",
        layer=LAYER_GOLD,
        theme=THEME_TOLL_FEE_1D,
        column="fee_fen",
        value_type=VALUE_LONG,
        grain=GRAIN_1D,
        dims=("station_id", "org_code"),
        kind=KIND_SUM,
        source_tables=("dwd_toll_transaction",),
        numerator_field="fee_amount_fen",
        filter_field="transaction_type",
        filter_values=("NORMAL",),
        note="不含冲正（09 §3：冲正单列 M-016，不与正常交易相减）。",
    ),
    MetricImpl(
        metric_id="toll.summary.transaction_count",
        layer=LAYER_GOLD,
        theme=THEME_TOLL_FEE_1D,
        column="transaction_cnt",
        value_type=VALUE_LONG,
        grain=GRAIN_1D,
        dims=("station_id", "org_code"),
        kind=KIND_COUNT_ROWS,
        source_tables=("dwd_toll_transaction",),
        filter_field="transaction_type",
        filter_values=("NORMAL",),
        note="v1.2 补 WHERE type='NORMAL'（09 §9.5 实例 4）：分子含冲正、分母不含，"
        "旧实现因此有 2.04% 的分母差。",
    ),
    MetricImpl(
        metric_id="toll.summary.yoy",
        layer=LAYER_GOLD,
        theme=THEME_TOLL_FEE_1D,
        column="yoy_pct",
        value_type=VALUE_DOUBLE,
        grain=GRAIN_1D,
        dims=("station_id", "org_code"),
        kind=KIND_PCT_CHANGE,
        source_tables=("dwd_toll_transaction",),
        numerator_field="fee_amount_fen",
        filter_field="transaction_type",
        filter_values=("NORMAL",),
        lookback_days=366,
        baseline="prev_year",
        note="同期无数据时返回 NULL（不是 0%）：0% 会被读成「收费与去年持平」，"
        "而真相是「去年这段没有数据」。",
    ),
    MetricImpl(
        metric_id="toll.summary.mom",
        layer=LAYER_GOLD,
        theme=THEME_TOLL_FEE_1D,
        column="mom_pct",
        value_type=VALUE_DOUBLE,
        grain=GRAIN_1D,
        dims=("station_id", "org_code"),
        kind=KIND_PCT_CHANGE,
        source_tables=("dwd_toll_transaction",),
        numerator_field="fee_amount_fen",
        filter_field="transaction_type",
        filter_values=("NORMAL",),
        lookback_days=1,
        baseline="prev_period",
    ),
    MetricImpl(
        metric_id="toll.fee_profile.cur_month_income",
        layer=LAYER_GOLD,
        theme=THEME_TOLL_FEE_1D,
        column="month_income_fen",
        value_type=VALUE_LONG,
        grain=GRAIN_1D,
        dims=(),
        kind=KIND_SUM,
        source_tables=("dwd_toll_transaction",),
        numerator_field="fee_amount_fen",
        filter_field="transaction_type",
        filter_values=("NORMAL",),
        display_divisor=1_000_000.0,  # 分 → 万元（CSV 阈值列写"原始万元 0 差"）
        lookback_days=31,
        baseline="month_to_date",
        note="CSV 阈值「原始万元 0 差」：比对必须在万元上做，"
        "所以入库仍存整数分，比对前再除 1e6，避免先四舍五入到 2 位再比。",
    ),
    MetricImpl(
        metric_id="toll.fee_profile.cur_month_ratio",
        layer=LAYER_GOLD,
        theme=THEME_TOLL_FEE_1D,
        column="month_ratio_pct",
        value_type=VALUE_DOUBLE,
        grain=GRAIN_1D,
        dims=(),
        kind=KIND_RATIO,
        ratio_percent=True,
        source_tables=("dwd_toll_transaction",),
        numerator_field="fee_amount_fen",
        filter_field="transaction_type",
        filter_values=("NORMAL",),
        lookback_days=366,
        baseline="year_to_date",
        note="分子=本月累计、分母=本年累计；分母为 0（年初首日）返回 NULL。",
    ),
    MetricImpl(
        metric_id="toll.car_truck_flow",
        layer=LAYER_GOLD,
        theme=THEME_TOLL_FEE_1D,
        column="car_truck_ratio",
        value_type=VALUE_DOUBLE,
        grain=GRAIN_1D,
        dims=(),
        kind=KIND_RATIO,
        source_tables=("dwd_toll_transaction",),
        numerator_agg=AGG_COUNT,
        numerator_filter_field="vehicle_type_code",
        numerator_filter_values=("CAR", "BUS"),
        denominator_agg=AGG_COUNT,
        denominator_filter_field="vehicle_type_code",
        denominator_filter_values=("TRUCK",),
        filter_field="transaction_type",
        filter_values=("NORMAL",),
        note="CSV 名「客货比」、单位「万辆」、分子「客/货流量」三者互相矛盾："
        "按分子实现为客车流量/货车流量（比值）。货车为 0 时返回 NULL，不返回 inf。"
        "只算 NORMAL 交易：冲正（REVERSAL）是记账更正，不是一次通行，"
        "计进流量会把客货比抬高（09 §3 的「收费额不含冲正」同理）。",
    ),
    MetricImpl(
        metric_id="bigscreen.toll.yd_percentage",
        layer=LAYER_GOLD,
        theme=THEME_TOLL_FEE_1D,
        column=None,
        value_type=VALUE_DOUBLE,
        grain=GRAIN_NONE,
        dims=(),
        kind=KIND_DEPRECATED,
        note="count×100÷288 是「当日已完成窗口占比」，与「收费完成率」同名的旧口径，"
        "阈值 none，不产出。",
    ),
    # ---------------- 设备 1 日 ----------------
    MetricImpl(
        metric_id="highway.overview.equipment_online_rate",
        layer=LAYER_GOLD,
        theme=THEME_EQUIPMENT_1D,
        column="province_online_rate",
        value_type=VALUE_DOUBLE,
        grain=GRAIN_1D,
        dims=(),
        kind=KIND_RATIO,
        source_tables=("dwd_device_availability",),
        numerator_field="online_minutes",
        denominator_field="expected_minutes",
        note="全省与按类型分列存：比率列不能被 SUM，混在一列会被下游加总成 >1。",
    ),
    MetricImpl(
        metric_id="equipment.online_rate",
        layer=LAYER_GOLD,
        theme=THEME_EQUIPMENT_1D,
        column="online_rate",
        value_type=VALUE_DOUBLE,
        grain=GRAIN_1D,
        dims=("device_type", "org_code"),
        kind=KIND_RATIO,
        source_tables=("dwd_device_availability",),
        numerator_field="online_minutes",
        denominator_field="expected_minutes",
        note="应在线分钟需扣除计划维护（09 §5 口径）；缺报 >10 分钟计离线。",
    ),
    MetricImpl(
        metric_id="equipment.collection_completeness",
        layer=LAYER_GOLD,
        theme=THEME_EQUIPMENT_1D,
        column="completeness_rate",
        value_type=VALUE_DOUBLE,
        grain=GRAIN_1D,
        dims=("device_type", "org_code"),
        kind=KIND_RATIO,
        source_tables=("dwd_device_availability",),
        numerator_field="actual_samples",
        denominator_field="expected_samples",
    ),
    # ---------------- 事件 1 日 ----------------
    MetricImpl(
        metric_id="highway.overview.incident_count",
        layer=LAYER_GOLD,
        theme=THEME_INCIDENT_1D,
        column="province_incident_cnt",
        value_type=VALUE_LONG,
        grain=GRAIN_1D,
        dims=(),
        kind=KIND_COUNT_DISTINCT,
        source_tables=("dwd_incident",),
        numerator_field="incident_id",
    ),
    MetricImpl(
        metric_id="incident.count",
        layer=LAYER_GOLD,
        theme=THEME_INCIDENT_1D,
        column="incident_cnt",
        value_type=VALUE_LONG,
        grain=GRAIN_1D,
        dims=("section_code", "incident_type"),
        kind=KIND_COUNT_DISTINCT,
        source_tables=("dwd_incident",),
        numerator_field="incident_id",
        note="按生命周期去重：同一事件多次状态变更只计 1 次（09 §5）。",
    ),
    MetricImpl(
        metric_id="incident.avg_handle_minutes",
        layer=LAYER_GOLD,
        theme=THEME_INCIDENT_1D,
        column="avg_handle_minutes",
        value_type=VALUE_DOUBLE,
        grain=GRAIN_1D,
        dims=("section_code", "incident_type"),
        kind=KIND_RATIO,
        source_tables=("dwd_incident",),
        numerator_field="handle_seconds",
        denominator_field="incident_id",
        denominator_agg=AGG_COUNT_DISTINCT,
        value_scale=1.0 / 60.0,  # 秒 → 分钟
        pairs_on_numerator=True,
        note="起点用「发现时间」（09 §10 待确认项的默认值），不是接报时间。"
        "处置时长以秒上报、以分钟展示，入库前 ÷60；直接写秒会让「平均处置 900」"
        "看起来像 15 小时。未解除事件（handle_seconds 为空）不进分母："
        "否则它会被算成「处置了 0 分钟」，把均值拉低。",
    ),
    # ---------------- 轨迹 1 日 ----------------
    MetricImpl(
        metric_id="trajectory.complete_rate",
        layer=LAYER_GOLD,
        theme=THEME_TRAJECTORY_1D,
        column="complete_rate",
        value_type=VALUE_DOUBLE,
        grain=GRAIN_1D,
        dims=("org_code", "vehicle_type_code"),
        kind=KIND_RATIO,
        source_tables=("dwd_vehicle_trajectory",),
        numerator_field="trajectory_id",
        numerator_agg=AGG_COUNT_DISTINCT,
        numerator_filter_field="completion_status",
        numerator_filter_values=("COMPLETE",),
        denominator_field="trajectory_id",
        denominator_agg=AGG_COUNT_DISTINCT,
        note="分母 = 已闭合 + 已确认不闭合，排除在途（09 §9.5 实例 5）；"
        "跨日轨迹归入口日。",
    ),
    MetricImpl(
        metric_id="vehicle.distinct_daily",
        layer=LAYER_GOLD,
        theme=THEME_TRAJECTORY_1D,
        column="distinct_vehicle_cnt",
        value_type=VALUE_LONG,
        grain=GRAIN_1D,
        dims=("org_code", "vehicle_type_code"),
        kind=KIND_COUNT_DISTINCT,
        source_tables=("dwd_vehicle_trajectory",),
        numerator_field="plate_key",
        note="禁止跨日 SUM(car_cnt) 当去重车辆数（09 §9.3）；90 天内精确，"
        "跨日汇总才走 HLL，所以本列只在日粒度上可信。",
    ),
    # ---------------- 运行时（不落 Gold） ----------------
    MetricImpl(
        metric_id="export.task.rows",
        layer=LAYER_API,
        theme=None,
        column=None,
        value_type=VALUE_LONG,
        grain=GRAIN_NONE,
        dims=(),
        kind=KIND_RUNTIME,
        note="导出任务行数由导出 Worker 写 lh_export_file 时回填，"
        "进 Gold 会让「指标表」混进「链路自检值」。",
    ),
    MetricImpl(
        metric_id="api.freshness_seconds",
        layer=LAYER_API,
        theme=None,
        column=None,
        value_type=VALUE_DOUBLE,
        grain=GRAIN_NONE,
        dims=(),
        kind=KIND_RUNTIME,
        note="asOf 与 now 的秒差，随响应返回（04 §5），不落表。",
    ),
)


# ---------------------------------------------------------------------------
# 加载
# ---------------------------------------------------------------------------

_BOOL_TRUE = {"是", "true", "1", "y", "yes"}


def default_registry_path() -> Path:
    return repo_root() / REGISTRY_RELPATH


def _parse_bool(text: str) -> bool:
    raw = (text or "").strip().lower()
    if not raw:
        return False
    # CSV 里写的是"是（超窗）""是（若用快照）"这类带括号的说明，按前缀判定
    for token in _BOOL_TRUE:
        if raw.startswith(token):
            return True
    return False


def _read_csv(path: Path) -> list[MetricDef]:
    with path.open(encoding="utf-8-sig", newline="") as fh:
        rows = list(csv.DictReader(fh))
    if not rows:
        raise MetricRegistryError(f"指标注册表为空：{path}")
    defs: list[MetricDef] = []
    for raw in rows:
        metric_id = (raw.get("metricId") or "").strip()
        if not metric_id:
            raise MetricRegistryError(f"{path.name} 存在 metricId 为空的行")
        defs.append(
            MetricDef(
                metric_id=metric_id,
                name_cn=(raw.get("中文名") or "").strip(),
                endpoint=(raw.get("端点") or "").strip(),
                legacy_ref=(raw.get("旧实现(文件:行)") or "").strip(),
                legacy_formula=(raw.get("旧公式") or "").strip(),
                unit=(raw.get("单位") or "").strip(),
                numerator=(raw.get("分子") or "").strip(),
                denominator=(raw.get("分母") or "").strip(),
                distinct_key=(raw.get("去重键") or "").strip(),
                timezone=(raw.get("时区") or "").strip(),
                approximate=_parse_bool(raw.get("近似") or ""),
                tolerance_text=(raw.get("阈值") or "").strip(),
                tolerance_rule=(raw.get("阈值规则") or "").strip(),
                owner=(raw.get("Owner") or "").strip(),
                version=(raw.get("version") or "").strip(),
                status=(raw.get("status") or "").strip(),
            )
        )
    return defs


def _validate(defs: list[MetricDef], impls: tuple[MetricImpl, ...]) -> None:
    problems: list[str] = []
    csv_ids = [d.metric_id for d in defs]
    impl_ids = [i.metric_id for i in impls]

    dup_csv = {x for x in csv_ids if csv_ids.count(x) > 1}
    if dup_csv:
        problems.append(f"CSV 里 metricId 重复：{sorted(dup_csv)}")
    dup_impl = {x for x in impl_ids if impl_ids.count(x) > 1}
    if dup_impl:
        problems.append(f"实现里 metricId 重复：{sorted(dup_impl)}")

    missing_impl = sorted(set(csv_ids) - set(impl_ids))
    if missing_impl:
        problems.append(f"CSV 有指标但没有计算实现：{missing_impl}")
    extra_impl = sorted(set(impl_ids) - set(csv_ids))
    if extra_impl:
        problems.append(f"代码里有 CSV 未登记的指标（私造口径）：{extra_impl}")

    by_id = {d.metric_id: d for d in defs}
    for impl in impls:
        d = by_id.get(impl.metric_id)
        if d is None:
            continue
        if impl.kind not in KINDS:
            problems.append(f"{impl.metric_id}: 未知计算种类 {impl.kind!r}")
        if impl.grain not in GRAINS:
            problems.append(f"{impl.metric_id}: 未知粒度 {impl.grain!r}")
        for which, agg in (("分子", impl.numerator_agg), ("分母", impl.denominator_agg)):
            if agg and agg not in AGGS:
                problems.append(f"{impl.metric_id}: {which}聚合方式未知 {agg!r}")
        if impl.value_type not in (VALUE_LONG, VALUE_DOUBLE):
            problems.append(f"{impl.metric_id}: 未知值类型 {impl.value_type!r}")
        if impl.layer not in (LAYER_GOLD, LAYER_API):
            problems.append(f"{impl.metric_id}: 未知层 {impl.layer!r}")
        if impl.layer == LAYER_API and impl.theme is not None:
            problems.append(f"{impl.metric_id}: API 层指标不应绑定 Gold 主题")
        if impl.layer == LAYER_GOLD and impl.theme is None:
            problems.append(f"{impl.metric_id}: Gold 层指标必须绑定主题")
        if impl.theme is not None and impl.theme not in THEMES:
            problems.append(f"{impl.metric_id}: 未知主题 {impl.theme!r}")
        # blocked/deprecated/runtime 不许有产出列：一旦有列，就一定有人往里写数
        if not impl.produces_rows and impl.column is not None:
            problems.append(
                f"{impl.metric_id}: {impl.kind} 指标不得声明产出列（{impl.column}）"
            )
        if impl.produces_rows and not impl.column:
            problems.append(f"{impl.metric_id}: 产出型指标必须声明列名")
        # status 与 kind 必须一致：注册表说 BLOCKED，实现就不能硬算
        if d.blocked and impl.kind != KIND_BLOCKED:
            problems.append(
                f"{impl.metric_id}: CSV status={d.status} 但实现按 {impl.kind} 计算"
            )
        if d.deprecated and impl.kind != KIND_DEPRECATED:
            problems.append(
                f"{impl.metric_id}: CSV status=DEPRECATED 但实现按 {impl.kind} 计算"
            )
        if not d.blocked and impl.kind == KIND_BLOCKED:
            problems.append(f"{impl.metric_id}: 实现标 blocked，但 CSV status={d.status}")
        if not d.tolerance_rule:
            problems.append(f"{impl.metric_id}: CSV 缺少「阈值规则」列")
        if impl.produces_rows and impl.layer == LAYER_GOLD and not impl.source_tables:
            problems.append(f"{impl.metric_id}: 未声明 Silver 输入表")

    problems.extend(_shared_column_problems(impls))
    if problems:
        raise MetricRegistryError("指标注册表与实现不一致：\n  - " + "\n  - ".join(problems))


def _shared_column_problems(impls: tuple[MetricImpl, ...]) -> list[str]:
    """共用列必须是同一个度量。

    ``traffic.flow.series`` 与 ``traffic.rank.gantry`` 共用 ``capture_cnt`` 是合法的
    （同一度量的两种呈现）。但若有人只给排名加了 ``WHERE vehicle_type='TRUCK'``，
    两个指标就会在共享列上互相污染，而表面上"都算出来了"。这里把
    （粒度, 维度, 聚合, 过滤）做全等比对，不等就失败。
    """

    buckets: dict[tuple[str | None, str], list[MetricImpl]] = {}
    for impl in impls:
        if not impl.column:
            continue
        buckets.setdefault((impl.theme, impl.column), []).append(impl)
    problems: list[str] = []
    for (theme, column), group in buckets.items():
        if len(group) < 2:
            continue
        fingerprint = {
            (
                g.grain,
                g.dims,
                g.kind,
                g.numerator_field,
                g.denominator_field,
                g.filter_field,
                g.filter_values,
                g.value_type,
                g.value_scale,
                g.display_divisor,
            )
            for g in group
        }
        if len(fingerprint) > 1:
            ids = ", ".join(sorted(g.metric_id for g in group))
            problems.append(
                f"{theme}.{column} 被 {ids} 共用，但度量定义不一致"
                "（粒度/维度/聚合/过滤必须完全相同）"
            )
    return problems


def load_metric_registry(path: str | Path | None = None) -> MetricRegistry:
    """加载并双向校验注册表。任何不一致都抛错，不做"尽力而为"。

    为什么宁可启动失败：指标缺一个实现时，大屏会静默少一张卡片；私造一个指标时，
    会静默多一个没人认领的数。两种静默都比启动失败贵。
    """

    p = Path(path) if path else default_registry_path()
    if not p.exists():
        raise MetricRegistryError(f"指标注册表不存在：{p}")
    defs = _read_csv(p)
    _validate(defs, _IMPLS)
    impl_by_id = {i.metric_id: i for i in _IMPLS}
    metrics = tuple(Metric(definition=d, impl=impl_by_id[d.metric_id]) for d in defs)
    return MetricRegistry(source_path=p, metrics=metrics)


@lru_cache(maxsize=1)
def _cached_default() -> MetricRegistry:
    return load_metric_registry()


def default_metric_registry() -> MetricRegistry:
    """默认注册表（仓库内 CSV）。测试注入自定义路径时用 ``load_metric_registry``。"""

    return _cached_default()


def metrics_for_theme(theme: str) -> tuple[Metric, ...]:
    return default_metric_registry().metrics_for_theme(theme)


def metric_columns(theme: str) -> dict[str, str]:
    """主题 → {列名: 值类型}。只含真正产出的指标列。"""

    out: dict[str, str] = {}
    for m in metrics_for_theme(theme):
        if m.impl.produces_rows and m.column:
            out[m.column] = m.impl.value_type
    return out


def describe() -> list[dict[str, Any]]:
    reg = default_metric_registry()
    return [
        {
            "metricId": m.metric_id,
            "name": m.definition.name_cn,
            "theme": m.theme,
            "column": m.column,
            "kind": m.kind,
            "grain": m.impl.grain,
            "dims": list(m.impl.dims),
            "unit": m.definition.unit,
            "status": m.definition.status,
            "toleranceRule": m.definition.tolerance_rule,
            "approximate": m.approximate,
            "sources": list(m.impl.source_tables),
        }
        for m in reg
    ]

