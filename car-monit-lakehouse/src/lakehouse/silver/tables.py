"""Silver 事实表与维度表的**表结构定义**（唯一一份）。

列名、列序、类型以 `docs/unified-platform/v1.0/03-数据库设计.md` §4.3（事实表）与
§4.5（维度 SCD2）为准。这里不写"大概齐"的字段：C 线（Gold）只按表名+列名消费，
少一列或改一个名字，Gold 的 SQL 就会在运行期报"列不存在"，而不是在 CI 里报错。

三条硬约束，改这里之前先读：

1. **公共列一个都不能少、不能改名**（`parallel-dev/00-本轮分工.md` §3.1 已冻结）。
   公共列就是"Silver 与 Gold 的接口"，`dwd_*` 之间同构，Gold 才能用一套 SQL 扫多表。
   `facility_id / facility_code / org_code / longitude / latitude` 五列是 03 §4.3 DDL
   里逐行出现的列，Gold 按这五列做设施归属与地图下钻，缺一列 Gold 就在运行期
   报"列不存在"（而不是在 CI 里报错）。
2. **不得出现明文车牌列**。只有 `plate_key`（HMAC 令牌，带 keyVersion）与
   `plate_masked`（脱敏展示值）。明文进湖仓一次就再也删不干净（Iceberg 快照、
   备份、下游同步都会留副本），所以门禁放在建表处，`test_silver_pii.py` 逐表断言。
3. **主键用 `event_id`**，轨迹点用 `point_uuid`；`cid` 只作为兼容列存在，
   因为它依赖首点到达顺序，不可作为可重建主键（`silver/__init__.py` 第 5 条）。

关于"12 个来源 → 表"的映射
---------------------------
注册表有 12 个来源，§4.3 只给了 10 类抓拍/收费/轨迹表。`TrafficIncident`、
`DeviceStatus`、`TollSettlement` 三个来源在 §4.3 没有落表，但它们是 Gold
`dws_incident_1d`、`dws_equipment_availability_1d`、`dws_toll_fee_1d` 的唯一输入。
第二轮补了三张**扩展表**（`dwd_incident`、`dwd_device_status`、`dwd_toll_settlement`），
结构与公共列完全一致，只多几个专属列。

第三轮把这三张表**升级为冻结表**：它们已经有下游消费者（Gold 三个主题），
继续挂 `frozen=False` 会让"下一轮改 Silver 时没人知道这张表不能随便动"。

第三轮新增的两张表（都不来自 Bronze 事件）
------------------------------------------
- `dwd_device_availability`：**派生表**，由 `dwd_device_status` 的日状态流水算出
  每设备每日在线分钟（`availability.py`）。Gold 的在线率/完整率直接读它，
  因为"应在线分钟"无法从抓拍行推导。
- `dwd_service_area_revenue`：**营收事实表**，粒度 `(service_area_id, business_date)`。
  服务区营收来自收银/结算，不是过车事件；把它塞进 `dwd_service_area_capture`
  会让同一天的营收被过车次数重复计入（`SUM` 放大 N 倍）。该表当前**无生产者**
  （12 个来源里没有营收源），登记在 `PRODUCERS` 里等第 13 个来源接入，
  Gold 侧保持 `INPUT_MISSING`，绝不填 0（ADR-068）。

生产者登记（`PRODUCERS`）
------------------------
"表存在"不等于"表有数据"。`dwd_vehicle_trajectory` / `dwd_trajectory_point`
由 Flink 轨迹作业写入，不来自 Bronze 事件；没有这份登记，层间契约检查只能
看到"列都在"，看不到"这张表根本没人写"。
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import date, datetime
from decimal import Decimal
from typing import Any, Iterable, Mapping, Sequence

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
    DecimalType,
    IcebergType,
    IntegerType,
    ListType,
    LongType,
    NestedField,
    StringType,
    TimestampType,
)

from .common import (
    DIM_NAMESPACE,
    SILVER_NAMESPACE,
    SilverError,
    to_decimal,
    to_int,
)

# ---------------------------------------------------------------------------
# 字段与表结构
# ---------------------------------------------------------------------------

_KIND_TYPES = {
    "string": StringType,
    "int": IntegerType,
    "long": LongType,
    "bool": BooleanType,
    "date": DateType,
    "timestamp": TimestampType,
    "decimal10_6": lambda: DecimalType(10, 6),
    "decimal6_2": lambda: DecimalType(6, 2),
}


@dataclass(frozen=True)
class FieldSpec:
    name: str
    kind: str
    required: bool
    comment: str
    #: `flags` 这类嵌套类型需要一个独立的 element id
    element_kind: str | None = None


def _f(name: str, kind: str, required: bool, comment: str) -> FieldSpec:
    return FieldSpec(name, kind, required, comment)


def _flags(comment: str) -> FieldSpec:
    return FieldSpec("quality_flags", "flags", False, comment, element_kind="string")


# --- 公共列：前段（到 plate_color_code）与后段（quality_flags 之后） -------------
# 分两段是为了让专属列插在中间，与 §4.3 的 DDL 列序逐行一致。

COMMON_HEAD: tuple[FieldSpec, ...] = (
    _f("event_id", "string", True, "事件唯一 ID：{sourceSystem}:{sourceEventType}:{sourceKey}"),
    _f("event_type", "string", True, "标准事件类型，取自来源注册表 eventType"),
    _f("source_system", "string", True, "来源系统（注册表值）"),
    _f("source_event_type", "string", True, "来源事件类型（注册表值）"),
    _f("source_key", "string", True, "来源业务主键"),
    _f("source_version", "string", False, "来源版本号；为空表示来源不提供版本"),
    _f("operation", "string", False, "INSERT/UPDATE/DELETE/SNAPSHOT/REPAIR"),
    _f("event_time", "timestamp", True, "业务时间（naive UTC）"),
    _f("business_date", "date", True, "业务日期，按来源时区切分"),
    _f("ingest_time", "timestamp", True, "平台接收时间（naive UTC）"),
    _f("plate_key", "string", False, "车牌 HMAC 令牌（含 keyVersion），湖仓唯一车牌标识"),
    _f("plate_masked", "string", False, "脱敏展示车牌，如 赣A***45"),
    _f("plate_color_code", "int", False, "车牌颜色：0 未知/1 蓝/2 黄/3 黑/4 白/5 绿"),
    # --- 五个"设施/归属"公共列：03 §4.3 的 DDL 逐行有，00 §3 又把它列为公共列 ---
    # 位置必须紧跟 plate_color_code：C 线（Gold）的 `SILVER_COMMON_COLUMNS` 镜像
    # 就是这个顺序，`test_gold_tables.py` 逐字比对；插到别处会让镜像漂移。
    _f("facility_id", "string", False, "设施 ID（维度外键）；抓拍类取门架/站/省界/服务区/称重点键"),
    _f("facility_code", "string", False, "设施编码（源值，未命中维度时仍保留）"),
    _f("org_code", "string", False, "管理机构编码；payload 与维度都取不到时为空"),
    _f("longitude", "decimal10_6", False, "经度（WGS84）；取不到或越界为空"),
    _f("latitude", "decimal10_6", False, "纬度（WGS84）；取不到或越界为空"),
)

COMMON_TAIL: tuple[FieldSpec, ...] = (
    _flags("质量标记，取值见 03 §8.1 与本模块 common.KNOWN_FLAGS"),
    _f("dimension_version", "timestamp", False, "命中的维度版本（SCD2 valid_from）"),
    _f("schema_version", "int", False, "信封主版本"),
    _f("raw_ref", "string", False, "bronze://topic/partition/offset，血缘回指"),
    _f("is_current", "bool", False, "同一 event_id 的版本序最高者为 true"),
    _f("is_deleted", "bool", False, "DELETE 墓碑；不物理删行"),
    _f("algorithm_version", "string", False, "产出该行的标准化逻辑版本"),
    _f("load_date", "date", True, "装载日期（与 business_date 对齐，保证重跑可复现）"),
)

COMMON_COLUMNS: tuple[str, ...] = tuple(f.name for f in COMMON_HEAD + COMMON_TAIL)


def _capture_fields() -> tuple[FieldSpec, ...]:
    """8 类抓拍/称重/收费表共有的形状（§4.3 "其余 7 类同构"）。

    差异只在"设施标识列"上，所以把共有部分抽出来，各表只追加自己的键。
    这样 Gold 写一套 `SELECT ... FROM dwd_*` 就能跨表统计。
    """

    return (
        _f("vehicle_type_code", "string", False, "车型：CAR/TRUCK/BUS/OTHER"),
        _f("road_code", "string", False, "路段编码"),
        _f("section_code", "string", False, "区间编码"),
        _f("travel_direction", "string", False, "行驶方向：UP/DOWN/UNKNOWN"),
        _f("passage_direction", "string", False, "进出方向：ENTRY/EXIT/NONE/UNKNOWN"),
        _f("coordinate_system", "string", False, "坐标系：WGS84/GCJ02/BD09"),
        _f("pile_no", "string", False, "桩号"),
        _f("speed_kph", "decimal6_2", False, "速度 km/h"),
        _f("media_id", "string", False, "媒体对象 ID（不存 URL）"),
        _f("confidence", "int", False, "车牌识别置信度 0~100"),
    )


@dataclass(frozen=True)
class TableSpec:
    name: str
    fields: tuple[FieldSpec, ...]
    comment: str
    #: 03 §4.3 是否已冻结；False 表示本轮为"12 来源全覆盖"补的扩展表
    frozen: bool = True

    @property
    def identifier(self) -> str:
        return f"{SILVER_NAMESPACE}.{self.name}"

    @property
    def column_names(self) -> tuple[str, ...]:
        return tuple(f.name for f in self.fields)


def _spec(
    name: str,
    specific: Sequence[FieldSpec],
    comment: str,
    *,
    frozen: bool = True,
) -> TableSpec:
    fields = COMMON_HEAD + tuple(specific) + COMMON_TAIL
    seen = set()
    for field in fields:
        if field.name in seen:
            raise SilverError("SCHEMA", f"{name} 存在重复列 {field.name}")
        seen.add(field.name)
    return TableSpec(name=name, fields=fields, comment=comment, frozen=frozen)


# --- 10 张冻结表 + 轨迹表 ----------------------------------------------------

_GANTRY_FIELDS = (
    _f("gantry_id", "string", False, "门架 ID（维度外键）"),
    _f("lane_code", "string", False, "车道编码"),
    *_capture_fields(),
)

_STATION_FIELDS = (
    _f("station_id", "string", False, "收费站 ID（维度外键）"),
    _f("lane_id", "string", False, "车道 ID"),
    *_capture_fields(),
)

_BOUNDARY_FIELDS = (
    _f("boundary_id", "string", False, "省界 ID（维度外键）"),
    _f("adjacent_province", "string", False, "相邻省份"),
    _f("gantry_id", "string", False, "省界门架 ID"),
    *_capture_fields(),
)

_SERVICE_AREA_FIELDS = (
    _f("service_area_id", "string", False, "服务区 ID（维度外键）"),
    _f("entrance_type", "string", False, "出入口类型（源 laneType）"),
    _f("stay_seconds", "long", False, "停留秒数"),
    *_capture_fields(),
)

_WEIGH_FIELDS = (
    _f("weigh_point_id", "string", False, "称重点 ID（维度外键）"),
    _f("axle_count", "int", False, "轴数"),
    _f("weight_kg", "long", False, "总重 kg"),
    _f("overload_kg", "long", False, "超限重 kg"),
    *_capture_fields(),
)

_TOLL_TXN_FIELDS = (
    _f("entry_station_id", "string", False, "入口站 ID"),
    _f("exit_station_id", "string", False, "出口站 ID（源无此列时为空，不臆造）"),
    _f(
        "station_id",
        "string",
        False,
        "归属收费站：出口站优先，缺则入口站（09 §3 跨省交易按出口站归属）",
    ),
    _f("last_gantry_id", "string", False, "最近门架 ID（03 附录 A.2 的 gantryid）"),
    _f("fee_amount_fen", "long", False, "通行费（分）"),
    _f("transaction_type", "string", False, "交易类型（源 transtype 字典）"),
    _f("vehicle_class", "string", False, "收费车型"),
    _f("axle_count", "int", False, "轴数"),
    _f("weight_kg", "long", False, "总重 kg"),
    *_capture_fields(),
)

_TOLL_ENTRY_FIELDS = (
    _f("station_id", "string", False, "入口收费站 ID"),
    _f("lane_id", "string", False, "入口车道 ID"),
    _f("entry_time", "timestamp", False, "入口时间（UTC）"),
    _f("vehicle_class", "string", False, "收费车型"),
    *_capture_fields(),
)

_TOLL_EXIT_FIELDS = (
    _f("station_id", "string", False, "出口收费站 ID"),
    _f("lane_id", "string", False, "出口车道 ID"),
    _f("exit_time", "timestamp", False, "出口时间（UTC）"),
    _f("fee_amount_fen", "long", False, "通行费（分）"),
    *_capture_fields(),
)

_TRAJECTORY_FIELDS = (
    _f("cid", "string", False, "在线兼容键，仅展示；不可作可重建主键（ADR-017）"),
    _f(
        "trajectory_id",
        "string",
        False,
        "湖仓轨迹主键 = 来源 trajectoryId（= source_key）；与 cid 并存，ADR-017 要求",
    ),
    _f("trajectory_version", "string", False, "轨迹版本"),
    _f("completion_status", "string", False, "完整度状态"),
    _f("route_scope", "string", False, "行程范围"),
    _f("point_count", "int", False, "轨迹点数"),
    _f("enter_time", "timestamp", False, "驶入时间（UTC）"),
    _f("exit_time", "timestamp", False, "驶出时间（UTC）"),
    _f("vehicle_type_code", "string", False, "车型"),
)

_TRAJECTORY_POINT_FIELDS = (
    _f("cid", "string", False, "在线兼容键，仅展示"),
    _f("point_uuid", "string", True, "轨迹点稳定 ID（湖仓主键，不依赖到达顺序）"),
    _f("point_time", "timestamp", False, "点位时间（UTC）"),
    _f("lon", "decimal10_6", False, "经度（与公共列 longitude 同值，按 §4.3 列名保留）"),
    _f("lat", "decimal10_6", False, "纬度（与公共列 latitude 同值）"),
    _f("point_type", "string", False, "点位类型"),
)

_LOCATION_FIELDS = (
    _f("device_id", "string", False, "定位设备 ID"),
    _f("lon", "decimal10_6", False, "经度（与公共列 longitude 同值）"),
    _f("lat", "decimal10_6", False, "纬度（与公共列 latitude 同值）"),
    _f("speed_kph", "decimal6_2", False, "速度 km/h"),
    _f("accuracy_m", "decimal6_2", False, "定位精度 m"),
)

_INCIDENT_FIELDS = (
    _f("incident_id", "string", False, "事件 ID"),
    _f("incident_type", "string", False, "事件类型"),
    _f("severity", "string", False, "严重程度"),
    _f("status", "string", False, "状态机当前状态"),
    _f("road_code", "string", False, "路段编码"),
    _f("section_code", "string", False, "区间编码"),
    _f("description", "string", False, "事件描述"),
    _f("resolved_time", "timestamp", False, "解除时间（UTC）"),
    _f(
        "handle_seconds",
        "long",
        False,
        "处置秒数 = resolved_time - event_time（发现时间口径，09 §10 默认值）；未解除为空",
    ),
)

_DEVICE_STATUS_FIELDS = (
    _f("device_id", "string", False, "设备 ID"),
    _f("device_type", "string", False, "设备类型"),
    _f("online_status", "string", False, "ONLINE/OFFLINE/UNKNOWN"),
    _f("status_code", "string", False, "源状态码"),
    _f("road_code", "string", False, "路段编码"),
    _f("section_code", "string", False, "区间编码"),
)

_SETTLEMENT_FIELDS = (
    _f("settlement_id", "string", False, "结算 ID"),
    _f("station_id", "string", False, "收费站 ID"),
    _f("fee_amount_fen", "long", False, "结算金额（分）"),
    _f("transaction_count", "long", False, "交易笔数"),
    _f("settlement_type", "string", False, "结算类型"),
)

#: 设备日可用性：**派生表**，由 `dwd_device_status` 算出（`availability.py`）。
#: 列名与 Gold `equipment.*` 指标的分子/分母逐字对应，改一个名字就是断契约。
_DEVICE_AVAILABILITY_FIELDS = (
    _f("device_id", "string", True, "设备 ID"),
    _f("device_type", "string", False, "设备类型（取当日最后一次上报值）"),
    _f("online_minutes", "long", False, "在线分钟（缺报 >10min 计离线）"),
    _f("expected_minutes", "long", False, "应在线分钟（当前无排班源，默认整日 1440）"),
    _f("actual_samples", "long", False, "当日状态上报次数"),
    _f("expected_samples", "long", False, "应上报次数 = expected_minutes / 采样间隔"),
    _f("first_seen_time", "timestamp", False, "当日首次上报时间（UTC）"),
    _f("last_seen_time", "timestamp", False, "当日末次上报时间（UTC）"),
    _f("schedule_source", "string", False, "应在线分钟的来源：DEFAULT_1440 / 排班源名"),
    _f("status_source", "string", False, "状态流来源，如 DEVICE_PLATFORM.DeviceStatus"),
)

#: 服务区营收：日粒度事实表。**不是**抓拍属性——同一天多条抓拍会把营收重复计入。
_SERVICE_AREA_REVENUE_FIELDS = (
    _f("service_area_id", "string", False, "服务区 ID（维度外键）"),
    _f("revenue_fen", "long", False, "营收金额（分）"),
    _f("revenue_type", "string", False, "营收类型：CASH/ETC/OTHER"),
    _f("transaction_count", "long", False, "消费笔数"),
)


TABLE_SPECS: tuple[TableSpec, ...] = (
    _spec("dwd_gantry_capture", _GANTRY_FIELDS, "门架抓拍（03 §4.3 冻结）"),
    _spec("dwd_station_capture", _STATION_FIELDS, "收费站抓拍（03 §4.3 冻结）"),
    _spec("dwd_boundary_capture", _BOUNDARY_FIELDS, "省界抓拍（03 §4.3 冻结）"),
    _spec("dwd_service_area_capture", _SERVICE_AREA_FIELDS, "服务区抓拍（03 §4.3 冻结）"),
    _spec("dwd_weigh_event", _WEIGH_FIELDS, "省界称重（03 §4.3 冻结）"),
    _spec("dwd_toll_transaction", _TOLL_TXN_FIELDS, "收费交易（03 §4.3 冻结）"),
    _spec("dwd_toll_entry", _TOLL_ENTRY_FIELDS, "入口交易（03 §4.3 冻结）"),
    _spec("dwd_toll_exit", _TOLL_EXIT_FIELDS, "出口交易（03 §4.3 冻结）"),
    _spec("dwd_vehicle_trajectory", _TRAJECTORY_FIELDS, "车辆轨迹（03 §4.3）"),
    _spec("dwd_trajectory_point", _TRAJECTORY_POINT_FIELDS, "轨迹点（03 §4.3，append-only）"),
    _spec("dwd_vehicle_location", _LOCATION_FIELDS, "车辆定位（03 §4.3）"),
    _spec(
        "dwd_incident",
        _INCIDENT_FIELDS,
        "交通事件（03 §4.3 未列，补 TrafficIncident 来源；第三轮升为冻结表）",
    ),
    _spec(
        "dwd_device_status",
        _DEVICE_STATUS_FIELDS,
        "设备状态流水（补 DeviceStatus 来源；第三轮升为冻结表，派生日可用性）",
    ),
    _spec(
        "dwd_toll_settlement",
        _SETTLEMENT_FIELDS,
        "清分结算（补 TollSettlement 来源；第三轮升为冻结表）",
    ),
    _spec(
        "dwd_device_availability",
        _DEVICE_AVAILABILITY_FIELDS,
        "设备日可用性（派生表：dwd_device_status → 每日在线分钟；无 Bronze 来源）",
    ),
    _spec(
        "dwd_service_area_revenue",
        _SERVICE_AREA_REVENUE_FIELDS,
        "服务区日营收（营收事实表；当前无生产者，等第 13 个来源，见 PRODUCERS）",
    ),
)

TABLES: dict[str, TableSpec] = {spec.name: spec for spec in TABLE_SPECS}

#: 全部表结构均已冻结（`frozen=True`）。保留该常量是为了让"哪些表被下游消费"
#: 这件事有唯一的查询入口：Gold 声明要读的表必须全部在这个元组里。
FROZEN_TABLES: tuple[str, ...] = tuple(s.name for s in TABLE_SPECS if s.frozen)

#: 12 个来源 → 目标表。键是 `sourceSystem.sourceEventType`，与注册表逐字一致；
#: 映射写死在这里而不是"按 eventType 猜"，因为猜错的代价是整张表口径错位。
SOURCE_TABLE: dict[str, str] = {
    "HUAWEI_IOTDA.GantryCapture": "dwd_gantry_capture",
    "HUAWEI_IOTDA.StationCapture": "dwd_station_capture",
    "HUAWEI_IOTDA.ProvCapture": "dwd_boundary_capture",
    "HUAWEI_IOTDA.ServiceAreaCapture": "dwd_service_area_capture",
    "HUAWEI_IOTDA.BorderWeighingCapture": "dwd_weigh_event",
    "HUAWEI_IOTDA.FeeRecord": "dwd_toll_transaction",
    "HUAWEI_IOTDA.FeeStationEnter": "dwd_toll_entry",
    "HUAWEI_IOTDA.FeeStationExit": "dwd_toll_exit",
    "GPS_PLATFORM.VehicleLocation": "dwd_vehicle_location",
    "INCIDENT_PLATFORM.TrafficIncident": "dwd_incident",
    "DEVICE_PLATFORM.DeviceStatus": "dwd_device_status",
    "ETC_CENTER.TollSettlement": "dwd_toll_settlement",
}

PARTITION_SOURCE = "business_date"
PARTITION_FIELD_ID = 1000
PARTITION_NAME = "business_date_day"

# ---------------------------------------------------------------------------
# 生产者登记：谁往这张表写数据
# ---------------------------------------------------------------------------
# 四种生产者，缺一类就会出"表在、列在、永远没数据"的静默故障：
#   event    —— Bronze 事件经 `standardize` 落表（12 个来源）
#   derived  —— 由本模块内的派生作业产出（设备日可用性）
#   external —— 由别的系统写入（Flink 轨迹作业），本仓只定义表结构
#   pending  —— 尚未接来源，表结构先冻结，Gold 保持 INPUT_MISSING
PRODUCER_EVENT = "event"
PRODUCER_DERIVED = "derived"
PRODUCER_EXTERNAL = "external"
PRODUCER_PENDING = "pending"

PRODUCERS: dict[str, tuple[str, str]] = {
    # 表名 → (类型, 说明)
    **{
        table: (PRODUCER_EVENT, f"Bronze 事件：{source}")
        for source, table in SOURCE_TABLE.items()
    },
    "dwd_device_availability": (
        PRODUCER_DERIVED,
        "availability.py 由 dwd_device_status 按日聚合",
    ),
    "dwd_vehicle_trajectory": (
        PRODUCER_EXTERNAL,
        "Flink 轨迹作业写入（car-monit-flink），本仓不产出",
    ),
    "dwd_trajectory_point": (
        PRODUCER_EXTERNAL,
        "Flink 轨迹作业写入（car-monit-flink），本仓不产出",
    ),
    "dwd_service_area_revenue": (
        PRODUCER_PENDING,
        "12 个来源里没有服务区营收源；等第 13 个来源或业务改口径（ADR-068）",
    ),
}


def producer_of(table: str) -> tuple[str, str] | None:
    """`(类型, 说明)`；未登记返回 ``None``（调用方按契约缺口处理）。"""

    return PRODUCERS.get(table)


def table_properties(spec: TableSpec) -> dict[str, str]:
    """与 03 §4.3 TBLPROPERTIES 对齐；另加两处运维必需项。"""

    return {
        "format-version": "2",
        "write.parquet.compression-codec": "zstd",
        "write.parquet.compression-level": "3",
        # 03 §4.3/§4.6：目标文件 512 MB
        "write.target-file-size-bytes": str(512 * 1024 * 1024),
        "write.distribution-mode": "hash",
        "write.metadata.delete-after-commit.enabled": "true",
        "write.metadata.previous-versions-max": "20",
        # Silver 保留 3 年（03 §10）；快照留 7 天 + 每月 1 个（03 §4.6）
        "history.expire.max-snapshot-age-ms": str(7 * 24 * 3600 * 1000),
        "history.expire.min-snapshots-to-keep": "5",
        "comment": spec.comment,
    }


# ---------------------------------------------------------------------------
# Schema / Arrow 构造
# ---------------------------------------------------------------------------


def _iceberg_type(field: FieldSpec, field_id: int) -> IcebergType:
    if field.kind == "flags":
        element_kind = field.element_kind or "string"
        # 注意：Iceberg 在 `create_table` 时会**重排嵌套字段 ID**（element 拿到
        # "最大字段 ID + 1"，而不是这里声明的值）。所以写 Arrow 时不能复用本函数
        # 推出的类型，必须用 `table_arrow_schema(table)` 从**表元数据**反推，
        # 否则 append 会报 `Could not find field with id: N`。
        return ListType(
            element_id=field_id,
            element_type=_KIND_TYPES[element_kind](),
            element_required=False,
        )
    try:
        return _KIND_TYPES[field.kind]()
    except KeyError as exc:  # pragma: no cover - 定义期错误
        raise SilverError("SCHEMA", f"未知字段类型 {field.kind}") from exc


def build_schema(fields: Sequence[FieldSpec]) -> Schema:
    """按声明顺序分配字段 ID。ID 一旦发布不得复用（Iceberg 用 ID 追踪列）。"""

    nested: list[NestedField] = []
    for index, field in enumerate(fields, start=1):
        nested.append(
            NestedField(
                field_id=index,
                name=field.name,
                field_type=_iceberg_type(field, index),
                required=field.required,
                doc=field.comment,
            )
        )
    return Schema(*nested)


_ARROW_CACHE: dict[str, pa.Schema] = {}


def arrow_schema_of(identifier: str, schema: Schema) -> pa.Schema:
    cached = _ARROW_CACHE.get(identifier)
    if cached is None:
        cached = schema_to_pyarrow(schema)
        _ARROW_CACHE[identifier] = cached
    return cached


def spec_schema(spec: TableSpec) -> Schema:
    return build_schema(spec.fields)


def spec_arrow_schema(spec: TableSpec) -> pa.Schema:
    return arrow_schema_of(spec.identifier, spec_schema(spec))


def table_arrow_schema(table: Table) -> pa.Schema:
    """从**已存在的表元数据**反推 Arrow schema，写数据必须用这个。

    代码里的 schema 与表里的 schema 在嵌套字段 ID 上会不一致（Iceberg 建表时
    重排嵌套 ID），直接拿代码里的 Arrow 去 append 会报 `Could not find field
    with id`。以表元数据为准，同时也就自动兼容了"表里多了一个可空列"的情况。
    """

    return schema_to_pyarrow(table.schema())


def _coerce(kind: str, value: Any) -> Any:
    """把 Python 值收敛到目标类型的**值域**；类型由 arrow schema 保证。

    重跑幂等的前提是这一步是纯函数：同输入必须同输出，且不接受"隐式截断"
    （比如把 `Decimal("1.2345678")` 静默砍成 6 位而不报错——那会让两次重跑
    得到不同的值，取决于值从哪条路径来）。
    """

    if value is None:
        return None
    if kind == "string":
        return value if isinstance(value, str) else str(value)
    if kind == "int":
        return to_int(value)
    if kind == "long":
        return to_int(value)
    if kind == "bool":
        return bool(value)
    if kind == "date":
        if isinstance(value, datetime):
            return value.date()
        if isinstance(value, date):
            return value
        try:
            return date.fromisoformat(str(value))
        except ValueError:
            return None
    if kind == "timestamp":
        if isinstance(value, datetime):
            return value
        if isinstance(value, date):
            return datetime(value.year, value.month, value.day)
        try:
            return datetime.fromisoformat(str(value).replace("Z", "+00:00")).replace(tzinfo=None)
        except ValueError:
            return None
    if kind == "decimal10_6":
        return to_decimal(value, scale=6)
    if kind == "decimal6_2":
        return to_decimal(value, scale=2)
    if kind == "flags":
        if isinstance(value, (list, tuple)):
            return [str(item) for item in value]
        return None
    raise SilverError("SCHEMA", f"未知字段类型 {kind}")


def rows_to_arrow(
    spec: TableSpec,
    rows: Iterable[Mapping[str, Any]],
    *,
    arrow_schema: pa.Schema | None = None,
) -> pa.Table:
    """按表结构构造 Arrow，并 cast 到 Iceberg 的精确类型（含非空标记）。

    `arrow_schema` 应传 `table_arrow_schema(table)` 的结果；不传时退回代码里的
    声明（只适合不落表的纯单测，真正 append 前一定要用表元数据那份）。

    不做"缺列就补 null"的宽容处理：公共列缺失说明映射写错了，宁可当场炸，
    也不要在湖里留下一批列全空、Gold 算出来是 0 的假数据。
    """

    arrow_schema = arrow_schema or spec_arrow_schema(spec)
    materialized = list(rows)
    if not materialized:
        return arrow_schema.empty_table()

    data: dict[str, pa.Array] = {}
    for field in spec.fields:
        target = arrow_schema.field(field.name).type
        values = [_coerce(field.kind, row.get(field.name)) for row in materialized]
        try:
            data[field.name] = pa.array(values, type=target)
        except (pa.ArrowInvalid, pa.ArrowTypeError):
            # Decimal 精度不足（如 6 位小数超出 decimal(10,6) 的整数位）时先推断再 cast，
            # 让错误信息落在 cast 上而不是构造上，便于定位到具体列。
            data[field.name] = pa.array(values).cast(target)
    table = pa.table(data)
    return table.cast(arrow_schema)


# ---------------------------------------------------------------------------
# 建表
# ---------------------------------------------------------------------------


def _partition_spec(spec: TableSpec, schema: Schema) -> PartitionSpec:
    source_id = schema.find_field(PARTITION_SOURCE).field_id
    return PartitionSpec(
        PartitionField(
            source_id=source_id,
            field_id=PARTITION_FIELD_ID,
            transform=DayTransform(),
            name=PARTITION_NAME,
        )
    )


def _verify_table(table: Table, spec: TableSpec) -> None:
    """既有表与代码不一致时拒绝继续写（只允许"加可空列"，这里连加列也不允许）。

    Silver 的表结构是 C 线（Gold）的编译期假设。允许悄悄演进，等于让 Gold
    在运行期才发现列没了 —— 那时已经写进一批错口径的指标。
    """

    actual = {f.name: f for f in table.schema().fields}
    problems: list[str] = []
    for field in spec.fields:
        got = actual.get(field.name)
        if got is None:
            problems.append(f"缺列 {field.name}")
            continue
        want = _iceberg_type(field, got.field_id)
        # 比较类型签名（`str()`）而不是对象相等：Iceberg 建表时会重排嵌套字段 ID，
        # 对象相等会误报 list<string> 不一致。
        if str(got.field_type) != str(want):
            problems.append(f"{field.name} 类型不一致：表={got.field_type} 代码={want}")
        if field.required and not got.required:
            problems.append(f"{field.name} 代码要求非空，表里可空")
    for name in actual:
        if name not in spec.column_names:
            problems.append(f"表里存在代码未定义的列 {name}")
    if problems:
        raise SilverError(
            "SCHEMA",
            f"{spec.identifier} 与代码定义不一致，拒绝写入：\n  - " + "\n  - ".join(problems),
        )


def ensure_table(catalog: Catalog, spec: TableSpec) -> Table:
    try:
        catalog.create_namespace_if_not_exists(SILVER_NAMESPACE)
    except NamespaceAlreadyExistsError:  # 并发建表竞态
        pass
    try:
        table = catalog.load_table(spec.identifier)
    except NoSuchTableError:
        schema = spec_schema(spec)
        return catalog.create_table(
            identifier=spec.identifier,
            schema=schema,
            partition_spec=_partition_spec(spec, schema),
            properties=table_properties(spec),
        )
    _verify_table(table, spec)
    return table


def ensure_silver_tables(catalog: Catalog, *, only: Iterable[str] | None = None) -> dict[str, Table]:
    """建（或校验）全部 `lh_silver.dwd_*` 表。**幂等**，可在每次作业启动时调用。

    `only` 给单测用：只建关心的表，避免每个用例都建 14 张表拖慢反馈。
    """

    wanted = set(only) if only is not None else set(TABLES)
    unknown = wanted - set(TABLES)
    if unknown:
        raise SilverError("SCHEMA", f"未知的 Silver 表：{sorted(unknown)}")
    return {name: ensure_table(catalog, TABLES[name]) for name in sorted(wanted)}


def table_columns(spec_or_name: TableSpec | str) -> tuple[str, ...]:
    spec = TABLES[spec_or_name] if isinstance(spec_or_name, str) else spec_or_name
    return spec.column_names


def describe() -> list[dict[str, Any]]:
    return [
        {
            "table": spec.identifier,
            "frozen": spec.frozen,
            "columns": [
                {
                    "name": field.name,
                    "type": str(_iceberg_type(field, index)),
                    "required": field.required,
                    "comment": field.comment,
                }
                for index, field in enumerate(spec.fields, start=1)
            ],
        }
        for spec in TABLE_SPECS
    ]


__all__ = [
    "COMMON_COLUMNS",
    "COMMON_HEAD",
    "COMMON_TAIL",
    "DIM_NAMESPACE",
    "FROZEN_TABLES",
    "FieldSpec",
    "PRODUCERS",
    "PRODUCER_DERIVED",
    "PRODUCER_EVENT",
    "PRODUCER_EXTERNAL",
    "PRODUCER_PENDING",
    "SILVER_NAMESPACE",
    "SOURCE_TABLE",
    "TABLES",
    "TableSpec",
    "arrow_schema_of",
    "build_schema",
    "describe",
    "ensure_silver_tables",
    "ensure_table",
    "producer_of",
    "rows_to_arrow",
    "spec_arrow_schema",
    "spec_schema",
    "table_arrow_schema",
    "table_columns",
    "table_properties",
]
