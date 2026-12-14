#!/usr/bin/env python3
"""生成并校验 ADR 索引。

为什么要这个脚本
----------------
全仓 69 个 ADR 编号散在 5 个文件里，而且**两种写法**：

- 标题式：`### ADR-001 系统职责边界`（`spec-legacy/05-ADR与待决事项.md` §3）
- 表格式：`| ADR-041 | 决策 | 状态 | 依据 |`（`v1.0/01-概要设计.md`、`v1.0/11-架构复核与决策记录.md`）

`05-ADR与待决事项.md` §2 的清单只覆盖 ADR-001～022，查 ADR-041 只能全文搜。
更麻烦的是"引用了但没定义"这种断链**没有任何门禁能发现**——写文档时手滑写个
`ADR-070`，读者点进去找不到，作者也不会收到任何提示。

所以这里把"编号 → 主题 / 状态 / 出处"做成**生成物**，并加一条检查：
引用到的每个编号必须有定义、定义不能重复、索引文件必须与生成结果一致（防止
有人只改文档不重跑脚本，让索引慢慢失真）。

用法
----
    python3 tools/unified-platform/adr_index.py --write   # 重新生成索引
    python3 tools/unified-platform/adr_index.py --check   # 门禁（CI/本地）
"""

from __future__ import annotations

import argparse
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DOCS = ROOT / "docs"
INDEX = DOCS / "unified-platform/ADR索引.md"
# 状态表在 05 的 §2，行是 `| 001 | 主题 | 决定 | 采纳 |`（没有 ADR- 前缀），
# 单独解析：这是 001–022 唯一的"状态"来源，索引里少了它就看不出哪条是"采纳（条件）"。
STATUS_DOC = DOCS / "unified-platform/spec-legacy/05-ADR与待决事项.md"

HEAD_DEF = re.compile(r"^(#{2,4})\s*ADR-(\d{3})\s*[:：]?\s*(.*)$")
ROW_DEF = re.compile(r"^\|\s*ADR-(\d{3})\s*\|(.*)$")
REF = re.compile(r"ADR-(\d{3})")
FENCE = re.compile(r"^\s*```")
STATUS_ROW = re.compile(r"^\|\s*(\d{3})\s*\|(.+)$")


@dataclass
class Definition:
    num: str
    title: str
    status: str
    path: Path
    line: int
    kind: str  # "heading" | "table"


@dataclass
class Scan:
    primary: dict[str, Definition] = field(default_factory=dict)
    secondary: dict[str, list[Definition]] = field(default_factory=dict)
    refs: dict[str, set[Path]] = field(default_factory=dict)
    problems: list[str] = field(default_factory=list)


def _md_files() -> list[Path]:
    files = []
    for p in sorted(DOCS.rglob("*.md")):
        if p == INDEX:
            continue  # 索引本身会引用全部编号，扫进来就是自指
        files.append(p)
    return files


def _cells(row: str) -> list[str]:
    """把 `| a | b | c |` 拆成 ['a','b','c']（去掉首尾空串）。"""
    parts = [c.strip() for c in row.strip().strip("|").split("|")]
    return parts


def _clean(text: str) -> str:
    text = text.replace("**", "").replace("`", "")
    text = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", text)  # 链接只留文字
    return re.sub(r"\s+", " ", text).strip()


def load_status() -> dict[str, str]:
    """从 05 的 §2 清单取 001–022 的状态（采纳 / 采纳（条件） / 待定）。"""
    if not STATUS_DOC.exists():
        return {}
    out: dict[str, str] = {}
    for line in STATUS_DOC.read_text(encoding="utf-8").splitlines():
        m = STATUS_ROW.match(line.strip())
        if not m:
            continue
        cells = _cells(line)
        if len(cells) >= 4:
            out[m.group(1)] = _clean(cells[3])
    return out


def scan() -> Scan:
    result = Scan()
    status = load_status()

    for path in _md_files():
        rel = path.relative_to(ROOT)
        in_fence = False
        for lineno, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if FENCE.match(raw):
                in_fence = not in_fence
                continue
            if in_fence:
                continue

            for num in REF.findall(raw):
                result.refs.setdefault(num, set()).add(rel)

            m = HEAD_DEF.match(raw.strip())
            if m:
                title = _clean(m.group(3)) or "（无标题）"
                num = m.group(2)
                existing = result.primary.get(num)
                if existing is not None:
                    if existing.kind == "heading":
                        result.problems.append(
                            f"ADR-{num} 被两个标题重复定义："
                            f"{existing.path}:{existing.line} 与 {rel}:{lineno}")
                    continue
                result.primary[num] = Definition(
                    num, title, status.get(num, ""), rel, lineno, "heading")
                continue

            m = ROW_DEF.match(raw.strip())
            if m:
                num = m.group(1)
                cells = _cells(raw)
                title = _clean(cells[1]) if len(cells) > 1 else "（无标题）"
                row_status = _clean(cells[2]) if len(cells) > 2 else ""
                definition = Definition(num, title, row_status, rel, lineno, "table")
                if num in result.primary:
                    result.secondary.setdefault(num, []).append(definition)
                else:
                    result.primary[num] = definition

    for num in result.refs:
        if num not in result.primary:
            where = "、".join(str(p) for p in sorted(result.refs[num]))
            result.problems.append(f"ADR-{num} 被引用但没有定义（{where}）")
    return result


def _short(text: str, limit: int = 96) -> str:
    text = text.strip()
    return text if len(text) <= limit else text[: limit - 1] + "…"


def render(data: Scan) -> str:
    lines: list[str] = []
    lines.append("# ADR 索引（自动生成，勿手改）")
    lines.append("")
    lines.append("> 由 `tools/unified-platform/adr_index.py --write` 生成；")
    lines.append("> 门禁 `--check` 会验证：引用必有定义、定义不重复、本文件与生成结果一致。")
    lines.append("> 改 ADR 之后请重跑 `--write`，否则 CI 红。")
    lines.append("")

    nums = sorted(data.primary)
    lines.append(f"共 **{len(nums)}** 条，分布在 {len({d.path for d in data.primary.values()})} 个文件。")
    lines.append("")
    lines.append("| 编号 | 主题 | 状态 | 出处 | 另见 |")
    lines.append("|---|---|---|---|---|")
    for num in nums:
        d = data.primary[num]
        link = f"`{d.path.as_posix()}`:{d.line}"
        also = "、".join(f"`{s.path.as_posix()}`:{s.line}" for s in data.secondary.get(num, []))
        lines.append(f"| ADR-{num} | {_short(d.title)} | {d.status or '—'} | {link} | {also or '—'} |")
    lines.append("")

    by_file: dict[str, list[str]] = {}
    for num in nums:
        by_file.setdefault(data.primary[num].path.as_posix(), []).append(num)
    lines.append("## 按文件分布")
    lines.append("")
    lines.append("| 文件 | 条数 | 编号范围 |")
    lines.append("|---|---|---|")
    for path in sorted(by_file):
        group = by_file[path]
        lines.append(f"| `{path}` | {len(group)} | ADR-{group[0]}–ADR-{group[-1]} |")
    lines.append("")
    return "\n".join(lines)


def check() -> list[str]:
    data = scan()
    problems = list(data.problems)
    if not INDEX.exists():
        problems.append(f"缺少索引文件：{INDEX.relative_to(ROOT)}（跑 --write 生成）")
        return problems
    current = INDEX.read_text(encoding="utf-8")
    expected = render(data)
    if current.strip() != expected.strip():
        problems.append(
            f"{INDEX.relative_to(ROOT)} 与生成结果不一致（ADR 改过但没重跑 --write）")
    return problems


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="ADR 索引生成与校验")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--write", action="store_true", help="重新生成索引文件")
    group.add_argument("--check", action="store_true", help="校验索引与引用完整性")
    args = parser.parse_args(argv)

    if args.write:
        data = scan()
        INDEX.write_text(render(data), encoding="utf-8")
        print(f"已生成 {INDEX.relative_to(ROOT)}：{len(data.primary)} 条 ADR")
        for p in data.problems:
            print(f"  ! {p}", file=sys.stderr)
        return 0

    problems = check()
    if problems:
        print(f"ADR 索引有问题，{len(problems)} 项：", file=sys.stderr)
        for p in problems:
            print(f"  - {p}", file=sys.stderr)
        return 1
    data = scan()
    print(f"ADR 索引一致：{len(data.primary)} 条，引用 {len(data.refs)} 个编号，无断链")
    return 0


if __name__ == "__main__":
    sys.exit(main())
