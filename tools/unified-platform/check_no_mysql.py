#!/usr/bin/env python3
"""门禁：API 进程不得持有任何 MySQL 连接（M5-B 验收第 1 条）。

为什么需要它
------------
T-11 迁写把 3 个 MySQL 读点搬到了 `dws-worker`，但「搬完了」这件事只靠人记着。
只要 `mysql-connector-j` 还在 `pro-business-api` 的 classpath 上，
下一个人写 `new DriverManagerDataSource("jdbc:mysql://...")` 就能编译通过、CI 全绿，
而「API 无 MySQL 连接」这条验收会静默失效。

检查两类东西
------------
1. **依赖**：`pro-business-api/pom.xml` 里不得出现 `mysql` 相关 artifact；
2. **代码/配置**：`pro-business-api/src` 下不得出现 `jdbc:mysql`、`com.mysql`、
   `DriverManagerDataSource`。

再加一条**正向**断言：`PlateColorDictionary` 必须读 `dim_plate_color`。
只做「禁止」的门禁可以靠删功能通过——把字典整段删掉也能绿，那不是验收。

自检
----
内置 CANARY：每次运行先验证规则还能匹配样本。规则写坏了会直接失败，
而不是"什么都没扫到所以通过"。

用法
----
    python3 tools/unified-platform/check_no_mysql.py
    python3 tools/unified-platform/check_no_mysql.py --json
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
API = ROOT / "pro-business-api"

FORBIDDEN = (
    (re.compile(r"jdbc:mysql", re.IGNORECASE), "JDBC URL 直连 MySQL"),
    (re.compile(r"com\.mysql", re.IGNORECASE), "MySQL 驱动包引用"),
    (re.compile(r"DriverManagerDataSource"), "手工 new 数据源（绕过连接池与统一配置）"),
    (re.compile(r"mysql-connector", re.IGNORECASE), "MySQL 驱动依赖"),
)

#: 扫描范围：API 的源码与配置。测试代码同样算——测试里连 MySQL 也是"API 仓依赖 MySQL"。
SCAN_SUFFIXES = {".java", ".yml", ".yaml", ".xml", ".properties", ".sql"}

SKIP_DIRS = {"target", "node_modules", ".git", "build", "dist", "__pycache__"}

#: 正向断言：字典必须读 GaussDB 副本表，而不是"删掉功能也算通过"。
POSITIVE = (
    ("pro-business-api/src/main/java/com/ruoyi/base/service/v3/plate/PlateColorDictionary.java",
     re.compile(r"dim_plate_color"),
     "PlateColorDictionary 必须读 jl_data01.dim_plate_color"),
    ("pro-business-api/src/main/resources/application.yml",
     re.compile(r"^\s*schema:\s*jl_data01\s*$", re.MULTILINE),
     "application.yml 的 plate.color.dict 必须配置 schema: jl_data01"),
)

CANARY_LINE = 'DataSource ds = new DriverManagerDataSource("jdbc:mysql://x/y");'


def iter_files() -> list[Path]:
    if not API.exists():
        return []
    out: list[Path] = []
    for path in API.rglob("*"):
        if not path.is_file() or path.suffix.lower() not in SCAN_SUFFIXES:
            continue
        if any(part in SKIP_DIRS for part in path.parts):
            continue
        out.append(path)
    return sorted(out)


def scan() -> list[tuple[str, int, str, str]]:
    hits: list[tuple[str, int, str, str]] = []
    for path in iter_files():
        try:
            text = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        rel = path.relative_to(ROOT).as_posix()
        for lineno, line in enumerate(text.splitlines(), 1):
            # 注释里提到 MySQL 是允许的（本仓大量注释在解释"为什么不再连"），
            # 但 `jdbc:mysql` 与 `com.mysql` 出现在注释里同样可疑——宁可让人改注释。
            for pattern, reason in FORBIDDEN:
                if pattern.search(line):
                    hits.append((rel, lineno, reason, line.strip()[:160]))
                    break
    return hits


def canary_ok() -> bool:
    return any(pattern.search(CANARY_LINE) for pattern, _ in FORBIDDEN)


def audit() -> tuple[list[tuple[str, int, str, str]], list[str]]:
    hits = scan()
    problems: list[str] = []

    if not canary_ok():
        problems.append("规则自检失败：CANARY 未被任何规则命中（门禁坏了，不是仓库干净）")
        return hits, problems

    for rel, lineno, reason, line in hits:
        problems.append(f"{rel}:{lineno} {reason} → {line}")

    for rel, pattern, message in POSITIVE:
        path = ROOT / rel
        if not path.exists():
            problems.append(f"缺少文件：{rel}")
            continue
        if not pattern.search(path.read_text(encoding="utf-8")):
            problems.append(message)

    return hits, problems


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="API 无 MySQL 连接门禁")
    parser.add_argument("--json", action="store_true", help="输出 JSON")
    args = parser.parse_args(argv)

    hits, problems = audit()
    if args.json:
        print(json.dumps({
            "hits": [
                {"path": rel, "line": lineno, "reason": reason, "text": text}
                for rel, lineno, reason, text in hits
            ],
            "problems": problems,
        }, ensure_ascii=False, indent=2))
        return 1 if problems else 0

    if problems:
        print(f"API 无 MySQL 连接门禁失败，{len(problems)} 项：", file=sys.stderr)
        for p in problems:
            print(f"  - {p}", file=sys.stderr)
        return 1

    print("API 无 MySQL 连接门禁通过：pro-business-api 下 0 处 MySQL 引用，"
          "字典读 dim_plate_color，schema 已配置")
    return 0


if __name__ == "__main__":
    sys.exit(main())
