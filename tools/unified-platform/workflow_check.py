#!/usr/bin/env python3
"""CI 工作流自洽门禁（W01–W05）。

为什么需要它
------------
第五轮把 `python-suites` 加进工作流时漏了把它加进 `gate.needs`，而 gate 里照样
写着 `needs.python-suites.result`。GitHub Actions 对"未声明在 needs 里的 job"返回
空字符串，于是 `"" != "success"` 恒成立 —— gate 变成**永远红**，而且日志里只看得到
"统一平台门禁未通过"，看不出是门禁自己写错了。

同类事故还有：引用不存在的脚本路径、job 没有任何 step、gate 忘了 `if: always()`
（前置 job 失败时 gate 被 skip，分支保护停在 pending）。这些都是"门禁自己坏了"，
必须由门禁自己先发现，所以单独做一个只读 YAML 的自检。

校验项
------
W01 gate 的 needs 必须覆盖它引用的每个 `needs.<job>.result`
W02 needs 里的每个 job 必须在工作流中真实定义
W03 每个 job 至少一个 step，且每个 step 有 `run` 或 `uses`
W04 工作流里 `python tools/unified-platform/<x>.py` 引用的脚本必须存在
W05 gate 必须 `if: always()`，否则前置失败时会被 skip
W06 本目录的每个门禁脚本都必须登记在 README 的「工具清单」表里

W06 的由来：`version_check` / `model_check` / `runbook_check` / `matrix_review` /
`dr_check` / `golive_check` 六个脚本加进来时都没登记，清单表停在 v1.3 的八行。
下一个接手的人按清单找门禁，会以为这六个不存在。

用法
----
    python tools/unified-platform/workflow_check.py
    python tools/unified-platform/workflow_check.py --selftest   # 负向自检
"""

from __future__ import annotations

import argparse
import re
from pathlib import Path
from typing import Any

import yaml

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / ".github/workflows/unified-platform-spec.yml"
TOOLS_README = ROOT / "tools/unified-platform/README.md"
TOOL_DIR = ROOT / "tools/unified-platform"
GATE_JOB = "gate"

# 目录里的库模块/样本源不算"门禁脚本"，不要求在清单表里出现
NOT_A_GATE = {"jcs.py", "negative_cases.py", "gen_metric_fixtures.py"}

# gate 的汇总步骤里形如 `${{ needs.python-suites.result }}`
NEEDS_REF = re.compile(r"needs\.([A-Za-z0-9_-]+)\.result")
# 形如 `python tools/unified-platform/golive_check.py`
SCRIPT_REF = re.compile(r"\bpython3?\s+(tools/unified-platform/[A-Za-z0-9_./-]+\.py)")


def load(text: str | None = None) -> dict[str, Any]:
    if text is None:
        return yaml.safe_load(WORKFLOW.read_text(encoding="utf-8"))
    return yaml.safe_load(text)


def _steps(job: dict[str, Any]) -> list[dict[str, Any]]:
    steps = job.get("steps")
    return steps if isinstance(steps, list) else []


def check_text(text: str) -> list[str]:
    doc = load(text) or {}
    jobs: dict[str, Any] = doc.get("jobs") or {}
    errors: list[str] = []

    gate = jobs.get(GATE_JOB)
    if not isinstance(gate, dict):
        return [f"W01 工作流缺少 `{GATE_JOB}` job：分支保护指向的检查不存在"]

    declared = gate.get("needs") or []
    if isinstance(declared, str):
        declared = [declared]
    declared = list(declared)

    referenced: list[str] = []
    for job in jobs.values():
        for step in _steps(job if isinstance(job, dict) else {}):
            blob = "\n".join(str(v) for v in step.values())
            referenced.extend(NEEDS_REF.findall(blob))

    for name in sorted(set(referenced)):
        if name not in declared:
            errors.append(
                f"W01 `{GATE_JOB}` 引用了 needs.{name}.result，但 needs 里没声明 {name}"
                "（未声明的 need 取值为空字符串，会让 gate 恒红）"
            )

    for name in declared:
        if name not in jobs:
            errors.append(f"W02 `{GATE_JOB}` 的 needs 声明了不存在的 job：{name}")

    for name, job in jobs.items():
        if not isinstance(job, dict):
            continue
        steps = _steps(job)
        if not steps:
            errors.append(f"W03 job `{name}` 没有任何 step")
            continue
        for idx, step in enumerate(steps, start=1):
            if "run" not in step and "uses" not in step:
                errors.append(f"W03 job `{name}` 第 {idx} 个 step 既没有 run 也没有 uses")

    for name, job in jobs.items():
        if not isinstance(job, dict):
            continue
        for step in _steps(job):
            blob = "\n".join(str(v) for v in step.values())
            for rel in SCRIPT_REF.findall(blob):
                if not (ROOT / rel).exists():
                    errors.append(f"W04 job `{name}` 引用了不存在的脚本：{rel}")

    if str(gate.get("if", "")).strip() != "always()":
        errors.append("W05 `gate` 必须写 `if: always()`，否则前置 job 失败时它会被 skip")

    errors.extend(_check_tools_index())

    return errors


def _check_tools_index() -> list[str]:
    """W06：门禁脚本与 README 工具清单表双向一致。"""

    if not TOOLS_README.exists():
        return ["W06 缺少 tools/unified-platform/README.md，工具清单无从校验"]
    text = TOOLS_README.read_text(encoding="utf-8")
    listed = set(re.findall(r"^\| `([A-Za-z0-9_]+\.py)`", text, re.M))
    all_scripts = {p.name for p in TOOL_DIR.glob("*.py") if not p.name.startswith("_")}
    must_list = all_scripts - NOT_A_GATE
    errors = [f"W06 门禁脚本未登记在 README 工具清单：{n}" for n in sorted(must_list - listed)]
    errors += [f"W06 README 工具清单里有不存在的脚本：{n}" for n in sorted(listed - all_scripts)]
    return errors


def check() -> list[str]:
    return check_text(WORKFLOW.read_text(encoding="utf-8"))


def selftest() -> int:
    original = WORKFLOW.read_text(encoding="utf-8")
    assert check_text(original) == [], f"当前工作流应当自洽，实际报错：{check_text(original)}"

    # 负向 1：把 python-suites 从 needs 里摘掉（第五轮真实踩过的坑）
    broken = original.replace(
        "needs: [spec-lint, contracts, migrations, toolchain-tests, lakehouse, python-suites, ddl-harness]",
        "needs: [spec-lint, contracts, migrations, toolchain-tests, lakehouse, ddl-harness]",
        1,
    )
    assert broken != original, "负向 1 构造失败：没找到 needs 行"
    assert any("W01" in e for e in check_text(broken)), "W01 未按预期报错"

    # 负向 2：needs 指向不存在的 job
    broken2 = original.replace("toolchain-tests, lakehouse", "toolchain-tests, lakehouse-x", 1)
    assert any("W02" in e for e in check_text(broken2)), "W02 未按预期报错"

    # 负向 3：删掉 gate 的 if: always()
    broken3 = original.replace("    if: always()\n    steps:\n      - name: 汇总", "    steps:\n      - name: 汇总", 1)
    assert broken3 != original, "负向 3 构造失败：没找到 gate 的 if"
    assert any("W05" in e for e in check_text(broken3)), "W05 未按预期报错"

    # 负向 4：引用不存在的门禁脚本
    broken4 = original.replace(
        "python tools/unified-platform/golive_check.py",
        "python tools/unified-platform/no_such_gate.py",
        1,
    )
    assert any("W04" in e for e in check_text(broken4)), "W04 未按预期报错"

    # 负向 5：清单表漏登记一个门禁脚本
    readme = TOOLS_README.read_text(encoding="utf-8")
    broken5 = readme.replace("| `workflow_check.py` |", "| `workflow_check_x.py` |", 1)
    assert broken5 != readme, "负向 5 构造失败：没找到清单行"
    orig = TOOLS_README.read_text(encoding="utf-8")
    TOOLS_README.write_text(broken5, encoding="utf-8")
    try:
        caught = [e for e in check_text(original) if "W06" in e]
    finally:
        TOOLS_README.write_text(orig, encoding="utf-8")
    assert caught, "W06 未按预期报错"

    print("workflow_check selftest: 5 个负向用例全部按预期报错")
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
        doc = load()
        jobs = list((doc.get("jobs") or {}))
        print(
            f"✓ 工程门禁自洽：{len(jobs)} 个 job，gate 的 needs 覆盖全部引用，"
            "工具清单与脚本一一对应"
        )
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
