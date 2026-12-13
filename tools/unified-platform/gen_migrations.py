#!/usr/bin/env python3
"""把附录 E 的核心 DDL 拆成可执行迁移集。

为什么要拆：`ctl.*` 是 PostgreSQL/openGauss 表，走 Flyway；`lake.*` 是 Iceberg 表，
必须用 Spark/Flink SQL 执行（Flyway 不认识 `USING iceberg`）。混在一个文件里，
DBA 与数据平台只能各复制一半，迟早出现"线上少建了一张表"。

产物
----
    deploy/sql/unified-platform/
      ctl/V1__baseline.sql        PostgreSQL，Flyway 可直接执行
      lake/V1__bronze.sql         Iceberg，spark-sql 执行
      README.md                   执行顺序与校验方式

**lake/V2__silver.sql 与 lake/V3__gold.sql 不由本脚本生成**：它们的列定义在
`car-monit-lakehouse/src/lakehouse/{silver,gold}/tables.py` 里，由
`car-monit-lakehouse/scripts/gen_lake_migrations.py` 从代码派生。
原因很直接——附录 E 只抽了 1 张 Silver + 1 张 Gold 当样例，而代码里是 16 + 9 张，
按 E 生成必然少 23 张表。本脚本只保留 `ctl/*` 与 `lake/V1__bronze.sql`（Bronze
只有一张表，且 E 里的定义就是它的唯一事实源）。

源是 `appendix/E-核心DDL.sql`：E 改了必须重新生成本目录，`--check` 会在 CI 拦截漂移。
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[2]
SOURCE = REPO_ROOT / "docs/unified-platform/appendix/E-核心DDL.sql"
OUT_DIR = REPO_ROOT / "deploy/sql/unified-platform"

# 章节号 -> (引擎, 迁移文件名)。章节号对应 E 里的 "-- N. 标题"
SECTION_MAP: dict[int, tuple[str, str]] = {
    1: ("lake", "V1__bronze.sql"),
    2: ("ctl", "V1__baseline.sql"),
    3: ("ctl", "V1__baseline.sql"),
    4: ("ctl", "V1__baseline.sql"),
    5: ("ctl", "V1__baseline.sql"),
    6: ("ctl", "V1__baseline.sql"),
    7: ("ctl", "V1__baseline.sql"),
    8: ("ctl", "V1__baseline.sql"),
    # 9/10 是 Silver / Gold 章节，已改由代码派生（见模块 docstring），
    # 这里刻意不登记——登记了就会把附录里的"样例表"重新写回去，覆盖掉 25 张真表。
}

HEADER = {
    "ctl": """-- 控制面表（PostgreSQL / openGauss）
-- 由 tools/unified-platform/gen_migrations.py 从 appendix/E-核心DDL.sql 生成，请勿手改。
-- 执行：Flyway（baselineOnMigrate=true）或 psql -v ON_ERROR_STOP=1 -f
""",
    "lake": """-- 湖仓表（Iceberg v2 / Spark SQL）
-- 由 tools/unified-platform/gen_migrations.py 从 appendix/E-核心DDL.sql 生成，请勿手改。
-- 执行：spark-sql --master yarn -f <file>（Flyway 不支持 USING iceberg）
""",
}

README = """# 统一平台迁移集

本目录由 `tools/unified-platform/gen_migrations.py` 从
`docs/unified-platform/appendix/E-核心DDL.sql` 生成，**请勿手改**。

## 为什么分两个目录

| 目录 | 引擎 | 执行方式 | 说明 |
|---|---|---|---|
| `ctl/` | PostgreSQL / openGauss | Flyway、psql | 控制面：审计、起点、缺口、修订、选主、导出、图片元数据 |
| `lake/` | Iceberg v2 | `spark-sql -f` | 湖仓：Bronze/Silver/Gold；`USING iceberg` 语法 Flyway 不支持 |

混在一个文件里会导致"只建了一半表"，所以按引擎拆开，各自独立演进。

## 执行顺序

1. `lake/V1__bronze.sql` —— Bronze 必须先于 Archive 启动（本脚本生成）
2. `ctl/V1__baseline.sql` —— 控制面，Archive 启动前必须存在
3. `lake/V2__silver.sql` —— Silver 作业上线前（由 `car-monit-lakehouse/scripts/gen_lake_migrations.py` 生成）
4. `lake/V3__gold.sql` —— Gold 物化任务上线前（同上）

`ctl` 的 `V1` 是基线：新建库用 `flyway baseline` 后再 migrate。

## 校验

```bash
# 1) 迁移集与 DDL 附录是否一致
python3 tools/unified-platform/gen_migrations.py --check

# 2) 建表数量：ctl 7 张；lake = bronze 1 + silver 16 + gold 9
grep -c 'CREATE TABLE' deploy/sql/unified-platform/ctl/*.sql
grep -c 'CREATE TABLE' deploy/sql/unified-platform/lake/*.sql

# 3) lake 迁移与代码表定义一致（V2/V3 由代码派生）
cd car-monit-lakehouse && PYTHONPATH=src python3 scripts/gen_lake_migrations.py --check
```

## 注意

- 附录 E 是**设计基线**，不是生产变更脚本；执行前必须按目标引擎方言复核。
- `lake.*` 表的分区与 `TBLPROPERTIES` 直接影响小文件数量与查询成本，改动需走 ADR。
- 时间列统一 `timestamptz`（UTC）；业务日期由 `event_time` 派生，不单独存本地日期。
- 禁止在 Iceberg 表里存图片/视频二进制，只存 `image_id`/`object_key`/`sha256`。
"""


def split_sections(text: str) -> dict[int, str]:
    """按 "-- N. 标题" 切分；返回 章节号 -> 该节正文（含建表与索引）。"""
    pattern = re.compile(
        r"^-- -+\n-- (\d+)\. .*\n-- -+\n", re.M
    )
    marks = list(pattern.finditer(text))
    sections: dict[int, str] = {}
    for i, m in enumerate(marks):
        num = int(m.group(1))
        start = m.end()
        end = marks[i + 1].start() if i + 1 < len(marks) else len(text)
        body = text[start:end]
        # 去掉尾部附带的"附：常用对账 SQL"整段
        body = re.split(r"^-- =+\n-- 附：", body, flags=re.M)[0]
        sections[num] = body.strip() + "\n"
    return sections


def build(source: Path) -> dict[Path, str]:
    text = source.read_text(encoding="utf-8")
    sections = split_sections(text)
    missing = sorted(set(SECTION_MAP) - set(sections))
    if missing:
        raise SystemExit(f"E 中缺少章节 {missing}；分节规则可能已失效")

    grouped: dict[tuple[str, str], list[str]] = {}
    for num, (engine, filename) in SECTION_MAP.items():
        grouped.setdefault((engine, filename), []).append(sections[num])

    files: dict[Path, str] = {}
    manifest: dict[str, str] = {}
    for (engine, filename), bodies in sorted(grouped.items()):
        content = HEADER[engine] + "\n" + "\n".join(bodies)
        path = OUT_DIR / engine / filename
        files[path] = content
        manifest[f"{engine}/{filename}"] = hashlib.sha256(
            content.encode("utf-8")
        ).hexdigest()

    files[OUT_DIR / "README.md"] = README
    manifest["README.md"] = hashlib.sha256(README.encode("utf-8")).hexdigest()

    files[OUT_DIR / "MANIFEST.json"] = (
        json.dumps(
            {
                "generator": "tools/unified-platform/gen_migrations.py",
                "source": "docs/unified-platform/appendix/E-核心DDL.sql",
                "files": manifest,
            },
            ensure_ascii=False,
            indent=2,
        )
        + "\n"
    )
    return files


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="从附录 E 生成迁移集")
    parser.add_argument("--source", default=str(SOURCE))
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args(argv)

    source = Path(args.source)
    if not source.exists():
        print(f"源文件不存在: {source}", file=sys.stderr)
        return 2

    files = build(source)

    if args.check:
        drifted = []
        for path, content in files.items():
            if not path.exists():
                drifted.append((path, "缺失"))
            elif path.read_text(encoding="utf-8") != content:
                drifted.append((path, "内容不一致"))
        for path, reason in drifted:
            print(f"DRIFT {path.relative_to(REPO_ROOT)}: {reason}")
        if drifted:
            print(f"\n{len(drifted)} 个迁移文件与附录 E 不一致，请重新生成")
            return 1
        print(f"OK {len(files)} 个迁移文件与附录 E 一致")
        return 0

    for path, content in files.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        if path.suffix == ".sql":
            tables = len(re.findall(r"CREATE TABLE", content))
            print(f"  {path.relative_to(REPO_ROOT)}  ({tables} 张表)")
        else:
            print(f"  {path.relative_to(REPO_ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
