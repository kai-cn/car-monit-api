"""Silver 测试的共享夹具与行构造器（**不含用例**，只被 `test_silver_*.py` 引用）。

为什么单独一个模块：`conftest.py` 是三条并行线的共享文件，本线不写别人的文件；
Gold 线已经有 `test_gold_support.py`，Silver 线照同样的方式隔离自己的夹具。

为什么不复用 `conftest.base_event`：那是 **Bronze 信封**（契约层，含 payloadHash），
本线要的是 **Bronze 行**（落表后的 26 列，含 `payload` 明文与 `ingest_id`）。
两者差一层"信封 → 行"的转换，混用会让测试看起来在测契约，实际在测映射。
"""

from __future__ import annotations

from datetime import date, datetime, timedelta
from typing import Any, Iterable, Mapping, Sequence

import pytest
from pyiceberg.catalog import Catalog
from pyiceberg.catalog.sql import SqlCatalog

from lakehouse.registry import Registry, load_registry
from lakehouse.silver.standardize import BronzeRecord, Standardizer, standardize

# 业务日 2026-12-11（Asia/Shanghai）；UTC 起点是前一天 16:00Z。
DAY = date(2026, 12, 11)
DAY_START = datetime(2026, 12, 10, 16, 0, 0)
NOW = datetime(2026, 12, 11, 1, 0, 0)


def at(minutes: int = 0, *, days: int = 0) -> datetime:
    return DAY_START + timedelta(days=days, minutes=minutes)


class FakeTokenizer:
    """确定性令牌器：不引 HMAC 密钥，只验"车牌有没有被 token 化"。

    真令牌器的行为由 `test_jcs_parity` / `crypto` 自己的用例守着；这里关心的是
    Silver 有没有把**规范化后的车牌**交给它（而不是带颜色后缀的原始值）。
    """

    def __init__(self) -> None:
        self.seen: list[str] = []

    def token(self, plate: str | None) -> str | None:
        if not plate:
            return None
        self.seen.append(plate)
        return f"v1:{plate}"


def bronze_row(
    *,
    event_id: str,
    source_system: str,
    source_event_type: str,
    payload: Mapping[str, Any] | None = None,
    source_key: str | None = None,
    source_version: str | None = "1",
    operation: str = "INSERT",
    minutes: int = 0,
    days: int = 0,
    business_date: date | None = None,
    plate_token: str | None = None,
    is_duplicate: bool = False,
    **over: Any,
) -> dict[str, Any]:
    """构造一条 Bronze 行（列名与 `schema.COLUMNS` 对齐）。"""

    ts = at(minutes, days=days)
    row: dict[str, Any] = {
        "ingest_id": f"traffic.raw.v1:0:{abs(hash((event_id, minutes))) % 100000}",
        "event_id": event_id,
        "source_system": source_system,
        "source_event_type": source_event_type,
        "source_key": source_key or event_id,
        "source_version": source_version,
        "operation": operation,
        "event_time": ts,
        "ingest_time": ts,
        "business_date": business_date or DAY,
        "schema_version": 1,
        "raw_ref": f"bronze://traffic.raw.v1/0/{minutes}",
        "plate_token": plate_token,
        "payload": dict(payload or {}),
        "tombstone": operation == "DELETE",
        "is_duplicate": is_duplicate,
    }
    row.update(over)
    return row


# ---------------------------------------------------------------------------
# 12 个来源的最小 payload（字段名按 03 附录 A 的源列名，不是我们的列名）
# ---------------------------------------------------------------------------

PAYLOADS: dict[str, dict[str, Any]] = {
    "HUAWEI_IOTDA.GantryCapture": {
        "gantrycode": "G001",
        "laneid": "L1",
        "platenumber": "赣B21E85",
        "maindirection": "0",
        "cartypecode": "9",
        "speed": "88.5",
        "plateconfidence": "95",
        "snappicturepath": "/pic/2026/12/11/a.jpg",
        "orgcode": "ORG01",
        "longitude": "115.912345",
        "latitude": "28.682345",
        "roadcode": "R1",
        "sectioncode": "S1",
    },
    "HUAWEI_IOTDA.StationCapture": {
        "stationcode": "ST01",
        "laneid": "L2",
        "platenumber": "赣A12345",
        "cardirectioncode": "0",
        "cartypecode": "1",
        "snappicturepath": "/pic/b.jpg",
        "orgcode": "ORG01",
    },
    "HUAWEI_IOTDA.ProvCapture": {
        "boundarycode": "B01",
        "gantrycode": "G900",
        "platenumber": "赣C66666",
        "direction": "1",
        "headcapturetime": "2026-12-11 09:30:00",
        "snappicturepath": "/pic/c.jpg",
        "orgcode": "ORG02",
    },
    "HUAWEI_IOTDA.ServiceAreaCapture": {
        "serviceareacode": "SA01",
        "lanetype": "1",
        "inoutflag": "0",
        "plateNo": "赣D88888",
        "entime": "2026-12-11 08:00:00",
        "extime": "2026-12-11 08:20:00",
        "platepicurl": "/pic/d.jpg",
        "orgcode": "ORG03",
    },
    "HUAWEI_IOTDA.BorderWeighingCapture": {
        "weighpointcode": "W01",
        "axlenum": "6",
        "vehicleweight": "48000",
        "overweight": "2000",
        "plateNo": "赣E33333",
        "direction": "0",
        "checkTime": "2026-12-11 10:00:00",
        "weighingimagesarry": "/pic/e.jpg",
        "orgcode": "ORG02",
    },
    "HUAWEI_IOTDA.FeeRecord": {
        "entrystationid": "ST01",
        "exitstationid": "ST02",
        "gantryid": "G500",
        "fee": "19.99",
        "transtype": "NORMAL",
        "vehicleclass": "1",
        "vehicleplate": "赣B21E85_1",
        "transtime": "2026-12-11 11:00:00",
        "orgcode": "ORG01",
    },
    "HUAWEI_IOTDA.FeeStationEnter": {
        "entrystationid": "ST01",
        "entolllaneid": "L3",
        "identifyvehicleid": "赣A12345",
        "entime": "2026-12-11 07:00:00",
        "vehicleclass": "1",
        "orgcode": "ORG01",
    },
    "HUAWEI_IOTDA.FeeStationExit": {
        "exitstationid": "ST02",
        "extolllaneid": "L4",
        "envehicleid": "赣A12345",
        "extime": "2026-12-11 07:40:00",
        "fee": "35.5",
        "orgcode": "ORG02",
    },
    "GPS_PLATFORM.VehicleLocation": {
        "deviceid": "DEV-GPS-1",
        "plate": "赣F55555",
        "lon": "115.9",
        "lat": "28.6",
        "speed": "102",
        "accuracy": "5",
        "heading": "1",
        "roadCode": "R1",
        "sectionCode": "S1",
        "reportTime": "2026-12-11 12:00:00",
        "orgcode": "ORG01",
    },
    "INCIDENT_PLATFORM.TrafficIncident": {
        "incidentid": "INC-1",
        "incidenttype": "ACCIDENT",
        "severity": "HIGH",
        "status": "RESOLVED",
        "sectioncode": "S1",
        "roadcode": "R1",
        "description": "两车追尾",
        "occurTime": "2026-12-11 06:00:00",
        "resolvedtime": "2026-12-11 06:15:00",
        "orgcode": "ORG01",
    },
    "DEVICE_PLATFORM.DeviceStatus": {
        "deviceid": "DEV-1",
        "devicetype": "GANTRY",
        "onlinestatus": "1",
        "status": "1",
        "roadcode": "R1",
        "sectioncode": "S1",
        "eventTime": "2026-12-11 00:01:00",
        "orgcode": "ORG01",
    },
    "ETC_CENTER.TollSettlement": {
        "settlementid": "SET-1",
        "stationid": "ST01",
        "fee": "1234.56",
        "transactioncount": "88",
        "settlementtype": "DAILY",
        "settleDate": "2026-12-11 02:00:00",
        "orgcode": "ORG01",
    },
}

#: 需要车牌 token 的来源（其余来源没有车牌列）
PLATE_SOURCES = {
    "HUAWEI_IOTDA.GantryCapture",
    "HUAWEI_IOTDA.StationCapture",
    "HUAWEI_IOTDA.ProvCapture",
    "HUAWEI_IOTDA.ServiceAreaCapture",
    "HUAWEI_IOTDA.BorderWeighingCapture",
    "HUAWEI_IOTDA.FeeRecord",
    "HUAWEI_IOTDA.FeeStationEnter",
    "HUAWEI_IOTDA.FeeStationExit",
    "GPS_PLATFORM.VehicleLocation",
}


def split_key(key: str) -> tuple[str, str]:
    system, _, event_type = key.partition(".")
    return system, event_type


#: 这些关键字属于 **Bronze 行**，不是 payload 字段。混在一起会让
#: `source_row(..., days=1)` 悄悄变成"payload 里多一个 days 键"，行还是当天那条。
_ROW_KWARGS = frozenset(
    {"days", "business_date", "source_version", "operation", "is_duplicate", "plate_token"}
)


def source_row(key: str, *, minutes: int = 0, event_id: str | None = None, **over: Any) -> dict[str, Any]:
    """按来源 key 造一条 Bronze 行（payload 字段直接当关键字传）。"""

    row_kwargs = {name: over.pop(name) for name in list(over) if name in _ROW_KWARGS}
    system, event_type = split_key(key)
    payload = dict(PAYLOADS[key])
    payload.update(over)
    return bronze_row(
        event_id=event_id or f"{system}:{event_type}:1",
        source_system=system,
        source_event_type=event_type,
        payload=payload,
        minutes=minutes,
        **row_kwargs,
    )


def standardized(key: str, *, tokenizer: Any = None, **kwargs: Any) -> dict[str, Any]:
    """一条 Bronze 行 → 一条 Silver 行（走完整 `standardize` 路径）。"""

    registry = load_registry()
    source = registry.get(*split_key(key))
    assert source is not None, key
    row = source_row(key, **kwargs)
    record = BronzeRecord.from_row(row)
    return standardize(record, source, tokenizer=tokenizer or FakeTokenizer())


# ---------------------------------------------------------------------------
# Catalog 夹具
# ---------------------------------------------------------------------------


@pytest.fixture()
def silver_catalog(tmp_path) -> Catalog:
    """本地 SqlCatalog + 文件仓库：全离线，不需要 MinIO/Kafka。"""

    warehouse = tmp_path / "warehouse"
    warehouse.mkdir(parents=True, exist_ok=True)
    return SqlCatalog(
        "silver_test",
        uri=f"sqlite:///{tmp_path}/catalog.db",
        warehouse=f"file://{warehouse}",
    )


@pytest.fixture()
def registry() -> Registry:
    return load_registry()


@pytest.fixture()
def standardizer(registry) -> Standardizer:
    return Standardizer(registry=registry, tokenizer=FakeTokenizer())


def silver_rows(catalog: Catalog, table: str) -> list[dict[str, Any]]:
    from pyiceberg.exceptions import NoSuchTableError

    try:
        return catalog.load_table(f"lh_silver.{table}").scan().to_arrow().to_pylist()
    except NoSuchTableError:
        return []


def row_of(rows: Sequence[Mapping[str, Any]], **match: Any) -> dict[str, Any]:
    """按字段匹配唯一一行；匹配不到或匹配到多行都直接失败（比索引更抗重构）。"""

    found = [dict(r) for r in rows if all(r.get(k) == v for k, v in match.items())]
    assert len(found) == 1, f"期望唯一匹配 {match}，实际 {len(found)} 行"
    return found[0]


def ids(rows: Iterable[Mapping[str, Any]]) -> set[str]:
    return {str(r.get("event_id")) for r in rows}
