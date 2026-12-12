#!/usr/bin/env python3
"""T-14 门禁：每个 metricId 三组双跑夹具，判定必须与 manifest 一致。

为什么不是"跑一遍工具不报错就行"
--------------------------------
`metric_diff` 的默认行为是"没有差异就通过"。如果夹具本身造得没差异，
或者工具退化成永远 PASS，门禁照样绿。所以这里三层断言：

1. **覆盖**：注册表 35 个 metricId 一个不能少，每个都要有三组场景；
2. **判定**：`same`/`within` 必须 PASS，`beyond` 必须 FAIL，且 FAIL 的指标就是
   manifest 里点名的那些——不是"随便红了几条"；
3. **反证**：把 `within` 的旧值手动改坏，工具必须立刻报差异（证明第 2 条不是空转）。
"""

from __future__ import annotations

import csv
import json
import subprocess
import sys
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[3]
TOOLS = REPO_ROOT / "tools" / "unified-platform"
FIXTURES = Path(__file__).resolve().parent / "fixtures" / "metrics"
MANIFEST = FIXTURES / "manifest.json"
SCENARIOS = ("same", "within", "beyond")

sys.path.insert(0, str(TOOLS))

import metric_diff as md  # noqa: E402


def _manifest() -> dict:
    return json.loads(MANIFEST.read_text(encoding="utf-8"))


def _diffs(scenario: str) -> list[md.Diff]:
    registry = md.load_registry(md.REGISTRY)
    tolerances = {mid: md.tolerance_for(row) for mid, row in registry.items()}
    old = md.load_series(FIXTURES / f"{scenario}.old.csv")
    new = md.load_series(FIXTURES / f"{scenario}.new.csv")
    return md.diff_series(old, new, registry, tolerances)


def test_every_registry_metric_has_three_scenarios() -> None:
    registry = md.load_registry(md.REGISTRY)
    manifest = _manifest()["metrics"]

    missing = sorted(set(registry) - set(manifest))
    assert not missing, f"以下指标没有夹具：{missing}"
    extra = sorted(set(manifest) - set(registry))
    assert not extra, f"夹具里有注册表已删的指标（先跑 gen_metric_fixtures.py）：{extra}"

    for metric_id, entry in manifest.items():
        assert set(entry["scenarios"]) == set(SCENARIOS), f"{metric_id} 场景不全"
        assert entry["rule"] == md.tolerance_for(registry[metric_id]).kind, f"{metric_id} 规则漂移"


@pytest.mark.parametrize("scenario", SCENARIOS)
def test_verdicts_match_manifest(scenario: str) -> None:
    expected = _manifest()["metrics"]
    diffs = _diffs(scenario)
    assert diffs, f"{scenario} 场景没有比对结果"

    seen: dict[str, set[str]] = {}
    for diff in diffs:
        seen.setdefault(diff.metric, set()).add(diff.verdict)

    problems = []
    for metric_id, entry in expected.items():
        want = entry["scenarios"][scenario]
        got = seen.get(metric_id, set())
        if got != {want}:
            problems.append(f"{metric_id}: 期望 {want}，实际 {sorted(got)}")
    assert not problems, f"{scenario} 场景判定不符：\n" + "\n".join(problems)


def test_beyond_scenario_is_blocking_via_cli() -> None:
    completed = subprocess.run(
        [sys.executable, str(TOOLS / "metric_diff.py"),
         "--old", str(FIXTURES / "beyond.old.csv"),
         "--new", str(FIXTURES / "beyond.new.csv"), "--json"],
        capture_output=True, text=True, timeout=120,
    )
    assert completed.returncode == 1, f"超阈值场景必须阻断，实际 rc={completed.returncode}"
    payload = json.loads(completed.stdout)
    assert payload["ok"] is False
    failed_metrics = {d["metric"] for d in payload["diffs"] if d["verdict"] == "FAIL"}
    assert len(failed_metrics) == 30, f"应有 30 个指标判 FAIL，实际 {len(failed_metrics)}"
    assert "不通过" in completed.stderr


def test_within_scenario_passes_via_cli() -> None:
    completed = subprocess.run(
        [sys.executable, str(TOOLS / "metric_diff.py"),
         "--old", str(FIXTURES / "within.old.csv"),
         "--new", str(FIXTURES / "within.new.csv"), "--json"],
        capture_output=True, text=True, timeout=120,
    )
    assert completed.returncode == 0, completed.stderr
    payload = json.loads(completed.stdout)
    assert payload["ok"] is True
    assert not [d for d in payload["diffs"] if d["verdict"] in ("FAIL", "MISSING_OLD", "MISSING_NEW")]


def test_broken_fixture_is_detected(tmp_path: Path) -> None:
    """把 within 的旧值改坏一个，工具必须报差异——否则前面几条断言没有意义。"""

    rows = list(csv.DictReader((FIXTURES / "within.old.csv").open(encoding="utf-8", newline="")))
    target = next(r for r in rows if r["metricId"] == "highway.overview.total_flow")
    target["value"] = str(int(float(target["value"])) + 999)

    broken = tmp_path / "broken.old.csv"
    with broken.open("w", encoding="utf-8", newline="") as fh:
        writer = csv.DictWriter(fh, fieldnames=list(rows[0].keys()))
        writer.writeheader()
        writer.writerows(rows)

    registry = md.load_registry(md.REGISTRY)
    tolerances = {mid: md.tolerance_for(row) for mid, row in registry.items()}
    diffs = md.diff_series(md.load_series(broken), md.load_series(FIXTURES / "within.new.csv"),
                           registry, tolerances)
    broken_metrics = {d.metric for d in diffs if d.verdict == "FAIL"}
    assert broken_metrics == {"highway.overview.total_flow"}, broken_metrics


@pytest.mark.parametrize("scenario", SCENARIOS)
def test_non_comparable_metrics_are_accounted(scenario: str) -> None:
    """blocked/none/sla 不比对，但必须逐条出现在结果里，不能被静默丢弃。"""

    expected = _manifest()["metrics"]
    diffs = _diffs(scenario)
    for metric_id, entry in expected.items():
        if entry["rule"] not in ("blocked", "none", "sla"):
            continue
        rows = [d for d in diffs if d.metric == metric_id]
        assert rows, f"{metric_id} 从报告里消失了"
        assert {d.verdict for d in rows} == {entry["scenarios"][scenario]}
