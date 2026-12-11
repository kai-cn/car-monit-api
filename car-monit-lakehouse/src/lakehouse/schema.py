"""Bronze 表定义 —— 与 `docs/unified-platform/appendix/E-核心DDL.sql` 一一对应。

这里刻意把列顺序、类型、可空性写成常量表，测试会拿它和 DDL 逐列比对
（`tests/test_schema_contract.py`）。改这里不改 DDL 会红，反之亦然。

字段 ID 已冻结：Iceberg 用 ID 追踪列，删列后 ID 不得复用，只能新增。
"""

from __future__ import annotations

from dataclasses import dataclass
from functools import lru_cache
from typing import Any, Iterable

import pyarrow as pa
from pyiceberg.catalog import Catalog
from pyiceberg.exceptions import NoSuchTableError, NamespaceAlreadyExistsError
from pyiceberg.io.pyarrow import schema_to_pyarrow
from pyiceberg.partitioning import PartitionField, PartitionSpec
from pyiceberg.schema import Schema
from pyiceberg.table import Table
from pyiceberg.transforms import DayTransform
from pyiceberg.types import (
    BinaryType,
    BooleanType,
    DateType,
    IcebergType,
    IntegerType,
    LongType,
    NestedField,
    StringType,
    TimestampType,
)

from .config import Config


@dataclass(frozen=True)
class Column:
    field_id: int
    name: str
    iceberg_type: IcebergType
    required: bool
    comment: str


def _c(fid: int, name: str, typ: IcebergType, required: bool, comment: str) -> Column:
    return Column(fid, name, typ, required, comment)


# 顺序与 DDL 完全一致，便于人工对照
COLUMNS: tuple[Column, ...] = (
    _c(1, "ingest_id", StringType(), True, "ULID，物理主键，Archive 生成"),
    _c(2, "event_id", StringType(), True, "来源幂等键"),
    _c(3, "source_key", StringType(), True, "来源主键"),
    _c(4, "source_version", StringType(), False, "来源版本/LSN/Outbox ID，可空"),
    _c(5, "version_quality", StringType(), True, "ORDERED | SOURCE_VERSION_UNKNOWN"),
    _c(6, "operation", StringType(), True, "INSERT/UPDATE/DELETE/SNAPSHOT/REPAIR"),
    _c(7, "dedupe_key", StringType(), True, "event_id|source_version|operation 等三种规则"),
    _c(8, "payload_hash", StringType(), True, "JCS 五字段 SHA-256"),
    _c(9, "is_duplicate", BooleanType(), True, "逻辑重复标记"),
    _c(10, "duplicate_of", StringType(), False, "首个 ingest_id"),
    _c(11, "source_system", StringType(), True, "来源系统（注册表值）"),
    _c(12, "source_event_type", StringType(), True, "来源事件类型（注册表值）"),
    _c(13, "event_time", TimestampType(), True, "业务时间（UTC）"),
    _c(14, "ingest_time", TimestampType(), True, "平台接收时间（UTC）"),
    _c(15, "business_date", DateType(), True, "Asia/Shanghai 业务日"),
    _c(16, "kafka_topic", StringType(), True, "来源主题"),
    _c(17, "kafka_partition", IntegerType(), True, "来源分区"),
    _c(18, "kafka_offset", LongType(), True, "来源位点"),
    _c(19, "raw_ref", StringType(), True, "bronze://topic/partition/offset"),
    _c(20, "schema_version", IntegerType(), True, "信封主版本"),
    _c(21, "payload_cipher", BinaryType(), False, "加密原始 payload"),
    _c(22, "plate_token", StringType(), False, "HMAC token，仅湖仓"),
    _c(23, "plate_raw_cipher", BinaryType(), False, "明文车牌密文，受限，可空"),
    _c(24, "tombstone", BooleanType(), True, "DELETE 墓碑"),
    _c(25, "archive_source", StringType(), True, "KAFKA | REPAIR"),
    _c(26, "ingested_at", TimestampType(), True, "写入时间（UTC）"),
)

COLUMN_NAMES: tuple[str, ...] = tuple(c.name for c in COLUMNS)
PARTITION_SOURCE = "event_time"
PARTITION_FIELD_ID = 1000
PARTITION_NAME = "event_time_day"


def bronze_schema() -> Schema:
    return Schema(
        *(
            NestedField(
                field_id=c.field_id,
                name=c.name,
                field_type=c.iceberg_type,
                required=c.required,
                doc=c.comment,
            )
            for c in COLUMNS
        )
    )


def partition_spec() -> PartitionSpec:
    return PartitionSpec(
        PartitionField(
            source_id=_field_id(PARTITION_SOURCE),
            field_id=PARTITION_FIELD_ID,
            transform=DayTransform(),
            name=PARTITION_NAME,
        )
    )


def _field_id(name: str) -> int:
    for c in COLUMNS:
        if c.name == name:
            return c.field_id
    raise KeyError(name)


def table_properties(target_file_size_bytes: int = 268435456) -> dict[str, str]:
    """与 DDL TBLPROPERTIES 一致，另加几条运维必需项。"""

    return {
        "format-version": "2",
        "write.parquet.compression-codec": "zstd",
        "write.parquet.compression-level": "3",
        "write.target-file-size-bytes": str(target_file_size_bytes),
        "write.distribution-mode": "hash",
        "write.metadata.delete-after-commit.enabled": "true",
        "write.metadata.previous-versions-max": "20",
        # 快照保留：Bronze 30 天（02 §11）
        "history.expire.max-snapshot-age-ms": str(30 * 24 * 3600 * 1000),
        "history.expire.min-snapshots-to-keep": "5",
        "comment": "RawEvent 归档层：append-only，自 bronze_start_at 起为历史权威",
    }


@lru_cache(maxsize=1)
def arrow_schema() -> pa.Schema:
    return schema_to_pyarrow(bronze_schema())


def ensure_table(
    catalog: Catalog,
    cfg: Config,
    *,
    allow_evolution: bool = True,
) -> Table:
    """建表或校验既有表；只允许"加可空列"这一种演进。"""

    try:
        catalog.create_namespace_if_not_exists(cfg.namespace)
    except NamespaceAlreadyExistsError:  # 并发建表时的竞态，忽略
        pass

    try:
        table = catalog.load_table(cfg.identifier)
    except NoSuchTableError:
        table = catalog.create_table(
            identifier=cfg.identifier,
            schema=bronze_schema(),
            partition_spec=partition_spec(),
            properties=table_properties(cfg.writer.target_file_size_bytes),
        )
        return table

    problems, missing = _diff_schema(table.schema(), bronze_schema())
    if missing and allow_evolution:
        with table.update_schema() as update:
            for column in missing:
                update.add_column(
                    path=column.name,
                    field_type=column.iceberg_type,
                    doc=column.comment,
                    required=False,
                )
        table = catalog.load_table(cfg.identifier)
        problems, missing = _diff_schema(table.schema(), bronze_schema())
    if problems:
        raise RuntimeError(
            "Bronze 表结构与代码不一致，拒绝写入：\n  - " + "\n  - ".join(problems)
        )
    if missing:
        raise RuntimeError(
            "Bronze 表缺少列且未开启演进："
            + ", ".join(c.name for c in missing)
        )
    return table


def _diff_schema(actual: Schema, expected: Schema) -> tuple[list[str], list[Column]]:
    problems: list[str] = []
    actual_fields = {f.name: f for f in actual.fields}
    expected_fields = {f.name: f for f in expected.fields}

    for name, want in expected_fields.items():
        got = actual_fields.get(name)
        if got is None:
            continue  # 由调用方决定是否演进
        if got.field_type != want.field_type:
            problems.append(
                f"{name} 类型不一致：表={got.field_type} 代码={want.field_type}"
            )
        if want.required and not got.required:
            problems.append(f"{name} 代码要求非空，表里是可空")
    for name in actual_fields:
        if name not in expected_fields:
            problems.append(f"表里存在代码未定义的列 {name}（需人工确认，不自动删列）")

    missing = [
        c
        for c in COLUMNS
        if c.name not in actual_fields
    ]
    return problems, missing


def rows_to_arrow(rows: Iterable[dict[str, Any]]) -> pa.Table:
    """按表结构建 arrow，并强制 cast 到 Iceberg 的精确类型（含非空标记）。

    PyIceberg 对 required 字段要求 arrow 侧 non-nullable，直接 `pa.table()` 会得到
    nullable，必须 cast 一次，否则 append 报 schema mismatch。
    """

    rows = list(rows)
    if not rows:
        return arrow_schema().empty_table()
    data: dict[str, list[Any]] = {name: [] for name in COLUMN_NAMES}
    for row in rows:
        for name in COLUMN_NAMES:
            data[name].append(row.get(name))
    table = pa.table({name: pa.array(values) for name, values in data.items()})
    # 缺列补齐（arrow 会按名字对齐，多余列丢弃）
    missing = [f.name for f in arrow_schema() if f.name not in table.column_names]
    for name in missing:
        table = table.append_column(name, pa.nulls(len(rows), arrow_schema().field(name).type))
    table = table.select(list(COLUMN_NAMES))
    return table.cast(arrow_schema())


def describe() -> list[dict[str, Any]]:
    return [
        {
            "fieldId": c.field_id,
            "name": c.name,
            "type": str(c.iceberg_type),
            "required": c.required,
            "comment": c.comment,
        }
        for c in COLUMNS
    ]
