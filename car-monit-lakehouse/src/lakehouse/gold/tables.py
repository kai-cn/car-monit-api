"""9 张 Gold 表的物理定义，以及 Silver 输入契约的只读镜像。

为什么 Gold 表长这样
--------------------
03 §4.4 只给了一张 9 行的表清单和一句"统一字段"。落到代码里必须回答三件文档没写、
但一定会被问到的事：

1. **列顺序**：``window_start, window_end, business_date, 维度键, 指标值, computed_at,
   algorithm_version, is_streaming, quality_flag``。指标值列按注册表顺序排列，
   任何人手工加列都会破坏"列名即口径"的可读性。
2. **指标值列可空**：NULL 表示"无法计算"（基线缺失、来源停机），
   **禁止填 0**。09 §9.5 实例 8 明确要求分母为 0 时返回 null 而不是 0%/100%，
   填 0 会把"没数据"变成"业务归零"这种可上报表的假事实。
3. **全省口径行用哨兵维度 ``*``**：``highway.overview.total_flow`` 这类不按门架拆的
   指标，行里所有维度列填 ``*``（``ALL_SCOPE``）。消费者必须 ``WHERE gantry_id <> '*'``
   才能拿到明细行；求全省值请直接取 ``*`` 行，**不要**把明细行加总后再和 ``*`` 行相加。
   之所以不复用明细行、也不用"同一列两种粒度"，是因为 AGGREGATE 模型按 Key 聚合，
   两行同列会被 StarRocks 直接 SUM 成翻倍值——这是静默错误里最难查的一种。

分区键按 03 §4.4 分流：5 分钟/1 小时表按 ``days(window_start)``，
1 日表按 ``days(business_date)``。分区列必须写进 StarRocks 的 Key（§5.1 硬约束），
所以 ``business_date`` 在每张表里都是非空列，永远由 Gold 自己算出来，不依赖下游补。
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any, Iterable, Mapping

import pyarrow as pa
from pyiceberg.catalog import Catalog
from pyiceberg.exceptions import NamespaceAlreadyExistsError, NoSuchTableError
from pyiceberg.io.pyarrow import schema_to_pyarrow
from pyiceberg.partitioning import PartitionField, PartitionSpec
from pyiceberg.schema import Schema
from pyiceberg.table import Table
from pyiceberg.transforms import DayTransform
from pyiceberg.types import (
    BooleanType,
    DateType,
    DoubleType,
    IcebergType,
    LongType,
    NestedField,
    StringType,
    TimestampType,
)

from . import registry as reg

GOLD_NAMESPACE = "lh_gold"

# 全省口径行的维度哨兵值
ALL_SCOPE = "*"

# 未命中维度时的占位值（03 §4.5：维度未命中写 UNKNOWN，不写 NULL）
UNKNOWN_DIM = "UNKNOWN"

ROLE_WINDOW = "window"
ROLE_DIM = "dim"
ROLE_METRIC = "metric"
ROLE_META = "meta"

# 质量标记（写入 quality_flag 列）。取值刻意少而稳定，
# 加值要同时改 09 与监控看板，否则"这个标记到底什么意思"就没人知道了。
QUALITY_OK = "OK"
QUALITY_APPROX = "APPROX"  # 注册表标"近似"的指标
QUALITY_LOW_CONFIDENCE = "LOW_CONFIDENCE"  # 进出配对失败率 >5%（09 M-012）
QUALITY_BASELINE_MISSING = "BASELINE_MISSING"  # 同比/环比基期无数据 → 值为 NULL
QUALITY_INPUT_MISSING = "INPUT_MISSING"  # Silver 缺表或缺字段，不产出该行

_ARROW_SCHEMA_CACHE: dict[str, pa.Schema] = {}


@dataclass(frozen=True)
class GoldColumn:
    name: str
    iceberg_type: IcebergType
    required: bool
    comment: str
    role: str

    @property
    def arrow_type(self) -> pa.DataType:
        return _ARROW_TYPES[type(self.iceberg_type)]


@dataclass(frozen=True)
class GoldTableSpec:
    name: str
    dims: tuple[GoldColumn, ...]
    metrics: tuple[GoldColumn, ...]
    partition_source: str
    sort_order: str
    comment: str
    # Gold 维度列 ← Silver 列名。默认同名；只有语义确实换过列时才写在这里。
    dim_sources: Mapping[str, str] = field(default_factory=dict)

    @property
    def identifier(self) -> str:
        return f"{GOLD_NAMESPACE}.{self.name}"

    @property
    def window_columns(self) -> tuple[GoldColumn, ...]:
        return (
            GoldColumn("window_start", TimestampType(), True, "窗口起点（UTC，含）", ROLE_WINDOW),
            GoldColumn("window_end", TimestampType(), True, "窗口终点（UTC，不含）", ROLE_WINDOW),
            GoldColumn("business_date", DateType(), True, "Asia/Shanghai 业务日", ROLE_WINDOW),
        )

    @property
    def meta_columns(self) -> tuple[GoldColumn, ...]:
        return (
            GoldColumn("computed_at", TimestampType(), True, "本次计算时间（UTC）", ROLE_META),
            GoldColumn(
                "algorithm_version",
                StringType(),
                True,
                "口径算法版本；口径变更必须换版本号（09 §9.2）",
                ROLE_META,
            ),
            GoldColumn(
                "is_streaming",
                BooleanType(),
                True,
                "true=流式结果（未闭合窗口），false=批式重算结果（以此为准）",
                ROLE_META,
            ),
            GoldColumn(
                "quality_flag",
                StringType(),
                True,
                "OK/APPROX/LOW_CONFIDENCE/BASELINE_MISSING",
                ROLE_META,
            ),
        )

    @property
    def columns(self) -> tuple[GoldColumn, ...]:
        return self.window_columns + self.dims + self.metrics + self.meta_columns

    @property
    def column_names(self) -> tuple[str, ...]:
        return tuple(c.name for c in self.columns)

    def dim_source(self, gold_dim: str) -> str:
        return self.dim_sources.get(gold_dim, gold_dim)

    def metric_column(self, name: str) -> GoldColumn:
        for c in self.metrics:
            if c.name == name:
                return c
        raise KeyError(f"{self.name} 无指标列 {name}")

    def iceberg_schema(self) -> Schema:
        return Schema(
            *(
                NestedField(
                    field_id=i,
                    name=c.name,
                    field_type=c.iceberg_type,
                    required=c.required,
                    doc=c.comment,
                )
                for i, c in enumerate(self.columns, start=1)
            )
        )

    def partition_spec(self) -> PartitionSpec:
        ids = {c.name: i for i, c in enumerate(self.columns, start=1)}
        source = self.partition_source
        if source not in ids:
            raise KeyError(f"{self.name} 分区列 {source} 不在表结构里")
        return PartitionSpec(
            PartitionField(
                source_id=ids[source],
                field_id=1000,
                transform=DayTransform(),
                name=f"{source}_day",
            )
        )

    def arrow_schema(self) -> pa.Schema:
        # 不用 lru_cache：GoldTableSpec 带 dict 字段（dim_sources），不可哈希。
        # 用模块级缓存按表名索引，效果一样且不会踩 dataclass 的 __hash__。
        cached = _ARROW_SCHEMA_CACHE.get(self.name)
        if cached is None:
            cached = schema_to_pyarrow(self.iceberg_schema())
            _ARROW_SCHEMA_CACHE[self.name] = cached
        return cached

    def properties(self) -> dict[str, str]:
        return {
            "format-version": "2",
            "write.parquet.compression-codec": "zstd",
            "write.target-file-size-bytes": str(536870912),  # 02 §8.1：512 MB
            "write.distribution-mode": "hash",
            "write.metadata.delete-after-commit.enabled": "true",
            "history.expire.max-snapshot-age-ms": str(7 * 24 * 3600 * 1000),
            "history.expire.min-snapshots-to-keep": "10",
            # Gold 保留 5 年（03 §4.1），快照本身只留 7 天：
            # 快照是重算回滚用的，不是数据保留用的，两者别混。
            "comment": self.comment,
        }

    def metric_names(self) -> tuple[str, ...]:
        return tuple(c.name for c in self.metrics)


def _dim(name: str, comment: str) -> GoldColumn:
    return GoldColumn(name, StringType(), True, comment, ROLE_DIM)


def _long(name: str, comment: str) -> GoldColumn:
    return GoldColumn(name, LongType(), False, comment, ROLE_METRIC)


def _double(name: str, comment: str) -> GoldColumn:
    return GoldColumn(name, DoubleType(), False, comment, ROLE_METRIC)


# ---------------------------------------------------------------------------
# 9 张表（顺序与 03 §4.4 一致）
# ---------------------------------------------------------------------------

GOLD_TABLES: tuple[GoldTableSpec, ...] = (
    GoldTableSpec(
        name=reg.THEME_GANTRY_5M,
        dims=(
            _dim("gantry_id", "门架稳定 ID；全省口径行为 *"),
            _dim("travel_direction", "UP/DOWN/UNKNOWN（09 §1.5）"),
        ),
        metrics=(
            _long("capture_cnt", "traffic.flow.series / traffic.rank.gantry：门架抓拍事件数"),
            _long("total_flow_cnt", "highway.overview.total_flow：全省去重事件数（仅 * 行）"),
            _long("passenger_cnt", "traffic.flow.passenger：客车事件数（辆，展示除 1e4）"),
            _long("truck_cnt", "traffic.flow.truck：货车事件数（只含 TRUCK）"),
            _long("heavy_cnt", "02 §7.3：TRUCK+BUS，与 truck_cnt 不是一回事"),
            _long("valid_cnt", "02 §7.3：quality_flags 为空的事件数（有效样本）"),
        ),
        partition_source="window_start",
        sort_order="gantry_id ASC, travel_direction ASC",
        comment="门架 5 分钟流量；只保留 7 天（03 §5.5），长期趋势读 1h 表",
    ),
    GoldTableSpec(
        name=reg.THEME_STATION_5M,
        dims=(
            _dim("station_id", "收费站稳定 ID"),
            _dim("passage_direction", "ENTRY/EXIT/NONE/UNKNOWN（09 §1.5）"),
        ),
        metrics=(_long("capture_cnt", "traffic.rank.toll：站内抓拍事件数"),),
        partition_source="window_start",
        sort_order="station_id ASC, passage_direction ASC",
        comment="收费站 5 分钟进出；入口/出口流量靠 passage_direction 区分",
    ),
    GoldTableSpec(
        name=reg.THEME_SECTION_1H,
        dims=(
            _dim("section_code", "管理段编码；03 §4.4 写作 section_id，但 Silver 与 09 §7 的列名是 section_code"),
            _dim("travel_direction", "UP/DOWN/UNKNOWN"),
        ),
        metrics=(_long("capture_cnt", "traffic.rank.section：路段断面流量（取路段内门架）"),),
        partition_source="window_start",
        sort_order="section_code ASC, travel_direction ASC",
        comment="路段 1 小时流量；由门架事实聚合，不引入第二个去重键",
    ),
    GoldTableSpec(
        name=reg.THEME_BOUNDARY_1D,
        dims=(_dim("boundary_id", "省界稳定 ID；全省口径行为 *"),),
        metrics=(
            _long("capture_cnt", "traffic.rank.boundary：省界抓拍事件数"),
            _long("distinct_vehicle_cnt", "boundary.cross_province_flow：去重车辆数（近似）"),
            _long("weight_kg_total", "boundary.weight_total：称重合计 kg（仅 * 行）"),
        ),
        partition_source="business_date",
        sort_order="boundary_id ASC",
        comment="省界 1 日过境；跨日去重标 APPROX（09 §1.3）",
    ),
    GoldTableSpec(
        name=reg.THEME_SERVICE_AREA_1H,
        dims=(_dim("service_area_id", "服务区稳定 ID"),),
        metrics=(
            _long("revenue_fen", "service_area.yesterday_revenue：现金营收（分，展示除 1e6 得万元）"),
            _long("on_site_cnt", "service_area.on_site_estimate：4 小时窗口在场估计（近似）"),
            _double("avg_stay_minutes", "service_area.avg_stay_minutes：平均停留分钟"),
        ),
        partition_source="window_start",
        sort_order="service_area_id ASC",
        comment="服务区 1 小时进出与在场；在场数是估计值，必须带 approximate 标记",
    ),
    GoldTableSpec(
        name=reg.THEME_TOLL_FEE_1D,
        dims=(
            _dim("station_id", "收费站稳定 ID；来源列是 exit_station_id（跨省交易按出口站归属，09 §3）"),
            _dim("org_code", "管理机构编码"),
        ),
        metrics=(
            _long("fee_fen", "toll.summary.received_fee：实收（分，不含冲正）"),
            _long("transaction_cnt", "toll.summary.transaction_count：NORMAL 交易笔数"),
            _double("yoy_pct", "toll.summary.yoy：同比（%），基期无数据为 NULL"),
            _double("mom_pct", "toll.summary.mom：环比（%），基期无数据为 NULL"),
            _long("province_fee_fen", "highway.overview.received_fee：全省实收（分，仅 * 行）"),
            _long("month_income_fen", "toll.fee_profile.cur_month_income：本月累计（分，仅 * 行）"),
            _double("month_ratio_pct", "toll.fee_profile.cur_month_ratio：本月占年比（%，仅 * 行）"),
            _double("car_truck_ratio", "toll.car_truck_flow：客车流量/货车流量（仅 * 行）"),
        ),
        partition_source="business_date",
        sort_order="station_id ASC, org_code ASC",
        comment="收费 1 日；金额一律整数分入库，展示层才换算元/万元/亿元",
        dim_sources={"station_id": "exit_station_id"},
    ),
    GoldTableSpec(
        name=reg.THEME_EQUIPMENT_1D,
        dims=(
            _dim("device_type", "设备类型"),
            _dim("org_code", "管理机构编码；全省口径行为 *"),
        ),
        metrics=(
            _double("online_rate", "equipment.online_rate：在线分钟/应在线分钟"),
            _double("completeness_rate", "equipment.collection_completeness：实际采样/应采样"),
            _double("province_online_rate", "highway.overview.equipment_online_rate：全省在线率（仅 * 行）"),
        ),
        partition_source="business_date",
        sort_order="device_type ASC, org_code ASC",
        comment="设备 1 日可用性；比率列不可 SUM，混列会被下游加成 >1",
    ),
    GoldTableSpec(
        name=reg.THEME_INCIDENT_1D,
        dims=(
            _dim("section_code", "管理段编码"),
            _dim("incident_type", "事件类型"),
        ),
        metrics=(
            _long("incident_cnt", "incident.count：事件数（按 incident_id 去重）"),
            _double("avg_handle_minutes", "incident.avg_handle_minutes：平均处置分钟"),
            _long("province_incident_cnt", "highway.overview.incident_count：全省事件数（仅 * 行）"),
        ),
        partition_source="business_date",
        sort_order="section_code ASC, incident_type ASC",
        comment="事件 1 日；同一事件多次状态变更只计 1 次",
    ),
    GoldTableSpec(
        name=reg.THEME_TRAJECTORY_1D,
        dims=(
            _dim("org_code", "管理机构编码"),
            _dim("vehicle_type_code", "CAR/BUS/TRUCK/OTHER（09 §1.6）"),
        ),
        metrics=(
            _double("complete_rate", "trajectory.complete_rate：闭环轨迹占比"),
            _long("distinct_vehicle_cnt", "vehicle.distinct_daily：日 distinct 车辆（90 天内精确）"),
        ),
        partition_source="business_date",
        sort_order="org_code ASC, vehicle_type_code ASC",
        comment="轨迹 1 日完整性；跨日轨迹归入口日（09 §9.5 实例 5）",
    ),
)

GOLD_TABLE_BY_NAME: Mapping[str, GoldTableSpec] = {t.name: t for t in GOLD_TABLES}
GOLD_TABLE_BY_IDENTIFIER: Mapping[str, GoldTableSpec] = {t.identifier: t for t in GOLD_TABLES}


def table_spec(name: str) -> GoldTableSpec:
    key = reg.normalise_theme(name)
    try:
        return GOLD_TABLE_BY_NAME[key]
    except KeyError as exc:  # pragma: no cover - normalise_theme 已挡住
        raise KeyError(f"未知 Gold 表 {name}") from exc


# ---------------------------------------------------------------------------
# 注册表 ↔ 表结构绑定校验
# ---------------------------------------------------------------------------
# 03 §4.4 的表结构和 09/C-指标注册表的指标是两份文档，漂移是必然的：
# 有人给指标改了列名（`fee_fen` → `fee_amount_fen`），表里没有这一列，
# 代码要到"写 Iceberg 时抛 KeyError"才发现——那时已经跑完半天。
# 所以把两者的绑定关系在**建表时**校验一次。
#
# 例外列只能显式登记：`heavy_cnt` / `valid_cnt` 来自 02 §7.3 的大屏旧字段，
# 注册表 35 个 metricId 里没有它们。允许它们存在，但必须在这里写清原因，
# 否则下一个人会以为"有列就该有指标"，然后自己补一个没人认领的指标。

_EXTRA_METRIC_COLUMNS: Mapping[str, Mapping[str, str]] = {
    reg.THEME_GANTRY_5M: {
        "heavy_cnt": "02 §7.3：TRUCK+BUS 合计，与 traffic.flow.truck 不是一回事",
        "valid_cnt": "02 §7.3：quality_flags 为空的有效样本数",
    },
}


def binding_problems(registry: reg.MetricRegistry | None = None) -> list[str]:
    """指标实现与表结构的一致性检查（列名、值类型、维度、未登记列）。"""

    reg_ = registry or reg.default_metric_registry()
    problems: list[str] = []
    for spec in GOLD_TABLES:
        metrics = reg_.metrics_for_theme(spec.name)
        if not metrics:
            problems.append(f"{spec.name}: 没有任何登记指标（9 张表都应有指标）")
        dim_names = {d.name for d in spec.dims}
        extra = _EXTRA_METRIC_COLUMNS.get(spec.name, {})
        registered: set[str] = set()
        for metric in metrics:
            impl = metric.impl
            if not impl.produces_rows:
                continue
            if impl.column is None:  # pragma: no cover - registry._validate 已挡住
                problems.append(f"{metric.metric_id}: 产出型指标缺列名")
                continue
            registered.add(impl.column)
            if impl.column not in spec.metric_names():
                problems.append(
                    f"{metric.metric_id}: 列 {impl.column} 不在 {spec.name} 的指标列里"
                )
                continue
            column = spec.metric_column(impl.column)
            want = LongType if impl.value_type == reg.VALUE_LONG else DoubleType
            if type(column.iceberg_type) is not want:
                problems.append(
                    f"{metric.metric_id}: 值类型 {impl.value_type} 与列 "
                    f"{spec.name}.{impl.column} 的 {column.iceberg_type} 不一致"
                )
            unknown_dims = sorted(set(impl.dims) - dim_names)
            if unknown_dims:
                problems.append(
                    f"{metric.metric_id}: 维度 {unknown_dims} 不在 {spec.name} 的维度列里"
                )
        for name in spec.metric_names():
            if name not in registered and name not in extra:
                problems.append(
                    f"{spec.name}.{name}: 有列但没有登记指标，也未在 "
                    "_EXTRA_METRIC_COLUMNS 说明原因"
                )
    return problems


# ---------------------------------------------------------------------------
# Silver 输入契约（只读镜像）
# ---------------------------------------------------------------------------
# 00 §3.1 的"公共列"逐字抄录。C 线不 import B 线的 Python 模块，只读它写出的表，
# 所以这份列清单是层间契约的镜像；tests/test_gold_tables.py 会拿它与
# docs/unified-platform/parallel-dev/00-本轮分工.md §3.1 逐字比对，防止镜像漂移。

SILVER_COMMON_COLUMNS: tuple[str, ...] = (
    "event_id",
    "event_type",
    "source_system",
    "source_event_type",
    "source_key",
    "source_version",
    "operation",
    "event_time",
    "business_date",
    "ingest_time",
    "plate_key",
    "plate_masked",
    "plate_color_code",
    "facility_id",
    "facility_code",
    "org_code",
    "longitude",
    "latitude",
    "quality_flags",
    "dimension_version",
    "schema_version",
    "raw_ref",
    "is_current",
    "is_deleted",
    "algorithm_version",
    "load_date",
)

# 00 §3.1 冻结的 Silver 事实表及其专属列（03 §4.3）。
# 第三轮：`dwd_incident` / `dwd_device_status` / `dwd_toll_settlement` 已由 Silver
# 升为冻结表，`dwd_device_availability` / `dwd_service_area_revenue` 为新增表，
# 全部并入本清单——Gold 声明要读的表必须在这里有完整列清单，否则就是契约缺口。
SILVER_TABLES: Mapping[str, tuple[str, ...]] = {
    "dwd_gantry_capture": (
        "gantry_id",
        "road_code",
        "section_code",
        "lane_code",
        "travel_direction",
        "passage_direction",
        "vehicle_type_code",
        "speed_kph",
        "confidence",
    ),
    "dwd_station_capture": ("station_id", "lane_id", "passage_direction", "vehicle_type_code"),
    "dwd_boundary_capture": ("boundary_id", "adjacent_province", "gantry_id", "passage_direction"),
    "dwd_service_area_capture": ("service_area_id", "entrance_type", "stay_seconds", "passage_direction"),
    "dwd_weigh_event": ("weigh_point_id", "axle_count", "weight_kg", "overload_kg"),
    "dwd_toll_transaction": (
        "entry_station_id",
        "exit_station_id",
        "station_id",
        "fee_amount_fen",
        "transaction_type",
        "vehicle_class",
        "vehicle_type_code",
    ),
    "dwd_toll_entry": ("station_id", "lane_id", "entry_time", "vehicle_class"),
    "dwd_toll_exit": ("station_id", "lane_id", "exit_time", "fee_amount_fen"),
    "dwd_vehicle_location": ("device_id", "lon", "lat", "speed_kph", "accuracy_m"),
    "dwd_trajectory_point": ("cid", "point_uuid", "point_time", "lon", "lat", "point_type"),
    "dwd_vehicle_trajectory": (
        "cid",
        "trajectory_id",
        "trajectory_version",
        "completion_status",
        "route_scope",
        "point_count",
        "enter_time",
        "exit_time",
        "vehicle_type_code",
    ),
    "dwd_incident": (
        "incident_id",
        "section_code",
        "incident_type",
        "handle_seconds",
        "status",
        "resolved_time",
    ),
    "dwd_device_status": ("device_id", "device_type", "online_status", "status_code"),
    "dwd_toll_settlement": ("settlement_id", "station_id", "fee_amount_fen", "transaction_count"),
    "dwd_device_availability": (
        "device_id",
        "device_type",
        "online_minutes",
        "expected_minutes",
        "actual_samples",
        "expected_samples",
    ),
    "dwd_service_area_revenue": ("service_area_id", "revenue_fen", "revenue_type"),
}

# 03 §4.3 有、但 Silver 尚无生产者的表。**空**表示没有"表都没建"的缺口了；
# 保留常量是因为 `check_layer_contract.py` 与测试都按它区分"缺表"与"缺列"。
SILVER_PENDING_TABLES: Mapping[str, tuple[str, ...]] = {}

# 任何一张 Silver 表都必须有这几列，缺了就是契约违约（不是"缺数据"）
SILVER_REQUIRED_ALWAYS: tuple[str, ...] = (
    "event_id",
    "event_time",
    "business_date",
    "plate_key",
    "org_code",
)


def silver_columns(table: str) -> tuple[str, ...] | None:
    """Silver 表应有的列；未登记的表返回 ``None``（调用方按 INPUT_MISSING 处理）。"""

    if table in SILVER_TABLES:
        return SILVER_COMMON_COLUMNS + SILVER_TABLES[table]
    if table in SILVER_PENDING_TABLES:
        return SILVER_COMMON_COLUMNS + SILVER_PENDING_TABLES[table]
    return None


def silver_identifier(table: str) -> str:
    return f"lh_silver.{table}"


# ---------------------------------------------------------------------------
# 建表与写入
# ---------------------------------------------------------------------------

_ARROW_TYPES: Mapping[type, pa.DataType] = {
    TimestampType: pa.timestamp("us"),
    DateType: pa.date32(),
    StringType: pa.string(),
    LongType: pa.int64(),
    DoubleType: pa.float64(),
    BooleanType: pa.bool_(),
}


class GoldTableError(RuntimeError):
    """Gold 表结构与代码不一致。"""


def ensure_gold_tables(catalog: Catalog, *, tables: Iterable[str] | None = None) -> dict[str, Table]:
    """建命名空间与 9 张表；已存在的表逐列校验，不一致就拒绝运行。

    为什么不"自动演进"：Gold 是派生数据，改结构必须连带重算；悄悄加一列 nullable
    会让新列全是 NULL，而查询侧分不清"没算"和"算出来是空"。

    建表前先做一次"注册表 ↔ 表结构"绑定校验：列名/值类型/维度对不上时，
    这里失败比在 ``Table.overwrite`` 里失败便宜得多。
    """

    problems = binding_problems()
    if problems:
        raise GoldTableError(
            "指标注册表与 Gold 表结构不一致：\n  - " + "\n  - ".join(problems)
        )

    try:
        catalog.create_namespace_if_not_exists(GOLD_NAMESPACE)
    except NamespaceAlreadyExistsError:  # 并发建表竞态
        pass

    wanted = [table_spec(t) for t in tables] if tables else list(GOLD_TABLES)
    out: dict[str, Table] = {}
    for spec in wanted:
        try:
            table = catalog.load_table(spec.identifier)
        except NoSuchTableError:
            out[spec.name] = catalog.create_table(
                identifier=spec.identifier,
                schema=spec.iceberg_schema(),
                partition_spec=spec.partition_spec(),
                properties=spec.properties(),
            )
            continue
        problems = diff_schema(spec, table)
        if problems:
            raise GoldTableError(
                f"{spec.identifier} 与代码定义不一致，拒绝写入：\n  - " + "\n  - ".join(problems)
            )
        out[spec.name] = table
    return out


def diff_schema(spec: GoldTableSpec, table: Table) -> list[str]:
    problems: list[str] = []
    actual = {f.name: f for f in table.schema().fields}
    expected = {c.name: c for c in spec.columns}
    for name, want in expected.items():
        got = actual.get(name)
        if got is None:
            problems.append(f"缺列 {name}")
            continue
        if got.field_type != want.iceberg_type:
            problems.append(f"{name} 类型不一致：表={got.field_type} 代码={want.iceberg_type}")
        if bool(got.required) != bool(want.required):
            problems.append(f"{name} 可空性不一致：表={got.required} 代码={want.required}")
    for name in actual:
        if name not in expected:
            problems.append(f"表里存在代码未定义的列 {name}（需人工确认，不自动删列）")
    return problems


def rows_to_arrow(spec: GoldTableSpec, rows: Iterable[dict[str, Any]]) -> pa.Table:
    """按表结构构造 Arrow 并 cast 到精确类型。

    PyIceberg 要求 required 字段在 Arrow 侧也 non-nullable，直接 ``pa.table`` 会得到
    nullable schema，append 时报 schema mismatch，所以必须 cast 一次。
    """

    materialised = list(rows)
    schema = spec.arrow_schema()
    if not materialised:
        return schema.empty_table()
    data: dict[str, list[Any]] = {name: [] for name in spec.column_names}
    for row in materialised:
        for name in spec.column_names:
            data[name].append(row.get(name))
    table = pa.table({name: pa.array(values, type=schema.field(name).type) for name, values in data.items()})
    return table.select(list(spec.column_names)).cast(schema)


def empty_row(spec: GoldTableSpec) -> dict[str, Any]:
    return {name: None for name in spec.column_names}


def describe() -> list[dict[str, Any]]:
    return [
        {
            "identifier": spec.identifier,
            "partition": spec.partition_source,
            "sortOrder": spec.sort_order,
            "columns": [
                {
                    "name": c.name,
                    "type": str(c.iceberg_type),
                    "required": c.required,
                    "role": c.role,
                    "comment": c.comment,
                }
                for c in spec.columns
            ],
        }
        for spec in GOLD_TABLES
    ]
