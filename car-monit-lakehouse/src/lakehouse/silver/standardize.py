"""Bronze 行 → Silver 行：**逐来源**的字段映射。

为什么不用"一张万能映射表 + 字段名归一"
--------------------------------------
12 个来源的字段名、时间列、方向语义、车牌格式都不一样：

- 门架/收费站/省界用 `snapshottime`/`headcapturetime`，称重用 `checkTime`，
  服务区用 `crosstime`，收费交易用 `transtime`；
- 车牌列叫 `platenumber` / `plateNo` / `vehicleplate` / `identifyvehicleid` /
  `envehicleid`，其中 `FeeRecord` 还把颜色码拼在车牌尾部（`plate_core_color_suffix`）；
- `cardirectioncode` 在收费站是 ENTRY/EXIT，在门架**恒为 NONE**（03 附录 A.1）。

写一张万能表就要在每个字段上堆 `if source == ...`，等于把 12 份映射挤进一个函数：
改一个来源会误伤另一个，而且没法给单个来源写断言。所以这里**一个来源一个提取器**，
公共部分（信封列、车牌、设施、坐标、质量标记）只写一遍。

两类失败，语义不同（沿用 `dq.py`）
--------------------------------
- **拒收**（`SilverError`）：`event_id`/`source_key` 为空、`event_time` 无法解析、
  金额或重量为负、来源未注册。这些写进 Silver 就是脏数据，且无法在 Silver 修。
- **打标**（`quality_flags`）：车牌不可规范化、坐标越界、维度未命中、低置信、
  迟到、重复投递…… 行照写，标记留给 Gold 单列统计与人工复核（03 §8.1）。

`event_time` 为什么拒收而不是置空
---------------------------------
03 §8.1 对 `TIME_INVALID` 的处理写的是"Silver 置空"，但 Silver 的 `event_time`
是**非空列**，且它是分区列 `business_date` 的来源。把空时间填成 `ingest_time`
会让"列里的业务时间"和"分区里的业务日"互相矛盾，一条 2026-12-31 23:50 的流水
会被记进 2027-01-01 的分区。宁可拒收并计数（Bronze 保证非空，这条只会被手工
构造的脏样本触发），也不要在湖里留一条时间自相矛盾的行。
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import date, datetime
from typing import Any, Callable, Iterable, Mapping

import orjson

from ..crypto import PlateTokenizer
from ..envelope import EnvelopeError, parse_timestamp
from ..registry import Registry, SourceDef, load_registry
from . import common as C
from .tables import SOURCE_TABLE, TABLES, TableSpec

# ---------------------------------------------------------------------------
# Bronze 行 → 强类型记录
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class BronzeRecord:
    """Silver 需要的 Bronze 列，**只取这些**。

    不直接把 Bronze 行 dict 传下去：Bronze 有 26 列（含密文、`payload_hash`、
    `dedupe_key`），Silver 用不到；而且 Bronze 的 `payload` 是密文，必须显式解密
    一次。用 dataclass 把"用到的字段"和"解密动作"钉在边界上，映射函数就不会
    意外读到明文密文混用的字段。
    """

    ingest_id: str
    event_id: str
    source_system: str
    source_event_type: str
    source_key: str
    source_version: str | None
    operation: str
    event_time: datetime | None
    ingest_time: datetime | None
    business_date: date | None
    schema_version: int | None
    raw_ref: str | None
    plate_token: str | None
    payload: Mapping[str, Any]
    tombstone: bool
    is_duplicate: bool

    @property
    def source_id(self) -> str:
        return f"{self.source_system}.{self.source_event_type}"

    @classmethod
    def from_row(
        cls,
        row: Mapping[str, Any],
        *,
        protector: Any = None,
    ) -> "BronzeRecord":
        """从 Bronze 行构造；`payload` 直接给 dict 时不再解密（单测/fixture 用）。"""

        payload = _payload_of(row, protector)
        event_time = _as_datetime(row.get("event_time"))
        business_date = row.get("business_date")
        if isinstance(business_date, str):
            business_date = date.fromisoformat(business_date)
        operation = str(row.get("operation") or "").upper()
        return cls(
            ingest_id=str(row.get("ingest_id") or ""),
            event_id=str(row.get("event_id") or ""),
            source_system=str(row.get("source_system") or ""),
            source_event_type=str(row.get("source_event_type") or ""),
            source_key=str(row.get("source_key") or ""),
            source_version=_opt_text(row.get("source_version")),
            operation=operation,
            event_time=event_time,
            ingest_time=_as_datetime(row.get("ingest_time")),
            business_date=business_date,
            schema_version=C.to_int(row.get("schema_version")),
            raw_ref=_opt_text(row.get("raw_ref")),
            plate_token=_opt_text(row.get("plate_token")),
            payload=payload,
            tombstone=bool(row.get("tombstone")) or operation == "DELETE",
            is_duplicate=bool(row.get("is_duplicate")),
        )


def _opt_text(value: Any) -> str | None:
    if value is None:
        return None
    text = str(value).strip()
    return text or None


def _as_datetime(value: Any) -> datetime | None:
    if value is None or isinstance(value, datetime):
        return value
    if isinstance(value, date):
        return datetime(value.year, value.month, value.day)
    try:
        return datetime.fromisoformat(str(value).replace("Z", "+00:00")).replace(tzinfo=None)
    except ValueError:
        return None


def _payload_of(row: Mapping[str, Any], protector: Any) -> dict[str, Any]:
    """取明文 payload：优先直接用 `payload` dict，否则解密 `payload_cipher`。

    两种形态都要支持：真实 Bronze 行只有密文列；测试 fixture 想直给 payload。
    密文且没给 protector 时**报错而不是当成空 payload**——静默当成空会写出
    一批"字段全空但行数对"的 Silver 行，对账看不出来。
    """

    raw = row.get("payload")
    if isinstance(raw, Mapping):
        return dict(raw)
    cipher = row.get("payload_cipher")
    if cipher is None:
        return {}
    if protector is None:
        raise C.SilverError(
            "PAYLOAD", "Bronze 行带 payload_cipher 但没有提供 PayloadProtector"
        )
    blob = protector.unprotect(bytes(cipher))
    decoded = orjson.loads(blob)
    if not isinstance(decoded, dict):
        raise C.SilverError("PAYLOAD", "payload 解密后不是对象")
    return decoded


# ---------------------------------------------------------------------------
# 取值小工具
# ---------------------------------------------------------------------------

_COORD_LON_KEYS = ("longitude", "lon", "lng", "gcjLon", "wgsLon", "经度")
_COORD_LAT_KEYS = ("latitude", "lat", "gcjLat", "wgsLat", "纬度")
_ORG_KEYS = ("orgcode", "org_code", "orgCode", "org_id", "toll_org_code")
_PILE_KEYS = ("pileno", "pile_no", "pileNo", "start_pile_no")
_SPEED_KEYS = ("speed", "vehiclespeed", "vehicleSpeed", "speedKph")
_CONFIDENCE_KEYS = ("plateconfidence", "plateConfidence", "confidence")
_COORD_SYSTEM_KEYS = ("coordinatesystem", "coordinateSystem", "coordinate_system")


def _present(payload: Mapping[str, Any], key: str) -> bool:
    if key not in payload:
        return False
    value = payload[key]
    return not (value is None or (isinstance(value, str) and not value.strip()))


def _opt_time(payload: Mapping[str, Any], keys: Iterable[str], tz: str) -> datetime | None:
    """容错解析源时间列；解析不了返回 None（不抛，因为业务时间以信封为准）。"""

    value = C.first(payload, *keys)
    if value is None:
        return None
    try:
        return parse_timestamp(value, tz)
    except EnvelopeError:
        return None


def _coords(payload: Mapping[str, Any]) -> tuple[tuple[float, float] | None, bool]:
    """返回 `(坐标, 源里是否声明了坐标)`。

    必须区分"没有坐标列"和"有坐标列但越界"：前者不该打 `COORD_INVALID`
    （收费交易本来就没有经纬度），后者必须打标（03 §8.1）。
    """

    declared = any(_present(payload, k) for k in _COORD_LON_KEYS) or any(
        _present(payload, k) for k in _COORD_LAT_KEYS
    )
    if not declared:
        return None, False
    return C.coordinate(payload), True


def _capture_fields(
    payload: Mapping[str, Any],
    *,
    travel_keys: Iterable[str] = (),
    passage_keys: Iterable[str] = (),
    passage_default: str = C.UNKNOWN,
    media_keys: Iterable[str] = (),
) -> dict[str, Any]:
    """8 类抓拍/称重/收费表共有的形状（`tables._capture_fields` 的填充实现）。"""

    return {
        "vehicle_type_code": C.vehicle_type(
            C.first(payload, "cartypecode", "vehicleTypeCode", "vehicletype", "vehicleType")
        ),
        "road_code": C.text_of(C.first(payload, "roadcode", "road_code", "roadCode")),
        "section_code": C.text_of(C.first(payload, "sectioncode", "section_code", "sectionCode")),
        "travel_direction": C.travel_direction(C.first(payload, *travel_keys)),
        "passage_direction": C.passage_direction(
            C.first(payload, *passage_keys), passage_default
        ),
        "coordinate_system": C.text_of(C.first(payload, *_COORD_SYSTEM_KEYS)),
        "pile_no": C.text_of(C.first(payload, *_PILE_KEYS)),
        "speed_kph": C.to_decimal(C.first(payload, *_SPEED_KEYS), scale=2),
        "media_id": C.media_id(C.first(payload, *media_keys)),
        "confidence": C.to_smallint(C.first(payload, *_CONFIDENCE_KEYS), low=0, high=100),
    }


def _facility(value: Any) -> tuple[str | None, str | None]:
    """设施键 → `(facility_id, facility_code)`。

    两者刻意存同一份源值：`facility_code` 是"源里写的是什么"（用于排障与
    主数据比对），`facility_id` 是"维度外键"（主数据接入后可能被映射成另一个
    ID）。现在没有主数据，两者相同，但列分开留出演进空间。
    """

    text = C.text_of(value)
    return text, text


# ---------------------------------------------------------------------------
# 各来源的专属字段
# ---------------------------------------------------------------------------

Extractor = Callable[[Mapping[str, Any], SourceDef], dict[str, Any]]

_EXTRACTORS: dict[str, Extractor] = {}


def _for(*keys: str) -> Callable[[Extractor], Extractor]:
    def register(func: Extractor) -> Extractor:
        for key in keys:
            if key in _EXTRACTORS:  # pragma: no cover - 定义期错误
                raise C.SilverError("SCHEMA", f"来源 {key} 的提取器重复注册")
            _EXTRACTORS[key] = func
        return func

    return register


@_for("HUAWEI_IOTDA.GantryCapture")
def _gantry(payload: Mapping[str, Any], source: SourceDef) -> dict[str, Any]:
    """门架抓拍（03 附录 A.1）：`cardirection` 门架恒为 NONE，不读源值。"""

    facility_id, facility_code = _facility(
        C.first(payload, "gantrycode", "gantryid", "gantry_code", "devicecode", "deviceId")
    )
    return {
        "gantry_id": facility_id,
        "lane_code": C.text_of(C.first(payload, "laneid", "lane_code", "laneId")),
        "facility_id": facility_id,
        "facility_code": facility_code,
        **_capture_fields(
            payload,
            travel_keys=("maindirection", "direction"),
            passage_keys=(),
            passage_default="NONE",
            media_keys=("snappicturepath", "plateimage", "headimage"),
        ),
    }


@_for("HUAWEI_IOTDA.StationCapture")
def _station(payload: Mapping[str, Any], source: SourceDef) -> dict[str, Any]:
    """收费站抓拍：`cardirectioncode` → ENTRY/EXIT（与收费交易语义分开）。"""

    facility_id, facility_code = _facility(
        C.first(
            payload,
            "stationcode",
            "tollstationid",
            "stationid",
            "tollcode",
            "gantrycode",
            "gantryid",
        )
    )
    return {
        "station_id": facility_id,
        "lane_id": C.text_of(C.first(payload, "laneid", "lane_id", "laneId")),
        "facility_id": facility_id,
        "facility_code": facility_code,
        **_capture_fields(
            payload,
            travel_keys=("maindirection", "direction"),
            passage_keys=("cardirectioncode", "cardirection"),
            media_keys=("snappicturepath", "plateimage", "headimage"),
        ),
    }


@_for("HUAWEI_IOTDA.ProvCapture")
def _boundary(payload: Mapping[str, Any], source: SourceDef) -> dict[str, Any]:
    """省界抓拍：省界方向字典 → UP/DOWN；门架键同时保留在 `gantry_id`。"""

    boundary = C.text_of(C.first(payload, "boundarycode", "boundary_code"))
    gantry = C.text_of(C.first(payload, "gantrycode", "gantryid", "gantry_code"))
    facility_id, facility_code = _facility(boundary or gantry)
    return {
        "boundary_id": boundary or facility_id,
        "adjacent_province": C.text_of(
            C.first(payload, "adjacentprovince", "adjacentProvince", "province")
        ),
        "gantry_id": gantry,
        "facility_id": facility_id,
        "facility_code": facility_code,
        **_capture_fields(
            payload,
            travel_keys=("direction", "maindirection"),
            passage_keys=(),
            passage_default="NONE",
            media_keys=("snappicturepath", "plateimage", "headimage"),
        ),
    }


@_for("HUAWEI_IOTDA.ServiceAreaCapture")
def _service_area(payload: Mapping[str, Any], source: SourceDef) -> dict[str, Any]:
    """服务区抓拍：`laneType` 原值进 `entrance_type`，进出方向读 `inoutFlag`。"""

    facility_id, facility_code = _facility(
        C.first(payload, "serviceareacode", "serviceAreaCode", "service_code", "siteid")
    )
    return {
        "service_area_id": facility_id,
        "entrance_type": C.text_of(C.first(payload, "lanetype", "laneType")),
        "stay_seconds": _stay_seconds(payload, source.timezone),
        "facility_id": facility_id,
        "facility_code": facility_code,
        **_capture_fields(
            payload,
            travel_keys=("laneType", "lanetype", "direction"),
            passage_keys=("inoutflag", "inoutFlag", "laneType"),
            media_keys=("platepicurl", "targetpicurl", "snappicturepath"),
        ),
    }


def _stay_seconds(payload: Mapping[str, Any], tz: str) -> int | None:
    """停留秒数：源里有就直接用，否则用 `entime`/`extime` 求差（不臆造）。"""

    direct = C.to_int(C.first(payload, "stayseconds", "staySeconds", "stay_time"))
    if direct is not None:
        return direct
    entered = _opt_time(payload, ("entime", "entertime", "intime"), tz)
    left = _opt_time(payload, ("extime", "exittime", "outtime"), tz)
    if entered and left and left >= entered:
        return int((left - entered).total_seconds())
    return None


@_for("HUAWEI_IOTDA.BorderWeighingCapture")
def _weigh(payload: Mapping[str, Any], source: SourceDef) -> dict[str, Any]:
    """省界称重：重量单位按 kg 入库（注册表备注要求逐源确认）。"""

    facility_id, facility_code = _facility(
        C.first(payload, "weighpointcode", "weighPointCode", "siteid", "siteId")
    )
    return {
        "weigh_point_id": facility_id,
        "axle_count": C.to_smallint(
            C.first(payload, "axlenum", "axlecount", "axleNum"), low=0, high=100
        ),
        "weight_kg": C.to_int(C.first(payload, "vehicleweight", "totalweight", "weight")),
        "overload_kg": C.to_int(C.first(payload, "overweight", "overWeight", "overload")),
        "facility_id": facility_id,
        "facility_code": facility_code,
        **_capture_fields(
            payload,
            travel_keys=("direction",),
            passage_keys=(),
            passage_default="NONE",
            media_keys=("weighingimagesarry", "weighingImagesArry"),
        ),
    }


@_for("HUAWEI_IOTDA.FeeRecord")
def _toll_transaction(payload: Mapping[str, Any], source: SourceDef) -> dict[str, Any]:
    """收费交易（03 附录 A.2）。

    **不臆造出口站**：现网 `ods_lwzsfsj_fee_records_01` 没有独立的出口站字段时
    就写 NULL，出口信息以 `gantryid`（最近门架）派生；A.2 明确要求"不得假设存在
    `extollstationid`"，所以这里按存在性逐级回退，不补默认值。

    `station_id` 是**归属站**，与入口/出口两个原始列并存（第三轮补，ADR-065）：
    09 §3 定"跨省交易按出口站归属"，所以取 `exit_station_id or entry_station_id`。
    缺出口站时回退入口站而不是留空——留空会让这笔钱在 Gold 里落进 UNKNOWN 维度，
    既算不出站级收费额，也无法在排障时追回。`facility_id` 与它同值，否则维度解析
    会按入口站补 `org_code`，而指标按出口站分组，两边机构对不上。
    """

    entry = C.text_of(
        C.first(
            payload,
            "entrystationid",
            "entollstationid",
            "entollstationhex",
            "entry_station_id",
        )
    )
    exit_station = C.text_of(
        C.first(payload, "exitstationid", "extollstationid", "extollstationhex", "exit_station_id")
    )
    station = exit_station or entry
    facility_id, facility_code = _facility(station)
    return {
        "entry_station_id": entry,
        "exit_station_id": exit_station,
        "station_id": station,
        "last_gantry_id": C.text_of(C.first(payload, "gantryid", "lastgantryid", "gantryhex")),
        "fee_amount_fen": C.to_fen(C.first(payload, "fee", "transfee", "fee_amount")),
        "transaction_type": C.text_of(C.first(payload, "transtype", "tradetype")),
        "vehicle_class": C.text_of(C.first(payload, "vehicleclass", "vehicleClass")),
        "axle_count": C.to_smallint(
            C.first(payload, "axlecount", "axleNum"), low=0, high=100
        ),
        "weight_kg": C.to_int(C.first(payload, "totalweight", "vehicleweight", "weight")),
        "facility_id": facility_id,
        "facility_code": facility_code,
        **_capture_fields(
            payload,
            travel_keys=(),
            passage_keys=("entryexit",),
            media_keys=(),
        ),
    }


@_for("HUAWEI_IOTDA.FeeStationEnter")
def _toll_entry(payload: Mapping[str, Any], source: SourceDef) -> dict[str, Any]:
    """入口交易：`entime` 是本表唯一的时间语义列，业务时间仍取信封。"""

    facility_id, facility_code = _facility(
        C.first(
            payload,
            "entrystationid",
            "entollstationid",
            "entollstationhex",
            "tollstationid",
            "stationid",
            "tollcode",
        )
    )
    return {
        "station_id": facility_id,
        "lane_id": C.text_of(C.first(payload, "entolllaneid", "laneid", "lane_id")),
        "entry_time": _opt_time(payload, ("entime", "entrytime"), source.timezone),
        "vehicle_class": C.text_of(C.first(payload, "vehicleclass", "vehicleClass")),
        "facility_id": facility_id,
        "facility_code": facility_code,
        **_capture_fields(
            payload,
            travel_keys=(),
            passage_keys=(),
            passage_default="ENTRY",
            media_keys=(),
        ),
    }


@_for("HUAWEI_IOTDA.FeeStationExit")
def _toll_exit(payload: Mapping[str, Any], source: SourceDef) -> dict[str, Any]:
    """出口交易：`extime` + `fee`；方向固定 EXIT。"""

    facility_id, facility_code = _facility(
        C.first(
            payload,
            "exitstationid",
            "extollstationid",
            "extollstationhex",
            "tollstationid",
            "stationid",
            "tollcode",
        )
    )
    return {
        "station_id": facility_id,
        "lane_id": C.text_of(C.first(payload, "extolllaneid", "laneid", "lane_id")),
        "exit_time": _opt_time(payload, ("extime", "exittime"), source.timezone),
        "fee_amount_fen": C.to_fen(C.first(payload, "fee", "transfee")),
        "facility_id": facility_id,
        "facility_code": facility_code,
        **_capture_fields(
            payload,
            travel_keys=(),
            passage_keys=(),
            passage_default="EXIT",
            media_keys=(),
        ),
    }


@_for("GPS_PLATFORM.VehicleLocation")
def _location(payload: Mapping[str, Any], source: SourceDef) -> dict[str, Any]:
    """GPS 定位：设施键取 `device_id`（维度关联走 `dim_device`，见 dims.py）。

    注册表 `facility.type=ROAD` 只用于判断"这个来源有设施归属"，真正的维度外键
    与 `dims.FACT_DIM_SOURCES` 对齐；路段信息保留在 `road_code`，不塞进 facility。
    """

    device = C.text_of(C.first(payload, "deviceid", "deviceId", "device_id"))
    facility_id, facility_code = _facility(device)
    lon, lat = C.coordinate(payload) or (None, None)
    return {
        "device_id": device,
        "lon": C.to_decimal(lon, scale=6),
        "lat": C.to_decimal(lat, scale=6),
        "speed_kph": C.to_decimal(C.first(payload, *_SPEED_KEYS), scale=2),
        "accuracy_m": C.to_decimal(
            C.first(payload, "accuracy", "accuracym", "accuracyM"), scale=2
        ),
        "facility_id": facility_id,
        "facility_code": facility_code,
        "vehicle_type_code": C.vehicle_type(
            C.first(payload, "vehicleTypeCode", "cartypecode")
        ),
        "road_code": C.text_of(C.first(payload, "roadcode", "roadCode", "road_code")),
        "section_code": C.text_of(C.first(payload, "sectioncode", "sectionCode")),
        "travel_direction": C.travel_direction(C.first(payload, "heading", "direction")),
        "passage_direction": "NONE",
        "coordinate_system": C.text_of(C.first(payload, *_COORD_SYSTEM_KEYS)),
        "pile_no": C.text_of(C.first(payload, *_PILE_KEYS)),
    }


@_for("INCIDENT_PLATFORM.TrafficIncident")
def _incident(payload: Mapping[str, Any], source: SourceDef) -> dict[str, Any]:
    """交通事件：无车牌、无坐标，维度键取 `section_code`。"""

    section = C.text_of(C.first(payload, "sectioncode", "sectionCode", "section_code"))
    facility_id, facility_code = _facility(section)
    return {
        "incident_id": C.text_of(C.first(payload, "incidentid", "incidentId")),
        "incident_type": C.text_of(C.first(payload, "incidenttype", "incidentType", "type")),
        "severity": C.text_of(C.first(payload, "severity", "level")),
        "status": C.text_of(C.first(payload, "status", "state")),
        "road_code": C.text_of(C.first(payload, "roadcode", "roadCode", "road_code")),
        "section_code": section,
        "description": C.text_of(C.first(payload, "description", "desc")),
        "resolved_time": _opt_time(
            payload, ("resolvedtime", "resolvedTime", "endtime"), source.timezone
        ),
        "facility_id": facility_id,
        "facility_code": facility_code,
    }


_ONLINE_STATUS = {
    "1": "ONLINE",
    "0": "OFFLINE",
    "ON": "ONLINE",
    "OFF": "OFFLINE",
    "ONLINE": "ONLINE",
    "OFFLINE": "OFFLINE",
}


@_for("DEVICE_PLATFORM.DeviceStatus")
def _device_status(payload: Mapping[str, Any], source: SourceDef) -> dict[str, Any]:
    """设备状态：`online_status` 归一到 ONLINE/OFFLINE/UNKNOWN，源状态码另存。"""

    device = C.text_of(C.first(payload, "deviceid", "deviceId", "device_id"))
    facility_id, facility_code = _facility(device)
    raw_status = C.first(payload, "onlinestatus", "onlineStatus", "status", "statusCode")
    normalized = (
        C.UNKNOWN
        if raw_status is None
        else _ONLINE_STATUS.get(str(raw_status).strip().upper(), C.UNKNOWN)
    )
    return {
        "device_id": device,
        "device_type": C.text_of(C.first(payload, "devicetype", "deviceType")),
        "online_status": normalized,
        "status_code": C.text_of(raw_status),
        "road_code": C.text_of(C.first(payload, "roadcode", "roadCode", "road_code")),
        "section_code": C.text_of(C.first(payload, "sectioncode", "sectionCode")),
        "facility_id": facility_id,
        "facility_code": facility_code,
    }


@_for("ETC_CENTER.TollSettlement")
def _settlement(payload: Mapping[str, Any], source: SourceDef) -> dict[str, Any]:
    """清分结算：金额单位按分；`transaction_count` 是笔数不是金额。"""

    facility_id, facility_code = _facility(
        C.first(payload, "stationid", "stationId", "tollstationid", "tollcode")
    )
    return {
        "settlement_id": C.text_of(C.first(payload, "settlementid", "settlementId")),
        "station_id": facility_id,
        "fee_amount_fen": C.to_fen(
            C.first(payload, "fee", "amount", "settleamount", "totalamount")
        ),
        "transaction_count": C.to_int(
            C.first(payload, "transactioncount", "transactionCount", "count")
        ),
        "settlement_type": C.text_of(
            C.first(payload, "settlementtype", "settlementType", "type")
        ),
        "facility_id": facility_id,
        "facility_code": facility_code,
    }


# ---------------------------------------------------------------------------
# 公共部分 + 打标
# ---------------------------------------------------------------------------

#: 各来源的媒体列（03 §8.1 `MEDIA_MISSING`）。表里没有媒体列的来源不列。
MEDIA_KEYS: dict[str, tuple[str, ...]] = {
    "HUAWEI_IOTDA.GantryCapture": ("snappicturepath", "plateimage", "headimage"),
    "HUAWEI_IOTDA.StationCapture": ("snappicturepath", "plateimage", "headimage"),
    "HUAWEI_IOTDA.ProvCapture": ("snappicturepath", "plateimage", "headimage"),
    "HUAWEI_IOTDA.ServiceAreaCapture": ("platepicurl", "targetpicurl", "snappicturepath"),
    "HUAWEI_IOTDA.BorderWeighingCapture": ("weighingimagesarry", "weighingImagesArry"),
}

#: 各来源的"设施是否声明了方向"。注册表 direction.fields 为空表示方向无意义，
#: 这时不能因为解析出 UNKNOWN 就打 `DIRECTION_UNKNOWN`（会把正常数据标成异常）。
#: `ServiceAreaCapture` 的 `laneType` 是**出入口类型**不是行驶方向，故不在列；
#: 同理 `StationCapture` 的 `cardirectioncode` 是**进出方向**（已进
#: `passage_direction`），不是行驶方向——把它算进"声明了方向"会让每个只有
#: 进出方向的收费站抓拍都背上一个假的 `DIRECTION_UNKNOWN`，污染 Gold 的
#: "方向未知占比"。
_DIRECTION_DECLARED: dict[str, tuple[str, ...]] = {
    "HUAWEI_IOTDA.GantryCapture": ("maindirection", "direction"),
    "HUAWEI_IOTDA.StationCapture": ("maindirection", "direction"),
    "HUAWEI_IOTDA.ProvCapture": ("direction",),
    "HUAWEI_IOTDA.BorderWeighingCapture": ("direction",),
    "GPS_PLATFORM.VehicleLocation": ("heading",),
}


def target_table(source: SourceDef) -> TableSpec:
    name = SOURCE_TABLE.get(source.key)
    if name is None:
        raise C.SilverError(
            "REGISTRY",
            f"来源 {source.key} 没有 Silver 目标表（tables.SOURCE_TABLE 未登记）",
        )
    return TABLES[name]


def _plate(
    record: BronzeRecord,
    source: SourceDef,
    tokenizer: PlateTokenizer | None,
) -> tuple[str | None, str | None, int | None]:
    """车牌三件套：`plate_key` / `plate_masked` / `plate_color_code`。

    顺序不能换：先按来源格式拆出颜色后缀，再规范化，最后 HMAC。反过来会把
    `赣B21E85_1` 整体做 HMAC，收费与门架两个来源的同一辆车永远对不上。
    """

    if not source.plate_column:
        return None, None, None

    raw = record.payload.get(source.plate_column)
    color: int | None
    if source.plate_color_column == "_suffix":
        core_raw, suffix_color = C.split_plate_color_suffix(raw)
        color = suffix_color or C.plate_color_code(
            C.first(record.payload, "platecolorcode", "plateColorCode", "platecolor")
        )
    else:
        core_raw = raw
        color = C.plate_color_code(
            C.first(record.payload, "platecolorcode", "plateColorCode", "platecolor")
        )

    core = C.normalize_plate(core_raw)
    plate_key = record.plate_token or (
        tokenizer.token(core) if (core and tokenizer is not None) else None
    )
    return plate_key, C.mask_plate(core), color


def _has_value(value: Any) -> bool:
    if value is None:
        return False
    return bool(str(value).strip())


def _apply_quality_flags(
    record: BronzeRecord,
    source: SourceDef,
    row: Mapping[str, Any],
    *,
    coord_declared: bool,
    coord_ok: bool,
    dim_miss: bool,
    extra: tuple[str, ...] = (),
) -> C.QualityFlags:
    flags = C.QualityFlags()

    # 车牌
    if row.get("plate_key") is None and source.plate_column and _has_value(
        record.payload.get(source.plate_column)
    ):
        flags = flags.add(C.PLATE_INVALID)
    confidence = row.get("confidence")
    if confidence is not None and confidence < C.LOW_CONFIDENCE:
        flags = flags.add(C.PLATE_LOW_CONF)

    # 坐标：只有"声明了坐标但解析不出来/越界"才打标
    if coord_declared and not coord_ok:
        flags = flags.add(C.COORD_INVALID)

    # 维度
    if dim_miss:
        flags = flags.add(C.DIM_MISS)

    # 媒体
    media_keys = MEDIA_KEYS.get(source.key, ())
    if media_keys and row.get("media_id") is None:
        flags = flags.add(C.MEDIA_MISSING)

    # 时间：迟到 / 偏差
    if record.event_time is not None and record.ingest_time is not None:
        delta = (record.ingest_time - record.event_time).total_seconds()
        if abs(delta) > C.MAX_SKEW_S:
            flags = flags.add(C.TIME_SKEW)
        if delta > C.MAX_LATENESS_S:
            flags = flags.add(C.LATE)

    # 方向：声明了方向列但字典里没有 → 不能悄悄当 UNKNOWN
    if source.key in _DIRECTION_DECLARED:
        declared = _DIRECTION_DECLARED[source.key]
        has_value = any(_present(record.payload, k) for k in declared)
        travel = row.get("travel_direction")
        if has_value and travel == C.UNKNOWN:
            flags = flags.add(C.DIRECTION_UNKNOWN)

    if record.is_duplicate:
        flags = flags.add(C.DUPLICATE)
    if record.operation == "REPAIR":
        flags = flags.add(C.RECOMPUTED)
    if not record.source_version:
        flags = flags.add(C.SOURCE_VERSION_UNKNOWN)
    if extra:
        flags = flags.add(*extra)

    return flags


def _reject_negative(row: Mapping[str, Any], *, event_id: str) -> None:
    """DQ-006：金额/重量非负，违者隔离（03 §9 "失败动作=隔离"）。"""

    for column in ("fee_amount_fen", "weight_kg", "overload_kg", "transaction_count"):
        value = row.get(column)
        if value is not None and value < 0:
            raise C.SilverError(
                "DQ-006",
                f"{column} 为负（{value}）",
                {"event_id": event_id, "column": column, "value": value},
            )


def _derive(row: dict[str, Any], record: BronzeRecord) -> tuple[str, ...]:
    """跨列派生：需要同时看 payload 与信封时间的列在这里算，不在提取器里算。

    提取器只拿得到 `payload`，而下面这些列的右操作数是**信封的业务时间**
    （`event_time`），放进提取器会让 12 个来源各抄一遍 `record.event_time`。

    目前两列：

    - `dwd_incident.handle_seconds`：`resolved_time - event_time`。
      起点用**发现时间**（09 §10 待确认项的默认值），与 Gold 侧默认口径一致；
      两者不一致时"处置时长"会整体偏移一个"接报延迟"，而且没人能从结果看出来。
      解除早于发现属于源数据错误：不写负数（会让平均值变小），留空 + `TIME_INVALID`。
    - `dwd_vehicle_trajectory.trajectory_id`：取 `source_key`。
      ADR-017 要求湖仓主键用 `trajectoryId`，`cid` 依赖首点到达顺序不可重建
      （`silver/__init__.py` 第 5 条）。本表当前无 Bronze 来源（Flink 写入），
      这条规则是给未来生产者定的，写在代码里比写在文档里更难绕过。
    """

    extra: list[str] = []
    resolved = row.get("resolved_time")
    event_time = row.get("event_time")
    if resolved is not None and event_time is not None:
        seconds = int((resolved - event_time).total_seconds())
        if seconds < 0:
            extra.append(C.TIME_INVALID)
        else:
            row["handle_seconds"] = seconds

    if "trajectory_id" in row and not row.get("trajectory_id"):
        row["trajectory_id"] = record.source_key or None

    return tuple(extra)


# ---------------------------------------------------------------------------
# 对外入口
# ---------------------------------------------------------------------------


def standardize(
    record: BronzeRecord,
    source: SourceDef,
    *,
    tokenizer: PlateTokenizer | None = None,
    dim_row: Mapping[str, Any] | None = None,
    dim_version: datetime | None = None,
    dim_resolved: bool | None = None,
) -> dict[str, Any]:
    """一条 Bronze 记录 → 一条 Silver 行（列名与 `tables` 定义逐字一致）。

    `dim_row` 是维度解析命中的那一版（SCD2 行）。payload 里缺 `org_code` /
    经纬度时用它补；都取不到就留空并打 `DIM_MISS`——**不猜**。
    """

    spec = target_table(source)

    if not record.event_id:
        raise C.SilverError("DQ-001", "event_id 为空")
    if not record.source_key:
        raise C.SilverError("DQ-001", "source_key 为空")
    if record.event_time is None:
        # 见模块 docstring：置空会破坏分区语义，所以拒收并计数
        raise C.SilverError(
            "DQ-002", "event_time 无法解析", {"event_id": record.event_id}
        )

    row: dict[str, Any] = {name: None for name in spec.column_names}
    row.update(
        {
            "event_id": record.event_id,
            "event_type": source.event_type,
            "source_system": source.source_system,
            "source_event_type": source.source_event_type,
            "source_key": record.source_key,
            "source_version": record.source_version,
            "operation": record.operation or None,
            "event_time": record.event_time,
            "business_date": record.business_date or _business_date(record, source),
            "ingest_time": record.ingest_time or record.event_time,
            "schema_version": record.schema_version,
            "raw_ref": record.raw_ref,
            "is_current": True,
            "is_deleted": record.tombstone,
            "algorithm_version": C.ALGORITHM_VERSION,
        }
    )
    row["load_date"] = row["business_date"]

    # --- 墓碑：DELETE 不带 payload，只写"这行被删了" ---
    if record.tombstone:
        row["quality_flags"] = []
        return row

    plate_key, plate_masked, plate_color = _plate(record, source, tokenizer)
    row["plate_key"] = plate_key
    row["plate_masked"] = plate_masked
    row["plate_color_code"] = plate_color

    extractor = _EXTRACTORS.get(source.key)
    if extractor is None:  # pragma: no cover - 与 SOURCE_TABLE 同源，注册表先报错
        raise C.SilverError("REGISTRY", f"来源 {source.key} 没有字段映射")
    row.update(extractor(record.payload, source))

    # --- 坐标：公共列 + 定位表的 lon/lat 同值 ---
    coords, coord_declared = _coords(record.payload)
    coord_ok = coords is not None
    if coords is not None:
        row["longitude"] = C.to_decimal(coords[0], scale=6)
        row["latitude"] = C.to_decimal(coords[1], scale=6)

    # --- 机构：payload 是主来源，维度是补充（列注释：payload 与维度都取不到才为空）---
    # 只靠维度补会把"源里明明写了机构、维度还没接"的行算成无机构，
    # Gold 的机构维度就会大面积落 UNKNOWN。
    if row.get("org_code") is None:
        row["org_code"] = C.text_of(C.first(record.payload, *_ORG_KEYS))

    # --- 维度补全：payload 优先，其次维度版本，最后留空 ---
    dim_miss = False
    if dim_row is not None:
        for column in ("org_code", "longitude", "latitude"):
            if row.get(column) is None and dim_row.get(column) is not None:
                row[column] = dim_row[column]
    if dim_resolved is False:
        dim_miss = True
    if source.facility_type and not row.get("facility_id"):
        row["facility_id"] = C.UNKNOWN
        dim_miss = True
    if row.get("facility_id") == C.UNKNOWN:
        dim_miss = True
    row["dimension_version"] = dim_version

    extra_flags = _derive(row, record)

    flags = _apply_quality_flags(
        record,
        source,
        row,
        coord_declared=coord_declared,
        coord_ok=coord_ok,
        dim_miss=dim_miss,
        extra=extra_flags,
    )
    row["quality_flags"] = flags.as_list()

    _reject_negative(row, event_id=record.event_id)
    # 提取器可能产出表结构外的键（例如定位来源带的 road_code/section_code，
    # 而 `dwd_vehicle_location` 按 03 §4.3 没有这两列）。裁到表结构内，
    # 让"行的键集合 == 表的列集合"成为可断言的不变量：否则下游拿到一堆
    # 表里不存在的键，写 Iceberg 时被静默丢弃，读回来又"少字段"，很难归因。
    return {name: row.get(name) for name in spec.column_names}


def _business_date(record: BronzeRecord, source: SourceDef) -> date:
    """Bronze 没给业务日时按来源时区补算（与 Bronze 同一口径，不另立标准）。"""

    assert record.event_time is not None
    return C.business_date_of(record.event_time, source.timezone)


class Standardizer:
    """把"注册表 + 车牌令牌器 + 维度快照"粘起来，供 pipeline 批量使用。

    维度快照**一次性加载**：每行都去扫一遍维度表会让 5 万条/s 变成 500 条/s，
    而维度规模在千级，一天一次快照足够。
    """

    def __init__(
        self,
        *,
        registry: Registry | None = None,
        tokenizer: PlateTokenizer | None = None,
        dimensions: Mapping[str, Any] | None = None,
    ) -> None:
        self.registry = registry or load_registry()
        self.tokenizer = tokenizer
        self.dimensions = dict(dimensions or {})

    def source(self, record: BronzeRecord) -> SourceDef:
        found = self.registry.get(record.source_system, record.source_event_type)
        if found is None:
            raise C.SilverError(
                "REGISTRY",
                f"未注册的来源 {record.source_id}",
                {"event_id": record.event_id},
            )
        return found

    def _dim_match(self, source: SourceDef, row_facility: str | None, event_time: datetime):
        from .dims import DIMS, FACILITY_DIM, DimensionStore

        dim = FACILITY_DIM.get(source.facility_type)
        if dim is None or dim not in self.dimensions or not row_facility:
            return None, None, None
        key_column = DIMS[dim].business_key
        match = DimensionStore.resolve(self.dimensions, dim, row_facility, event_time)
        if not match.matched:
            return None, None, False
        return match.row, match.version, True

    def build(self, record: BronzeRecord) -> tuple[str, dict[str, Any]]:
        """→ `(表名, 行)`。异常即"拒收"，由调用方计数并记录原因。"""

        source = self.source(record)
        spec = target_table(source)

        # 先用提取器算出设施键，才能查维度；再整体标准化一次（提取器是纯函数，
        # 跑两次的代价远小于把"半行"传来传去的复杂度）。
        preview = _EXTRACTORS[source.key](record.payload, source) if not record.tombstone else {}
        dim_row, dim_version, resolved = self._dim_match(
            source, preview.get("facility_id"), record.event_time or datetime.min
        )
        row = standardize(
            record,
            source,
            tokenizer=self.tokenizer,
            dim_row=dim_row,
            dim_version=dim_version,
            dim_resolved=resolved,
        )
        return spec.name, row


__all__ = [
    "BronzeRecord",
    "MEDIA_KEYS",
    "Standardizer",
    "standardize",
    "target_table",
]
