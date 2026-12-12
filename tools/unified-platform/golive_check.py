#!/usr/bin/env python3
"""Go-Live 清单门禁（T-24）。

校验：
  G01 README §6 的 11 个 checkbox 在清单里逐条有对应行
  G02 每行证据必须是**真实存在的文件**（或 `cmd:` 指向存在的脚本/测试）
  G03 每行必须有责任人（不能是"待定"/"TBD"）
  G04 三方签字位必须齐全（业务/运维/安全）
  G05 表格里出现"已通过"必须带日期（方案 ≠ 演练，声明 ≠ 证据）

为什么把证据做成"路径存在"而不是"写个链接"：上线前最常发生的事是
"证据在某人本地/某个聊天记录里"。文件不在仓库里，三个月后没人能复核。
"""
from __future__ import annotations

import argparse
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
README = ROOT / "docs/unified-platform/README.md"
CHECKLIST = ROOT / "docs/unified-platform/v1.0/17-GoLive清单与变更单.md"

PLACEHOLDERS = {"", "-", "—", "待定", "TBD", "tbd", "TODO"}
EXPECTED_ITEMS = 11


def readme_items() -> list[str]:
    text = README.read_text(encoding="utf-8")
    section = text.split("## 6. 变更与验收门禁", 1)[-1].split("## 7.", 1)[0]
    return [m.group(1).strip() for m in re.finditer(r"^- \[[ x]\] (.+)$", section, re.M)]


def checklist_rows() -> list[list[str]]:
    rows: list[list[str]] = []
    text = CHECKLIST.read_text(encoding="utf-8")
    for line in text.splitlines():
        if not line.startswith("|"):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) != 5 or cells[0] in ("#",) or set(cells[0]) <= {"-"}:
            continue
        if not re.fullmatch(r"\d+", cells[0]):
            continue
        rows.append(cells)
    return rows


def evidence_exists(cell: str) -> bool:
    for raw in re.findall(r"`([^`]+)`", cell):
        target = raw[4:].strip() if raw.startswith("cmd:") else raw
        if (ROOT / target).exists():
            return True
    return False


def check() -> list[str]:
    errors: list[str] = []
    items = readme_items()
    rows = checklist_rows()

    if len(items) != EXPECTED_ITEMS:
        errors.append(f"G01 README §6 应为 {EXPECTED_ITEMS} 项，实际 {len(items)}")
    if len(rows) != len(items):
        errors.append(f"G01 清单行数 {len(rows)} 与 README 项数 {len(items)} 不一致")

    for idx, (item, row) in enumerate(zip(items, rows), start=1):
        if item.rstrip("。") not in row[1].rstrip("。"):
            errors.append(f"G01 第 {idx} 项与 README 不一致：{row[1]!r} vs {item!r}")
        if not evidence_exists(row[2]):
            errors.append(f"G02 第 {idx} 项证据不存在：{row[2]}")
        if row[3] in PLACEHOLDERS:
            errors.append(f"G03 第 {idx} 项缺少责任人")

    text = CHECKLIST.read_text(encoding="utf-8")
    for role in ("业务负责人", "运维负责人", "安全负责人"):
        if role not in text:
            errors.append(f"G04 缺少签字位：{role}")

    for line in text.splitlines():
        if line.startswith("|") and "已通过" in line and not re.search(r"\d{4}-\d{2}-\d{2}", line):
            errors.append("G05 表格中出现“已通过”但没有日期")

    return errors


def selftest() -> int:
    assert not check(), check()

    import tempfile

    original = CHECKLIST.read_text(encoding="utf-8")

    def broken_check(mutated: str) -> list[str]:
        with tempfile.NamedTemporaryFile("w", suffix=".md", delete=False, encoding="utf-8") as fh:
            fh.write(mutated)
            tmp = Path(fh.name)
        global CHECKLIST
        saved = CHECKLIST
        CHECKLIST = tmp
        try:
            return check()
        finally:
            CHECKLIST = saved
            tmp.unlink()

    # 负向 1：删一行
    lines = original.splitlines()
    dropped = "\n".join(l for l in lines if not l.startswith("| 5 |"))
    assert any("G01" in e for e in broken_check(dropped)), "少一行必须报错"

    # 负向 2：证据路径不存在
    bad_evidence = original.replace("`tools/unified-platform/matrix_review.py`", "`tools/nope.py`")
    assert any("G02" in e for e in broken_check(bad_evidence)), "证据不存在必须报错"

    # 负向 3：责任人待定
    bad_owner = original.replace("| 架构组 |", "| 待定 |", 1)
    assert any("G03" in e for e in broken_check(bad_owner)), "责任人待定必须报错"

    # 负向 4：缺签字位
    no_sig = original.replace("安全负责人", "安全联系人")
    assert any("G04" in e for e in broken_check(no_sig)), "缺签字位必须报错"

    print("golive_check selftest: 4 个负向用例全部按预期报错")
    return 0


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--selftest", action="store_true")
    args = ap.parse_args(argv)
    if args.selftest:
        return selftest()

    errors = check()
    for e in errors:
        print(f"✗ {e}")
    if not errors:
        print(f"✓ Go-Live 清单一致：{EXPECTED_ITEMS} 项，证据文件均存在，三方签字位齐全")
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
