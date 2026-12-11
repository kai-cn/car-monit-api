"""代码里的 Bronze 结构必须与附录 E 的 DDL 逐列一致。

这是防"文档改了代码没改"的门禁：DDL 是给引擎执行的，代码是给服务执行的，
两边漂移的后果是线上建表与写入器对不上，且只有到写数据时才报错。
"""

from __future__ import annotations

import re
from pathlib import Path

from pyiceberg.types import (
    BinaryType,
    BooleanType,
    DateType,
    IntegerType,
    LongType,
    StringType,
    TimestampType,
)

from lakehouse import schema

REPO_ROOT = Path(__file__).resolve().parents[2]
DDL_PATH = REPO_ROOT / "docs/unified-platform/appendix/E-核心DDL.sql"

TYPE_MAP = {
    "string": StringType,
    "timestamp": TimestampType,
    "date": DateType,
    "boolean": BooleanType,
    "int": IntegerType,
    "bigint": LongType,
    "binary": BinaryType,
}


def ddl_block() -> str:
    text = DDL_PATH.read_text(encoding="utf-8")
    start = text.index("CREATE TABLE IF NOT EXISTS lake.bronze.bronze_raw_event")
    end = text.index(";", start)
    return text[start:end]


def parse_ddl_columns() -> list[tuple[str, str]]:
    columns: list[tuple[str, str]] = []
    for line in ddl_block().splitlines()[1:]:
        stripped = line.strip()
        if not stripped or stripped.startswith("--") or stripped.startswith(")"):
            continue
        match = re.match(r"^([a-z_][a-z0-9_]*)\s+([a-z]+)", stripped)
        if match:
            columns.append((match.group(1), match.group(2)))
    return columns


class TestSchemaContract:
    def test_ddl_exists(self) -> None:
        assert DDL_PATH.exists(), f"缺少 DDL：{DDL_PATH}"

    def test_column_count(self) -> None:
        assert len(parse_ddl_columns()) == 26
        assert len(schema.COLUMNS) == 26

    def test_column_names_and_order_match(self) -> None:
        ddl = [name for name, _ in parse_ddl_columns()]
        code = [c.name for c in schema.COLUMNS]
        assert ddl == code, "列顺序或名称与 DDL 不一致"

    def test_types_match(self) -> None:
        mismatches = []
        for (name, ddl_type), column in zip(parse_ddl_columns(), schema.COLUMNS):
            expected = TYPE_MAP[ddl_type]
            if not isinstance(column.iceberg_type, expected):
                mismatches.append(f"{name}: DDL={ddl_type} 代码={column.iceberg_type}")
        assert mismatches == []

    def test_field_ids_are_unique_and_stable(self) -> None:
        ids = [c.field_id for c in schema.COLUMNS]
        assert ids == list(range(1, 27)), "字段 ID 必须连续且不复用"

    def test_partition_matches_ddl(self) -> None:
        assert "PARTITIONED BY (days(event_time))" in ddl_block()
        spec = schema.partition_spec()
        assert len(spec.fields) == 1
        assert spec.fields[0].name == "event_time_day"
        assert str(spec.fields[0].transform) == "day"

    def test_table_properties_match_ddl(self) -> None:
        block = ddl_block()
        assert "'format-version' = '2'" in block
        assert "'write.parquet.compression-codec' = 'zstd'" in block
        assert "'write.target-file-size-bytes' = '268435456'" in block

        props = schema.table_properties(268435456)
        assert props["format-version"] == "2"
        assert props["write.parquet.compression-codec"] == "zstd"
        assert props["write.target-file-size-bytes"] == "268435456"

    def test_every_ddl_column_has_comment(self) -> None:
        missing = [c.name for c in schema.COLUMNS if not c.comment]
        assert missing == []
