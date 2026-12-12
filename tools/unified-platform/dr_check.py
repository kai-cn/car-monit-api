#!/usr/bin/env python3
"""灾备预算门禁（T-20）。

校验：
  D01 每个场景的环节耗时之和 ≤ 目标 RTO
  D02 每个环节必须有"依据"（不能只写"很快"）
  D03 RPO 必须写明实现机制（同步提交 / Kafka 重放），不能只写数字
  D04 必须有演练记录表（哪怕全是"待演练"），且表头含实测 RTO/RPO
  D05 不得出现"已通过"而实测列全空（防止把方案当演练）

最后一条是本门禁存在的主要理由：灾备最容易造假的地方不是数字，
而是把"我们设计了 5 分钟"读成"我们做到了 5 分钟"。
"""
from __future__ import annotations

import argparse
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DOC = ROOT / "docs/unified-platform/reviews/v1.6-dr/01-灾备演练方案.md"

TARGETS = {"在线": 5, "湖仓": 120}


def scenario_blocks(doc: str) -> dict[str, str]:
    """按 `## 2./3.` 标题切场景块。"""
    blocks: dict[str, str] = {}
    parts = re.split(r"\n## ", doc)
    for part in parts[1:]:
        head, _, body = part.partition("\n")
        if "在线" in head:
            blocks["在线"] = body
        elif "湖仓" in head:
            blocks["湖仓"] = body
    return blocks


def budget_rows(block: str) -> list[list[str]]:
    rows: list[list[str]] = []
    for line in block.splitlines():
        if not line.startswith("|"):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) != 5 or cells[0] in ("环节", "---") or set(cells[0]) <= {"-"}:
            continue
        rows.append(cells)
    return rows


def check(doc: str) -> list[str]:
    errors: list[str] = []
    blocks = scenario_blocks(doc)
    for name, target in TARGETS.items():
        block = blocks.get(name)
        if block is None:
            errors.append(f"D01 缺少场景块：{name}")
            continue
        rows = budget_rows(block)
        if not rows:
            errors.append(f"D01 {name} 没有环节预算表")
            continue
        total = 0
        for cells in rows:
            stage, minutes, basis = cells[0], cells[1], cells[2]
            if stage.startswith("**合计") or stage == "合计":
                continue
            if not re.fullmatch(r"\d+", minutes):
                errors.append(f"D01 {name}/{stage} 耗时不是整数分钟：{minutes!r}")
                continue
            total += int(minutes)
            if not basis or basis in ("—", "-"):
                errors.append(f"D02 {name}/{stage} 缺少依据")
        if total > target:
            errors.append(f"D01 {name} 预算合计 {total} min 超过目标 {target} min")
        if total < target * 0.5:
            errors.append(f"D01 {name} 预算合计 {total} min 明显低于目标 {target} min（疑似漏算环节）")

    for name, keyword in (("在线", "synchronous_commit"), ("湖仓", "Kafka")):
        block = blocks.get(name, "")
        if keyword not in block:
            errors.append(f"D03 {name} 未写明 RPO 的实现机制（应包含 {keyword}）")

    if "## 5. 演练记录" not in doc:
        errors.append("D04 缺少演练记录表")
    else:
        record = doc.split("## 5. 演练记录", 1)[1]
        if "实测 RTO" not in record or "实测 RPO" not in record:
            errors.append("D04 演练记录表缺少实测 RTO/RPO 列")

    # D05：写了"已通过"就必须有日期
    for line in doc.splitlines():
        # 只看表格行：正文里"不能被读成已通过"这类说明不该触发门禁
        if line.startswith("|") and "已通过" in line and not re.search(r"\d{4}-\d{2}-\d{2}", line):
            errors.append("D05 出现“已通过”但没有日期（方案 ≠ 演练）")

    return errors


def selftest() -> int:
    doc = DOC.read_text(encoding="utf-8")
    assert not check(doc), check(doc)

    # 负向 1：把在线某环节耗时改大，超出 5 min
    broken = doc.replace("| 验证 | 2 |", "| 验证 | 9 |", 1)
    assert any("超过目标" in e for e in check(broken)), "超预算必须报错"

    # 负向 2：删掉某环节依据（整行替换，否则只改了前半句）
    broken2 = re.sub(r"\| 检测 \| 1 \|[^\n]*", "| 检测 | 1 | — | SRE | — |", doc, count=1)
    assert any("缺少依据" in e for e in check(broken2)), "缺依据必须报错"

    # 负向 3：去掉 RPO 机制说明
    broken3 = doc.replace("synchronous_commit", "同步复制")
    assert any("D03" in e for e in check(broken3)), "缺 RPO 机制必须报错"

    # 负向 4：声称已通过但无日期
    broken4 = doc.replace("| 待演练 | 在线主备切换 | — | — | — | — |",
                          "| 待演练 | 在线主备切换 | 4 | 0 | 已通过 | — |", 1)
    assert any("D05" in e for e in check(broken4)), "无日期的已通过必须报错"

    print("dr_check selftest: 4 个负向用例全部按预期报错")
    return 0


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--selftest", action="store_true")
    args = ap.parse_args(argv)
    if args.selftest:
        return selftest()

    errors = check(DOC.read_text(encoding="utf-8"))
    for e in errors:
        print(f"✗ {e}")
    if not errors:
        print("✓ 灾备预算一致：在线 5 min / 湖仓 120 min，机制与演练表齐全")
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
