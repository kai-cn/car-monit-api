#!/usr/bin/env python3
"""写域审计：谁在写 `jl_data01.dws_*`。

为什么需要这条门禁
------------------
T-11（Backend 去写化）的验收里有一句「单写入者 SQL 证明」。这句话平时靠人记着，
一旦有人在新服务里顺手加一句 `INSERT INTO dws_xxx`，**没有任何东西会红**——
而多写入者的后果是同一 `stat_date` 被两个进程 delete+insert，数会跳。

所以把"谁能写"变成可执行的断言：

1. 扫全仓 `.java` / `.py`，找**同一行里既有写关键字又有 `dws_` 表名**的位置；
2. 写点只允许出现在 `DwsEtlService`（当前唯一写域）；
3. 该文件必须仍然带着 `@LeaderOnly` 与 `isLeader(` 守卫——否则"唯一写点"也只是
   "唯一一处谁都能调的写点"。

局限（写清楚，别当它是万能的）
------------------------------
- 只认**字面量**表名。`"DELETE FROM " + table` 这种拼出来的抓不到——
  `DwsEtlService.deleteByDates()` 正是这种写法，所以它才必须留在白名单里。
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

#: 允许写 `jl_data01.dws_*` 的唯一文件（T-11 目标：把它迁到独立 dws-worker）。
ALLOWED = {
    "pro-business-api/src/main/java/com/ruoyi/base/service/v3/bigscreen/DwsEtlService.java",
}

#: 白名单文件里必须同时存在的两道守卫。
#: **用结构而不是关键字**：第一版写成 `"@LeaderOnly" in text`，结果文件里一句
#: 注释"定时路径有 @LeaderOnly 挡着"就让门禁永远绿——反证时才发现。注释不算守卫。
GUARDS = (
    (re.compile(r"@LeaderOnly\([^)]*\)(?:\s*@\w+(?:\([^)]*\))?)*\s*public\s+void\s+scheduled\s*\("),
     "@LeaderOnly 必须直接标注在 scheduled() 上"),
    (re.compile(r"isLeader\s*\(\s*SchedulerUnit\.DWS_WORKER\s*\)"),
     "写入口必须有 isLeader(SchedulerUnit.DWS_WORKER) 守卫"),
)

SKIP_DIRS = {"target", "node_modules", ".git", "build", "dist", "__pycache__", ".venv"}

# 只认 `jl_data01.dws_*`。`lh_gold.dws_*` 是**另一个命名空间**（StarRocks/Iceberg 的
# Gold 表，Portal 适配器读它），把它算进来会让门禁一上来就红——那不是写域冲突。
# 带 schema 但不是 jl_data01 的，直接忽略；不带 schema 的按写点算（宁可误报）。
DWS_WRITE = re.compile(
    r"\b(INSERT\s+INTO|UPDATE|DELETE\s+FROM|MERGE\s+INTO|TRUNCATE(?:\s+TABLE)?)\s+"
    r"(?:(?P<schema>[a-z0-9_]+)\s*\.\s*)?[\"'`]?(?P<table>dws_[a-z0-9_]+)",
    re.IGNORECASE,
)

#: 写域所在的库。换库要同步改这里，否则门禁会静默失效（扫不到任何写点会报错兜住）。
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


def audit() -> tuple[list[WritePoint], list[str]]:
    points = scan()
    problems: list[str] = []
    for point in points:
        if point.path not in ALLOWED:
            problems.append(
                f"白名单外的写点：{point.path}:{point.line} 写了 {point.table}（{point.verb}）")

    for rel in ALLOWED:
        path = ROOT / rel
        if not path.exists():
            problems.append(f"白名单文件不存在：{rel}（改了路径就要同步改本脚本）")
            continue
        text = path.read_text(encoding="utf-8")
        for pattern, message in GUARDS:
            if not pattern.search(text):
                problems.append(f"{rel}：{message}")

    covered = {p.table for p in points}
    if not covered:
        problems.append("一个 dws_ 写点都没扫到——要么写域真的没了（该更新白名单），"
                        "要么扫描规则失效（比漏报更危险）")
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
        }, ensure_ascii=False, indent=2))
        return 1 if problems else 0

    if problems:
        print(f"写域审计失败，{len(problems)} 项：", file=sys.stderr)
        for p in problems:
            print(f"  - {p}", file=sys.stderr)
        print("\n当前写点：", file=sys.stderr)
        for point in points:
            print(f"  {point.as_row()}", file=sys.stderr)
        return 1

    tables = sorted({p.table for p in points})
    print(f"写域审计通过：{len(points)} 处写点，全部在 {len(ALLOWED)} 个白名单文件内，"
          f"覆盖 {len(tables)} 张表（{'、'.join(tables)}）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
