"""迁移文件与代码表定义的一致性门禁。

背景：`deploy/sql/unified-platform/lake/V2__silver.sql` 曾经只有 1 张表，
而代码里有 16 张——按迁移建库会少 23 张表（Silver 15 + Gold 8），
而且**没有任何门禁能发现**，因为 Iceberg 表是运行时由代码建的。

现在 V2/V3 由 `scripts/gen_lake_migrations.py` 从 `TABLES` / `GOLD_TABLES` 派生，
这里断言磁盘上的文件与代码逐字一致。改代码不改迁移（或反过来）都会红。
"""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

import pytest

from lakehouse.gold import tables as gold_tables
from lakehouse.silver.tables import TABLES

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = Path(__file__).resolve().parents[1] / "scripts/gen_lake_migrations.py"
LAKE_DIR = ROOT / "deploy/sql/unified-platform/lake"


def _module():  # noqa: ANN202
    spec = importlib.util.spec_from_file_location("gen_lake_migrations", SCRIPT)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    sys.modules["gen_lake_migrations"] = mod
    spec.loader.exec_module(mod)
    return mod


@pytest.fixture(scope="module")
def gen():  # noqa: ANN201
    return _module()


class TestLakeMigrations:
    def test_silver_migration_covers_every_code_table(self, gen) -> None:  # noqa: ANN001
        text = (LAKE_DIR / "V2__silver.sql").read_text(encoding="utf-8")
        missing = [name for name in TABLES if f"lake.silver.{name}" not in text]
        assert not missing, f"V2__silver.sql 缺表：{missing}"

    def test_gold_migration_covers_every_code_table(self, gen) -> None:  # noqa: ANN001
        text = (LAKE_DIR / "V3__gold.sql").read_text(encoding="utf-8")
        missing = [s.name for s in gold_tables.GOLD_TABLES if f"lake.gold.{s.name}" not in text]
        assert not missing, f"V3__gold.sql 缺表：{missing}"

    def test_files_match_generator_output(self, gen) -> None:  # noqa: ANN001
        """逐字比对：手工改了迁移文件却没改代码，这里会红。"""

        assert (LAKE_DIR / "V2__silver.sql").read_text(encoding="utf-8") == gen.silver_sql()
        assert (LAKE_DIR / "V3__gold.sql").read_text(encoding="utf-8") == gen.gold_sql()

    def test_every_column_present(self, gen) -> None:  # noqa: ANN001
        silver = (LAKE_DIR / "V2__silver.sql").read_text(encoding="utf-8")
        for spec in TABLES.values():
            block = silver.split(f"lake.silver.{spec.name} (", 1)[1].split("USING iceberg", 1)[0]
            for field in spec.fields:
                assert f"  {field.name}" in block, f"{spec.name}.{field.name} 不在迁移里"

    def test_partition_column_exists(self, gen) -> None:  # noqa: ANN001
        """分区列写错的话 Spark 建表直接失败，但错误信息指向最后一行，很难定位。"""

        silver = (LAKE_DIR / "V2__silver.sql").read_text(encoding="utf-8")
        for spec in TABLES.values():
            block = silver.split(f"lake.silver.{spec.name} (", 1)[1].split("USING iceberg", 1)[0]
            assert "business_date" in block, f"{spec.name} 分区键 business_date 不在列里"

    def test_check_mode_is_green(self, gen) -> None:  # noqa: ANN001
        assert gen.main(["--check"]) == 0

    def test_no_duplicate_table_names(self) -> None:
        """两张表同名会让后一张静默覆盖前一张的 DDL。"""

        names = [s.name for s in TABLES.values()]
        assert len(names) == len(set(names))
        gold = [s.name for s in gold_tables.GOLD_TABLES]
        assert len(gold) == len(set(gold))
