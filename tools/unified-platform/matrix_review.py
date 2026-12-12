#!/usr/bin/env python3
"""452 端点矩阵处置码复核门禁（T-18）。

验收口径（backlog）：**空值 0；112 个 KEEP 有 owner + 理由；DEPRECATE 有下线日期**。

三条规则对应三种真实事故：
  M01 处置码空着 → 上线时没人知道这个端点该留还是该删，最后"先留着"变成永久
  M02 KEEP 没 owner/理由 → 三年后没人敢删，也没人知道当初为什么留
  M03 DEPRECATE 没下线日期 → "计划下线"永远停在计划里

另外两条本仓自加的门禁：
  M04 MIGRATE/ADAPT 必须有 switch（回滚开关）与 contractTest（对拍用例），
      否则切换后出问题只能整站回滚
  M05 处置码必须来自固定枚举，新增处置码要改这个脚本（避免"随手写个新词"）
"""
from __future__ import annotations

import argparse
import csv
import json
import re
import sys
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MATRIX = ROOT / "docs/unified-platform/appendix/A-Portal接口迁移矩阵.csv"

DISPOSITIONS = {"KEEP", "MIGRATE", "ADAPT", "OUT_OF_SCOPE", "DEPRECATE"}
PLACEHOLDERS = {"", "-", "—", "n/a", "N/A", "无", "todo", "TODO"}


def load(path: Path = MATRIX) -> list[dict[str, str]]:
    with path.open(encoding="utf-8-sig", newline="") as fh:
        return list(csv.DictReader(fh))


def check(rows: list[dict[str, str]]) -> list[str]:
    errors: list[str] = []
    if not rows:
        return ["矩阵为空"]

    for idx, row in enumerate(rows, start=2):  # 2 = 表头后第一行
        ep = (row.get("endpointId") or f"row{idx}").strip()
        disposition = (row.get("disposition") or "").strip()

        if not disposition:
            errors.append(f"M01 {ep} 处置码为空")
            continue
        if disposition not in DISPOSITIONS:
            errors.append(f"M05 {ep} 处置码 {disposition!r} 不在枚举 {sorted(DISPOSITIONS)} 内")
            continue

        if disposition == "KEEP":
            if (row.get("owner") or "").strip() in PLACEHOLDERS:
                errors.append(f"M02 {ep} KEEP 缺少 owner")
            if (row.get("reason") or "").strip() in PLACEHOLDERS:
                errors.append(f"M02 {ep} KEEP 缺少理由")

        if disposition == "DEPRECATE":
            text = " ".join((row.get(k) or "") for k in ("phase", "rollback", "reason"))
            if not re.search(r"\d{4}-\d{2}-\d{2}", text):
                errors.append(f"M03 {ep} DEPRECATE 缺少下线日期（YYYY-MM-DD）")

        if disposition in {"MIGRATE", "ADAPT"}:
            if (row.get("switch") or "").strip() in PLACEHOLDERS:
                errors.append(f"M04 {ep} {disposition} 缺少回滚开关")
            if (row.get("contractTest") or "").strip() in PLACEHOLDERS:
                errors.append(f"M04 {ep} {disposition} 缺少契约对拍用例")

    return errors


def summary(rows: list[dict[str, str]]) -> dict:
    by_disposition = Counter((r.get("disposition") or "").strip() for r in rows)
    keep_by_owner = Counter((r.get("owner") or "").strip() for r in rows
                            if (r.get("disposition") or "").strip() == "KEEP")
    adapt_by_phase = Counter((r.get("phase") or "").strip() for r in rows
                             if (r.get("disposition") or "").strip() in {"ADAPT", "MIGRATE"})
    return {
        "total": len(rows),
        "by_disposition": dict(sorted(by_disposition.items())),
        "keep_by_owner": dict(sorted(keep_by_owner.items())),
        "migrate_adapt_by_phase": dict(sorted(adapt_by_phase.items())),
    }


def report(rows: list[dict[str, str]]) -> str:
    s = summary(rows)
    lines = [
        "# 452 端点矩阵处置码复核（T-18）",
        "",
        f"- 端点总数：**{s['total']}**",
        f"- 处置码分布：{', '.join(f'{k} {v}' for k, v in s['by_disposition'].items())}",
        "",
        "## KEEP 归属（112 条需业务签字）",
        "",
        "| owner | 条数 |",
        "|---|---:|",
    ]
    for owner, count in sorted(s["keep_by_owner"].items(), key=lambda kv: (-kv[1], kv[0])):
        lines.append(f"| {owner or '(空)'} | {count} |")
    lines += ["", "## MIGRATE/ADAPT 阶段分布", "", "| phase | 条数 |", "|---|---:|"]
    for phase, count in sorted(s["migrate_adapt_by_phase"].items()):
        lines.append(f"| {phase or '(空)'} | {count} |")

    gaps = check(rows)
    lines += ["", "## 门禁结果", ""]
    if gaps:
        lines += [f"- ✗ {g}" for g in gaps]
    else:
        lines.append("- ✓ M01–M05 全过：空值 0、KEEP 均有 owner+理由、MIGRATE/ADAPT 均有开关与对拍")
    return "\n".join(lines) + "\n"


def selftest() -> int:
    rows = load()
    assert not check(rows), check(rows)

    # 负向 1：清空处置码
    broken = [dict(r) for r in rows]
    broken[0]["disposition"] = ""
    assert any("M01" in e for e in check(broken)), "空处置码必须报错"

    # 负向 2：KEEP 去掉 owner
    broken2 = [dict(r) for r in rows]
    keep_idx = next(i for i, r in enumerate(broken2) if r["disposition"] == "KEEP")
    broken2[keep_idx]["owner"] = "-"
    assert any("M02" in e for e in check(broken2)), "KEEP 缺 owner 必须报错"

    # 负向 3：DEPRECATE 没有日期
    broken3 = [dict(r) for r in rows]
    broken3[0]["disposition"] = "DEPRECATE"
    broken3[0]["reason"] = "计划下线"
    assert any("M03" in e for e in check(broken3)), "DEPRECATE 缺日期必须报错"

    # 负向 4：非法处置码
    broken4 = [dict(r) for r in rows]
    broken4[0]["disposition"] = "MAYBE"
    assert any("M05" in e for e in check(broken4)), "非法处置码必须报错"

    print("matrix_review selftest: 4 个负向用例全部按预期报错")
    return 0


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--report", action="store_true", help="输出复核报告（Markdown）")
    args = ap.parse_args(argv)

    if args.selftest:
        return selftest()

    rows = load()
    if args.report:
        sys.stdout.write(report(rows))
        return 0

    errors = check(rows)
    if args.json:
        print(json.dumps({"summary": summary(rows), "errors": errors, "ok": not errors},
                         ensure_ascii=False, indent=2))
    else:
        for e in errors:
            print(f"✗ {e}")
        if not errors:
            s = summary(rows)
            print(f"✓ 452 矩阵一致：{s['total']} 条，{s['by_disposition']}")
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
