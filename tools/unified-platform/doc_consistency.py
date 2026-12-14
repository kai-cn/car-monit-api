#!/usr/bin/env python3
"""文档口径一致性检查。

两个已知的"数字漂移"来源：

1. **变更台账的条数**。`00-README.md` 的版本表里写着"68 条缺陷（P0×17/P1×34/P2×16）"，
   而台账实际是 65 条（P0×17/P1×35/P2×13）。差 3 条不是笔误，是两次修订各改了一部分、
   没人回头对总数。这种数字会被拿去写验收报告，所以必须机器查。
2. **版本头**。16 篇文档里三种写法（`- 版本：` / `- 文档版本：` / `> 版本：`），
   读者和脚本都没法稳定取到"这篇是哪一版"。归一到两个前缀（列表项与引用块），
   字段名统一为「版本」。

检查项：
- 台账 C-ID 行数与分级分布 == 00-README 的声明；
- 每篇 `v1.0/*.md` 有且仅有一行版本声明，且能解析出 `vX.Y[.Z]` 与日期；
- ADR 索引：引用必有定义、定义不重复、`ADR索引.md` 与生成结果一致
  （实现见 `adr_index.py`，这里只做汇总，避免两处各写一套扫描逻辑）。

退出码：0 一致，1 有差异，2 读不到输入。
"""

from __future__ import annotations

import re
import sys
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
V10 = ROOT / "docs/unified-platform/v1.0"
README = V10 / "00-README.md"
LEDGER = ROOT / "docs/unified-platform/reviews/v1.2-adversarial/变更台账.md"

VERSION_LINE = re.compile(r"^(?:- |> )\s*(?:文档)?版本：\**v(\d+\.\d+(?:\.\d+)?)\**")
DATE_IN_VERSION = re.compile(r"(20\d{2}-\d{2}-\d{2})")


def ledger_counts(path: Path = LEDGER) -> tuple[int, Counter]:
    """台账里 C-ID 行数与分级分布。"""
    rows = [line for line in path.read_text(encoding="utf-8").splitlines()
            if re.match(r"^\|\s*C-\d+", line)]
    levels: Counter = Counter()
    for row in rows:
        cells = [c.strip() for c in row.strip("|").split("|")]
        if len(cells) > 2:
            levels[cells[2]] += 1
    return len(rows), levels


def readme_claim(path: Path = README) -> tuple[int, Counter] | None:
    """从 00-README 的版本表里取 v1.2 那一行的条数声明。"""
    text = path.read_text(encoding="utf-8")
    m = re.search(
        r"\*\*v1\.2\*\*.*?(\d+) 条缺陷（P0×(\d+)/P1×(\d+)/P2×(\d+)）",
        text,
        re.S,
    )
    if not m:
        return None
    total = int(m.group(1))
    levels = Counter({"P0": int(m.group(2)), "P1": int(m.group(3)), "P2": int(m.group(4))})
    return total, levels


def version_headers(directory: Path = V10) -> dict[str, list[str]]:
    """{文件名: [版本声明行, ...]}；多于一行也算问题（同一篇出现两个版本号最误导）。

    版本行本身可以不带日期（列表写法把日期放在下一行 `- 日期：`），
    但整篇前 12 行里必须有日期，否则读者无从判断这版是哪天的。
    """
    out: dict[str, list[str]] = {}
    for path in sorted(directory.glob("*.md")):
        head = [line.strip() for line in path.read_text(encoding="utf-8").splitlines()[:12]]
        lines = [line for line in head if VERSION_LINE.match(line)]
        if lines and not any(DATE_IN_VERSION.search(line) for line in head):
            lines.append("缺少日期：前 12 行里没有 YYYY-MM-DD")
        out[path.name] = lines
    return out


def check_ledger() -> list[str]:
    problems: list[str] = []
    total, levels = ledger_counts()
    claim = readme_claim()
    if claim is None:
        problems.append("00-README 里找不到 v1.2 的条数声明（格式变了？）")
        return problems
    claimed_total, claimed_levels = claim
    if total != claimed_total:
        problems.append(f"台账实际 {total} 条，00-README 写 {claimed_total} 条")
    for level in ("P0", "P1", "P2"):
        if levels[level] != claimed_levels[level]:
            problems.append(
                f"{level} 实际 {levels[level]} 条，00-README 写 {claimed_levels[level]} 条")
    return problems


def check_headers() -> list[str]:
    problems: list[str] = []
    for name, lines in version_headers().items():
        if not lines:
            problems.append(f"{name} 缺少版本声明行（应为 `- 版本：vX.Y（日期）`）")
            continue
        if len(lines) > 1:
            problems.append(f"{name} 有 {len(lines)} 行版本声明，容易互相矛盾")
        for line in lines:
            if line.startswith("缺少日期"):
                problems.append(f"{name} {line}")
    return problems


def diff() -> list[str]:
    return check_ledger() + check_headers()


def main(argv: list[str] | None = None) -> int:
    import argparse

    parser = argparse.ArgumentParser(description="文档口径一致性检查")
    parser.add_argument("--ledger", type=Path, default=LEDGER)
    parser.add_argument("--readme", type=Path, default=README)
    parser.add_argument("--v10", type=Path, default=V10)
    args = parser.parse_args(argv)

    for path in (args.ledger, args.readme, args.v10):
        if not path.exists():
            print(f"缺少输入：{path}", file=sys.stderr)
            return 2

    total, levels = ledger_counts(args.ledger)
    claim = readme_claim(args.readme)
    problems: list[str] = []
    if claim is None:
        problems.append("00-README 里找不到 v1.2 的条数声明")
    else:
        claimed_total, claimed_levels = claim
        if total != claimed_total:
            problems.append(f"台账实际 {total} 条，00-README 写 {claimed_total} 条")
        for level in ("P0", "P1", "P2"):
            if levels[level] != claimed_levels[level]:
                problems.append(
                    f"{level} 实际 {levels[level]} 条，00-README 写 {claimed_levels[level]} 条")

    headers = version_headers(args.v10)
    for name, lines in headers.items():
        if not lines:
            problems.append(f"{name} 缺少版本声明行")
        elif len(lines) > 1:
            problems.append(f"{name} 有 {len(lines)} 行版本声明/缺少日期：{lines}")
        elif lines[0].startswith("缺少日期"):
            problems.append(f"{name} {lines[0]}")

    sys.path.insert(0, str(Path(__file__).resolve().parent))
    from adr_index import check as adr_check, scan as adr_scan  # noqa: E402

    problems.extend(adr_check())
    adr_total = len(adr_scan().primary)

    if problems:
        print(f"文档口径不一致，{len(problems)} 项：", file=sys.stderr)
        for p in problems:
            print(f"  - {p}", file=sys.stderr)
        return 1
    print(f"文档口径一致：台账 {total} 条（P0×{levels['P0']}/P1×{levels['P1']}/P2×{levels['P2']}），"
          f"{len(headers)} 篇版本头可解析，ADR 索引 {adr_total} 条无断链")
    return 0


if __name__ == "__main__":
    sys.exit(main())
