#!/usr/bin/env python3
"""灰度 Runbook 门禁（T-21）。

校验四件事，任何一条不满足就红：

  R01 六域表格存在，且每域的开关/阈值/回滚/退出四列非空
  R02 每域都有独立小节，且小节里出现"开关/阈值/回滚/退出"四个关键词
  R03 代码 DomainSwitches.DOMAINS 与文档域清单双向一致
  R04 默认值必须是 OFF，且非法值解析必须落到 OFF（fail-closed）

为什么用"文档 ↔ 代码"对账而不是只检查文档：Runbook 最容易腐烂的方式是
"代码加了第七个域，文档没写"——上线时按文档操作，新域没人知道怎么回滚。
"""
from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RUNBOOK = ROOT / "docs/unified-platform/v1.0/16-灰度Runbook与六域开关.md"
SWITCHES = ROOT / "pro-business-api/src/main/java/com/ruoyi/base/rollout/DomainSwitches.java"

REQUIRED_KEYS = ("开关", "阈值", "回滚", "退出")
DEFAULT_DOMAIN_COUNT = 6


def code_domains(text: str) -> list[str]:
    m = re.search(r"DOMAINS\s*=\s*List\.of\((.*?)\);", text, re.S)
    if not m:
        return []
    return re.findall(r'"([a-z_]+)"', m.group(1))


def table_rows(doc: str) -> dict[str, list[str]]:
    """解析 §1 的六域表格：| 顺序 | 域 | 开关 | 默认 | 阈值 | 回滚动作 | 退出条件 |"""
    rows: dict[str, list[str]] = {}
    for line in doc.splitlines():
        if not line.startswith("|"):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) != 7:
            continue
        domain_cell = cells[1]
        m = re.search(r"`([a-z_]+)`", domain_cell)
        if not m:
            continue
        rows[m.group(1)] = cells
    return rows


def sections(doc: str) -> dict[str, str]:
    """按 `### 2.x <名称> <domain>` 切小节；标题里域名可以带或不带反引号。"""
    out: dict[str, str] = {}
    parts = re.split(r"\n### ", doc)
    for part in parts[1:]:
        head, _, body = part.partition("\n")
        m = re.search(r"`([a-z_]+)`", head)
        if m:
            out[m.group(1)] = body
            continue
        for domain in code_domains(SWITCHES.read_text(encoding="utf-8")):
            if re.search(rf"(?<![a-z_]){re.escape(domain)}(?![a-z_])", head):
                out[domain] = body
                break
    return out


def check(doc: str, code: str) -> list[str]:
    errors: list[str] = []
    domains = code_domains(code)
    if not domains:
        errors.append("R03 无法从 DomainSwitches.java 解析 DOMAINS")
        return errors

    rows = table_rows(doc)
    for domain in domains:
        cells = rows.get(domain)
        if cells is None:
            errors.append(f"R01 文档 §1 表格缺少域 {domain}")
            continue
        # 开关、默认、阈值、回滚动作、退出条件
        for idx, name in ((2, "开关"), (4, "阈值"), (5, "回滚动作"), (6, "退出条件")):
            if not cells[idx] or cells[idx] in ("—", "-"):
                errors.append(f"R01 域 {domain} 的「{name}」为空")
        if "OFF" not in cells[3].upper():
            errors.append(f"R04 域 {domain} 的默认值不是 OFF（实际 {cells[3]}）")

    body = sections(doc)
    for domain in domains:
        text = body.get(domain)
        if text is None:
            errors.append(f"R02 域 {domain} 缺少独立小节（### 2.x）")
            continue
        for key in REQUIRED_KEYS:
            if key not in text:
                errors.append(f"R02 域 {domain} 小节缺少「{key}」")

    doc_domains = set(rows) | set(body)
    if doc_domains != set(domains):
        only_doc = sorted(doc_domains - set(domains))
        only_code = sorted(set(domains) - doc_domains)
        if only_doc:
            errors.append(f"R03 文档有代码没有的域：{only_doc}")
        if only_code:
            errors.append(f"R03 代码有文档没有的域：{only_code}")

    if len(domains) != DEFAULT_DOMAIN_COUNT:
        errors.append(f"R01 域数量应为 {DEFAULT_DOMAIN_COUNT}，实际 {len(domains)}")

    if "return OFF;" not in code:
        errors.append("R04 非法开关值必须 fail-closed 到 OFF")

    for domain in domains:
        if f"traffic.rollout.{domain}" not in doc:
            errors.append(f"R01 域 {domain} 未写出配置项 traffic.rollout.{domain}")

    return errors


def selftest() -> int:
    doc = RUNBOOK.read_text(encoding="utf-8")
    code = SWITCHES.read_text(encoding="utf-8")
    assert not check(doc, code), check(doc, code)

    # 负向 1：删掉一域表格行
    broken = "\n".join(l for l in doc.splitlines() if "`toll`" not in l)
    assert any("toll" in e for e in check(broken, code)), "删表格行必须报错"

    # 负向 2：把默认值改成 ON
    broken2 = doc.replace("| OFF | 差异 < 0.1%", "| ON | 差异 < 0.1%", 1)
    assert any("R04" in e for e in check(broken2, code)), "默认 ON 必须报错"

    # 负向 3：代码多一个域
    broken3 = code.replace('"gantry", "toll"', '"gantry", "toll", "media"')
    assert any("media" in e for e in check(doc, broken3)), "代码多域必须报错"

    # 负向 4：小节缺关键词
    broken4 = doc.replace("- **退出**：", "- **收尾**：", 1)
    assert any("退出" in e for e in check(broken4, code)), "缺退出关键词必须报错"

    print("runbook_check selftest: 4 个负向用例全部按预期报错")
    return 0


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args(argv)

    if args.selftest:
        return selftest()

    doc = RUNBOOK.read_text(encoding="utf-8")
    code = SWITCHES.read_text(encoding="utf-8")
    errors = check(doc, code)
    if args.json:
        import json

        print(json.dumps({"errors": errors, "ok": not errors}, ensure_ascii=False, indent=2))
    else:
        for e in errors:
            print(f"✗ {e}")
        if not errors:
            print(f"✓ 灰度 Runbook 一致：{len(code_domains(code))} 域 × 4 要素，默认 OFF")
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
