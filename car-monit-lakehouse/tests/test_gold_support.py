"""Gold 测试的共享夹具与行构造器（**不含用例**，只被 test_gold_*.py 引用）。

为什么单独一个模块而不是塞进 ``conftest.py``：``conftest.py`` 是三条并行线的
共享文件（A-契约 / A-湖仓 Silver / A-湖仓 Gold），本线不写别人的文件。
夹具放在本线自己的写域里，Silver 线改 conftest 时不会互相踩。

为什么自己造 Silver 行而不 import ``lakehouse.silver``：C 线（Gold）与 B 线
（Silver）的耦合点是 **Iceberg 表名 + 列名**，不是 Python 模块
（``parallel-dev/00-本轮分工.md`` §3）。测试里 import B 线模块，B 线一次重构
就会让 Gold 的测试红掉，而 Gold 其实没坏——那是假信号。这里按
``gold/tables.py`` 的镜像契约造行，漂移由 ``test_gold_tables`` 的契约比对守着。
"""

from __future__ import annotations

from datetime import date, datetime, timedelta
from typing import Any, Iterable, Mapping

import pyarrow as pa
import pytest
from pyiceberg.catalog import Catalog
from pyiceberg.catalog.sql import SqlCatalog
from pyiceberg.io.pyarrow import schema_to_pyarrow
from pyiceberg.schema import Schema
from pyiceberg.types import (
    BooleanType,
    DateType,
    DoubleType,
    ListType,
    LongType,
    NestedField,
    StringType,
    TimestampType,
)

from lakehouse.gold import compute

# 业务日 2026-12-11（Asia/Shanghai）；对应 UTC 起点是前一天 16:00Z。
DAY = date(2026, 12, 11)
DAY_START = datetime(2026, 12, 10, 16, 0, 0)
NOW = datetime(2026, 12, 11, 1, 0, 0)

T0 = DAY_START


def at(minutes: int = 0, *, days: int = 0) -> datetime:
    return DAY_START + timedelta(days=days, minutes=minutes)


def _base(event_id: str, ts: datetime, **overrides: Any) -> dict[str, Any]:
    row: dict[str, Any] = {
        "event_id": event_id,
        "event_type": "TEST_EVENT",
        "source_system": "TEST",
        "source_event_type": "TestEvent",
        "source_key": event_id,
        "source_version": "1",
        "operation": "INSERT",
        "event_time": ts,
        "business_date": compute.shanghai_date(ts),
        "ingest_time": ts,
        "plate_key": "plate-1",
        "plate_masked": "赣A***45",
        "plate_color_code": 1,
        "facility_id": None,
        "facility_code": None,
        "org_code": "ORG01",
        "longitude": None,
        "latitude": None,
        "quality_flags": [],
        "dimension_version": None,
        "schema_version": 1,
        "raw_ref": None,
        "is_current": True,
        "is_deleted": False,
        "algorithm_version": "silver-v1",
        "load_date": compute.shanghai_date(ts),
    }
    row.update(overrides)
    return row


# ---------------------------------------------------------------------------
# 逐表行构造
# ---------------------------------------------------------------------------


def gantry(event_id: str, minutes: int, **over) -> dict[str, Any]:
    over.setdefault("gantry_id", "G1")
    over.setdefault("travel_direction", "UP")
    over.setdefault("vehicle_type_code", "CAR")
    over.setdefault("section_code", "S1")
    over.setdefault("passage_direction", "NONE")
    return _base(event_id, at(minutes), **over)


def station(event_id: str, minutes: int, **over) -> dict[str, Any]:
    over.setdefault("station_id", "ST1")
    over.setdefault("passage_direction", "ENTRY")
    over.setdefault("vehicle_type_code", "CAR")
    return _base(event_id, at(minutes), **over)


def boundary(event_id: str, minutes: int, **over) -> dict[str, Any]:
    over.setdefault("boundary_id", "B1")
    over.setdefault("passage_direction", "ENTRY")
    return _base(event_id, at(minutes), **over)


def weigh(event_id: str, minutes: int, weight_kg: int, **over) -> dict[str, Any]:
    over.setdefault("weigh_point_id", "W1")
    return _base(event_id, at(minutes), weight_kg=weight_kg, **over)


def service_area(event_id: str, minutes: int, **over) -> dict[str, Any]:
    over.setdefault("service_area_id", "SA1")
    over.setdefault("passage_direction", "ENTRY")
    over.setdefault("stay_seconds", 600)
    return _base(event_id, at(minutes), **over)


def service_area_revenue(event_id: str, minutes: int, revenue_fen: int, **over) -> dict[str, Any]:
    """营收是**日粒度事实表**的行，不是抓拍行的属性（ADR-068）。

    以前这条数据挂在 `dwd_service_area_capture` 上，同一天有 3 条抓拍就会
    把 500 万分算成 1500 万分。这里按独立表造行，Gold 只按
    `service_area_id` 求和。
    """

    over.setdefault("service_area_id", "SA1")
    over.setdefault("revenue_type", "CASH")
    return _base(event_id, at(minutes), revenue_fen=revenue_fen, **over)


def toll(
    event_id: str,
    minutes: int,
    fee_fen: int,
    *,
    days: int = 0,
    station_id: str = "ST1",
    org: str = "ORG01",
    txn_type: str = "NORMAL",
    vtype: str = "CAR",
) -> dict[str, Any]:
    return _base(
        event_id,
        at(minutes, days=days),
        exit_station_id=station_id,
        entry_station_id="ST0",
        fee_amount_fen=fee_fen,
        transaction_type=txn_type,
        vehicle_type_code=vtype,
        org_code=org,
    )


def equipment(event_id: str, minutes: int, **over) -> dict[str, Any]:
    over.setdefault("device_id", "DEV1")
    over.setdefault("device_type", "GANTRY")
    over.setdefault("online_minutes", 1440)
    over.setdefault("expected_minutes", 1440)
    over.setdefault("actual_samples", 288)
    over.setdefault("expected_samples", 288)
    return _base(event_id, at(minutes), **over)


def incident(event_id: str, minutes: int, **over) -> dict[str, Any]:
    over.setdefault("incident_id", event_id)
    over.setdefault("incident_type", "TYPE_A")
    over.setdefault("section_code", "S1")
    over.setdefault("handle_seconds", 600)
    over.setdefault("status", "CLOSED")
    return _base(event_id, at(minutes), **over)


def trajectory(event_id: str, minutes: int, **over) -> dict[str, Any]:
    over.setdefault("trajectory_id", event_id)
    over.setdefault("completion_status", "COMPLETE")
    over.setdefault("vehicle_type_code", "CAR")
    over.setdefault("org_code", "ORG01")
    return _base(event_id, at(minutes), **over)


# ---------------------------------------------------------------------------
# 覆盖 9 个主题的完整输入
# ---------------------------------------------------------------------------


def full_rows() -> dict[str, list[dict[str, Any]]]:
    """9 个主题都有产出的输入。

    金额刻意取整数百万分，便于手算断言（``toll.summary.received_fee`` =
    7,000,000 分 = 7 万元）；时间刻意跨 5 分钟窗口与小时窗口，
    用来验"窗口左闭右开"与"跨粒度不混算"。
    """

    return {
        "dwd_gantry_capture": [
            gantry("g1", 1),
            gantry("g2", 2, vehicle_type_code="TRUCK"),
            gantry("g3", 3, travel_direction="DOWN", vehicle_type_code="BUS"),
            gantry("g4", 6),
            gantry("g5", 65, gantry_id="G2", section_code="S2"),
        ],
        "dwd_station_capture": [
            station("s1", 1, passage_direction="ENTRY"),
            station("s2", 2, passage_direction="EXIT", vehicle_type_code="TRUCK"),
        ],
        "dwd_boundary_capture": [
            boundary("b1", 10, plate_key="p1"),
            boundary("b2", 20, passage_direction="EXIT", plate_key="p2"),
            boundary("b3", 30, plate_key="p1"),
        ],
        "dwd_weigh_event": [
            weigh("w1", 15, 12_000),
            weigh("w2", 25, 8_000),
        ],
        "dwd_service_area_capture": [
            service_area("sa1", 5, plate_key="p1", stay_seconds=600),
            service_area("sa2", 20, passage_direction="EXIT", plate_key="p2", stay_seconds=900),
            service_area("sa3", 40, plate_key="p3", stay_seconds=300),
        ],
        # 营收独立成表：抓拍行不带金额，否则同一天的营收被过车次数放大
        "dwd_service_area_revenue": [
            service_area_revenue("rv1", 5, 5_000_000),
        ],
        "dwd_toll_transaction": [
            toll("t1", 5, 1_000_000, vtype="CAR"),
            toll("t2", 10, 2_000_000, vtype="TRUCK"),
            toll("t3", 20, 500_000, txn_type="REVERSAL", vtype="CAR"),
            toll("t4", 65, 4_000_000, station_id="ST2", org="ORG02", vtype="BUS"),
            # 环比基期：前一日（上海 2026-12-10 18:00）
            toll("t5", 0, 3_500_000, days=-1),
            # 同比基期：去年同月同日（1 日窗口，落在基期窗口内即可）
            toll("t6", 30, 1_400_000, days=-365),
            # 本月累计与本年累计的额外样本
            toll("t7", 0, 1_000_000, days=-6),
            toll("t8", 0, 8_500_000, days=-340),
        ],
        "dwd_device_availability": [
            equipment("d1", 5),
            equipment("d2", 6, device_id="DEV2", device_type="CAMERA", online_minutes=720),
        ],
        "dwd_incident": [
            incident("i1", 5, handle_seconds=600),
            incident("i2", 10, handle_seconds=1200),
            incident("i3", 20, incident_id="i3", incident_type="TYPE_B", section_code="S2", handle_seconds=300),
        ],
        "dwd_vehicle_trajectory": [
            trajectory("tr1", 5, plate_key="p1"),
            trajectory("tr2", 10, plate_key="p2"),
            trajectory("tr3", 20, plate_key="p1", completion_status="OPEN"),
        ],
    }


# ---------------------------------------------------------------------------
# Catalog 夹具
# ---------------------------------------------------------------------------


@pytest.fixture()
def gold_catalog(tmp_path) -> Catalog:
    """本地 SqlCatalog + 文件仓库：全部离线，不依赖 MinIO/Kafka。"""

    warehouse = tmp_path / "warehouse"
    warehouse.mkdir(parents=True, exist_ok=True)
    return SqlCatalog(
        "gold_test",
        uri=f"sqlite:///{tmp_path}/catalog.db",
        warehouse=f"file://{warehouse}",
    )


_SILVER_TYPES: dict[str, Any] = {
    "string": lambda _fid: StringType(),
    "long": lambda _fid: LongType(),
    "double": lambda _fid: DoubleType(),
    "date": lambda _fid: DateType(),
    "timestamp": lambda _fid: TimestampType(),
    "bool": lambda _fid: BooleanType(),
    # quality_flags 是 array<string>：空数组若按 Python list 推断会变成 list<null>，
    # 再 cast 到字符串列会抛 ArrowNotImplementedError。类型必须显式给。
    # element_id 与列 field_id 分属两个 id 空间，用 1000+ 偏移避免撞号。
    "strings": lambda fid: ListType(element_id=1000 + fid, element=StringType(), element_required=False),
}


def make_silver_table(
    catalog: Catalog,
    name: str,
    rows: Iterable[Mapping[str, Any]],
    *,
    columns: Mapping[str, str] | None = None,
) -> Any:
    """按行键推断列，在 ``lh_silver`` 下建一张最小 Iceberg 表并写入。

    只用于验证 Gold 的**读取路径**（分区谓词、缺列判定）。列类型按
    ``gold/tables.py`` 的镜像契约给，不用 B 线的 Python 定义——
    C 线不 import B 线模块。
    """

    materialised = [dict(r) for r in rows]
    if columns is None:
        columns = {}
        for row in materialised:
            for key, value in row.items():
                if key in columns:
                    continue
                if isinstance(value, (list, tuple)):
                    columns[key] = "strings"
                elif isinstance(value, bool):
                    columns[key] = "bool"
                elif isinstance(value, int):
                    columns[key] = "long"
                elif isinstance(value, float):
                    columns[key] = "double"
                elif isinstance(value, datetime):
                    columns[key] = "timestamp"
                elif isinstance(value, date):
                    columns[key] = "date"
                else:
                    columns[key] = "string"
        # 空表时也要有 Gold 读取所需的最小列
        for key in ("event_id", "event_time", "business_date", "plate_key", "org_code"):
            columns.setdefault(key, "timestamp" if key == "event_time" else "string")
        columns["business_date"] = "date"
        columns["event_time"] = "timestamp"

    schema = Schema(
        *(
            NestedField(field_id=i, name=key, field_type=_SILVER_TYPES[kind](i), required=False)
            for i, (key, kind) in enumerate(columns.items(), start=1)
        )
    )
    catalog.create_namespace_if_not_exists("lh_silver")
    table = catalog.create_table(f"lh_silver.{name}", schema=schema)
    if materialised:
        # 按表 schema 逐列构造 Arrow 数组，而不是先 pa.table 再 cast：
        # 空数组会被推断成 list<null>，cast 到 list<string> 直接抛 ArrowNotImplementedError。
        arrow_schema = schema_to_pyarrow(table.schema())
        arrays = {
            key: pa.array([row.get(key) for row in materialised], type=arrow_schema.field(key).type)
            for key in columns
        }
        table.append(pa.table(arrays, schema=arrow_schema))
    return table


def gold_rows(catalog: Catalog, name: str) -> list[dict[str, Any]]:
    """读回 Gold 表（每次都重新 load，避免拿到旧元数据的 Table 对象）。"""

    identifier = name if name.startswith("lh_gold.") else f"lh_gold.{name}"
    return catalog.load_table(identifier).scan().to_arrow().to_pylist()


def by_key(rows: Iterable[Mapping[str, Any]], *dims: str) -> dict[tuple[Any, ...], dict[str, Any]]:
    return {tuple(row.get(d) for d in dims): dict(row) for row in rows}
