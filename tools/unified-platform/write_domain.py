#!/usr/bin/env python3
"""写域审计：本仓是否还有 `jl_data01.dws_*` 写点。

为什么需要这条门禁
------------------
T-11（Backend 去写化）的验收里有一句「单写入者 SQL 证明」。这句话平时靠人记着，
一旦有人在新服务里顺手加一句 `INSERT INTO dws_xxx`，**没有任何东西会红**——
而多写入者的后果是同一 `stat_date` 被两个进程 delete+insert，数会跳。

T-11 迁写完成后，本仓的目标从「写点只允许在一处」变成「**一处都不许有**」：
`dws_*` 的写权限只属于独立进程 `dws-worker`（`car-monit-backend` 仓）。

门禁自身的可信度
----------------
「零写点」有一个天然陷阱：扫描规则写坏了，结果也是零写点，门禁照样绿。
所以脚本内置一条 **canary**（`CANARY` 常量）：每次运行先拿它验证正则还能匹配。
canary 不匹配 → 直接判失败，并说明「不是仓库干净，是扫描器坏了」。

局限（写清楚，别当它是万能的）
------------------------------
- 只认**字面量**表名。`"DELETE FROM " + table` 这种拼出来的抓不到；
  这正是迁写必须整体搬走、而不是"留一个参数化写点"的原因。
- 只扫 `.java` / `.py`。SQL 脚本（建表 DDL）不算写点，那是 schema 不是数据流。

用法
----
    python3 tools/unified-platform/write_domain.py          # 审计，有问题 exit 1
    python3 tools/unified-platform/write_domain.py --json   # 机器可读
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

#: 允许写 `jl_data01.dws_*` 的文件集合。迁写后为空：本仓只读不写。
ALLOWED: set[str] = set()

SKIP_DIRS = {"target", "node_modules", ".git", "build", "dist", "__pycache__", ".venv"}

# 只认 `jl_data01.dws_*`。`lh_gold.dws_*` 是**另一个命名空间**（StarRocks/Iceberg 的
# Gold 表，Portal 适配器读它），把它算进来会让门禁一上来就红——那不是写域冲突。
# 带 schema 但不是 jl_data01 的，直接忽略；不带 schema 的按写点算（宁可误报）。
DWS_WRITE = re.compile(
    r"\b(INSERT\s+INTO|UPDATE|DELETE\s+FROM|MERGE\s+INTO|TRUNCATE(?:\s+TABLE)?)\s+"
    r"(?:(?P<schema>[a-z0-9_]+)\s*\.\s*)?[\"'`]?(?P<table>dws_[a-z0-9_]+)",
    re.IGNORECASE,
)

#: 扫描器自检样本。改正则时必须让它继续匹配，否则门禁会静默失效。
CANARY = "INSERT INTO jl_data01.dws_canary (stat_date) VALUES (CURRENT_DATE)"

#: 写域所在的库。换库要同步改这里，否则门禁会静默失效（canary 兜住）。
DWS_SCHEMA = "jl_data01"

SELF = Path(__file__).resolve()


@dataclass(frozen=True)
class WritePoint:
    path: str
    line: int
    table: str
    verb: str

    def as_row(self) -> str:
        return f"{self.table:<26} {self.verb:<12} {self.path}:{self.line}"


def iter_sources() -> list[Path]:
    out: list[Path] = []
    for suffix in ("*.java", "*.py"):
        for path in ROOT.rglob(suffix):
            if any(part in SKIP_DIRS for part in path.parts):
                continue
            out.append(path)
    return sorted(out)


def scan() -> list[WritePoint]:
    points: list[WritePoint] = []
    for path in iter_sources():
        if path.resolve() == SELF:
            continue  # 本文件的文档字符串里就有反例，别把自己扫成写点
        rel = path.relative_to(ROOT).as_posix()
        try:
            text = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        for lineno, line in enumerate(text.splitlines(), 1):
            for match in DWS_WRITE.finditer(line):
                schema = (match.group("schema") or "").lower()
                if schema and schema != DWS_SCHEMA:
                    continue  # lh_gold / lake 等其它命名空间，不算本写域
                points.append(WritePoint(
                    rel, lineno, match.group("table").lower(),
                    " ".join(match.group(1).upper().split())))
    return points


def scanner_healthy() -> bool:
    return DWS_WRITE.search(CANARY) is not None


def audit() -> tuple[list[WritePoint], list[str]]:
    points = scan()
    problems: list[str] = []

    if not scanner_healthy():
        problems.append("扫描规则失效：canary 未被识别（这不是仓库干净，是门禁坏了）")
        return points, problems

    for point in points:
        if point.path not in ALLOWED:
            problems.append(
                f"本仓不允许写 jl_data01.dws_*：{point.path}:{point.line} 写了 "
                f"{point.table}（{point.verb}）；写权限属于 dws-worker")

    for rel in sorted(ALLOWED):
        if not (ROOT / rel).exists():
            problems.append(f"白名单文件不存在：{rel}（改了路径就要同步改本脚本）")

    return points, problems


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="jl_data01.dws_* 写域审计")
    parser.add_argument("--json", action="store_true", help="输出 JSON")
    args = parser.parse_args(argv)

    points, problems = audit()
    if args.json:
        print(json.dumps({
            "allowed": sorted(ALLOWED),
            "write_points": [p.__dict__ for p in points],
            "problems": problems,
            "scanner_healthy": scanner_healthy(),
        }, ensure_ascii=False, indent=2))
        return 1 if problems else 0

    if problems:
        print(f"写域审计失败，{len(problems)} 项：", file=sys.stderr)
        for p in problems:
            print(f"  - {p}", file=sys.stderr)
        if points:
            print("\n当前写点：", file=sys.stderr)
            for point in points:
                print(f"  {point.as_row()}", file=sys.stderr)
        return 1

    print("写域审计通过：本仓 0 处 jl_data01.dws_* 写点（写权限属于 dws-worker）；"
          "canary 自检通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
