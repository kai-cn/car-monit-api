#!/usr/bin/env python3
"""从代码里的表定义生成 ``deploy/sql/unified-platform/lake/V{2,3}__*.sql``。

为什么要有这个脚本
------------------
迁移文件曾经是"从附录 E 抽三张表当样例"（V1 bronze 1 张、V2 silver 1 张、
V3 gold 1 张），而代码里实际是 **16 张 Silver + 9 张 Gold**。Iceberg 表由
``ensure_silver_tables()`` / ``ensure_gold_tables()`` 在运行时建，迁移文件
退化成文档——新人按迁移建库会少 23 张表，而且**没有任何门禁能发现**。

所以这里把"代码即事实源"落实到迁移文件上：

- 列、类型、注释、分区全部从 ``silver.tables.TABLES`` / ``gold.tables.GOLD_TABLES`` 推；
- ``--check`` 模式只比对不写，CI 用它做漂移门禁（``tests/test_lake_migrations.py``）。

口径
----
生成的是 **Spark SQL**（``USING iceberg``），因为 Flyway 不支持 Iceberg DDL，
湖仓迁移一直靠 ``spark-sql -f`` 执行。列类型映射见 ``SPARK_TYPES``。

用法::

    PYTHONPATH=src python3 scripts/gen_lake_migrations.py          # 重写 V2/V3
    PYTHONPATH=src python3 scripts/gen_lake_migrations.py --check  # 只比对，漂移则 exit 1
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from lakehouse.gold import tables as gold_tables
from lakehouse.silver.tables import TABLES as SILVER_TABLES

ROOT = Path(__file__).resolve().parents[2]
LAKE_DIR = ROOT / "deploy/sql/unified-platform/lake"
V2 = LAKE_DIR / "V2__silver.sql"
V3 = LAKE_DIR / "V3__gold.sql"

#: 代码里的 ``kind`` → Spark SQL 类型。新增 kind 必须在这里显式登记，
#: 否则生成时直接 KeyError——静默 fallback 成 string 会把数字列变成字符串。
SPARK_TYPES: dict[str, str] = {
    "string": "string",
    "long": "bigint",
    "int": "int",
    "double": "double",
    "bool": "boolean",
    "date": "date",
    "timestamp": "timestamp",
    "decimal10_6": "decimal(10,6)",
    "decimal6_2": "decimal(6,2)",
    "flags": "array<string>",
}

HEADER = """-- 湖仓表（Iceberg v2 / Spark SQL）
-- 由 scripts/gen_lake_migrations.py 从 {source} 生成，**请勿手改**。
-- 执行：spark-sql --master yarn -f <file>（Flyway 不支持 USING iceberg）
-- 校验：PYTHONPATH=src python3 scripts/gen_lake_migrations.py --check
"""


def _col(column: object, indent: str = "  ") -> str:
    """一列 DDL：``name type COMMENT '...'``。NOT NULL 只在 required 时加。"""

    name = getattr(column, "name")
    kind = getattr(column, "kind", None)
    if kind is None:  # GoldColumn 用 iceberg_type
        kind = _kind_of_gold(column)
    required = getattr(column, "required", False)
    comment = getattr(column, "comment", "") or ""
    sql_type = SPARK_TYPES[kind]
    null = " NOT NULL" if required else ""
    # 注释里的单引号要转义，否则整条 DDL 语法错
    return f"{indent}{name:<22s} {sql_type:<14s}{null} COMMENT '{comment.replace(chr(39), chr(39) * 2)}'"


def _kind_of_gold(column: object) -> str:
    name = type(getattr(column, "iceberg_type")).__name__
    return {
        "StringType": "string",
        "LongType": "long",
        "DoubleType": "double",
        "BooleanType": "bool",
        "DateType": "date",
        "TimestampType": "timestamp",
    }[name]


def silver_sql() -> str:
    parts = [HEADER.format(source="lakehouse.silver.tables.TABLES")]
    for spec in SILVER_TABLES.values():
        cols = ",\n".join(_col(f) for f in spec.fields)
        parts.append(
            f"\nCREATE TABLE IF NOT EXISTS lake.silver.{spec.name} (\n"
            f"{cols}\n"
            f")\n"
            f"USING iceberg\n"
            f"PARTITIONED BY (days(business_date))\n"
            f"TBLPROPERTIES ('format-version'='2','write.target-file-size-bytes'='268435456');\n"
        )
    return "".join(parts)


def gold_sql() -> str:
    parts = [HEADER.format(source="lakehouse.gold.tables.GOLD_TABLES")]
    for spec in gold_tables.GOLD_TABLES:
        cols = ",\n".join(_col(c) for c in spec.columns)
        parts.append(
            f"\n-- {spec.comment}\n"
            f"CREATE TABLE IF NOT EXISTS lake.gold.{spec.name} (\n"
            f"{cols}\n"
            f")\n"
            f"USING iceberg\n"
            f"PARTITIONED BY (days({spec.partition_source}))\n"
            f"TBLPROPERTIES ('format-version'='2','write.target-file-size-bytes'='268435456');\n"
        )
    return "".join(parts)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="只比对，不写文件")
    args = parser.parse_args(argv)

    wanted = {V2: silver_sql(), V3: gold_sql()}
    if args.check:
        problems = []
        for path, expected in wanted.items():
            actual = path.read_text(encoding="utf-8") if path.exists() else ""
            if actual != expected:
                problems.append(str(path.relative_to(ROOT)))
        if problems:
            print("湖仓迁移与代码定义不一致：" + ", ".join(problems))
            print("修法：PYTHONPATH=src python3 scripts/gen_lake_migrations.py")
            return 1
        print(f"湖仓迁移与代码一致（silver {len(SILVER_TABLES)} 张 / gold {len(gold_tables.GOLD_TABLES)} 张）")
        return 0

    for path, text in wanted.items():
        path.write_text(text, encoding="utf-8")
        print(f"写入 {path.relative_to(ROOT)}（{text.count('CREATE TABLE')} 张表）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
