"""T1–T12 场景定义与本地微基准的测试（T-19）。

三类断言：
1. 场景表与规格文档**逐字一致**（防止有人改了代码里的阈值让门禁变绿）；
2. 本地只认领 T4/T5/T7，其余必须标 NOT_RUN（防止拿微基准冒充现网）；
3. 报告必须包含机器规格、原始数字、免责声明（"禁止只写通过"）。
"""
from __future__ import annotations

import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))

import bench  # noqa: E402
from scenarios import BY_ID, SCENARIOS, local_benchmarks, spec_rows, validate  # noqa: E402


def test_twelve_scenarios() -> None:
    assert [s.id for s in SCENARIOS] == [f"T{i}" for i in range(1, 13)]


def test_scenarios_match_spec_document() -> None:
    assert not validate(), validate()


def test_spec_has_all_rows() -> None:
    assert set(spec_rows()) == set(BY_ID)


def test_only_local_scenarios_claimed() -> None:
    assert set(local_benchmarks()) == {"T4", "T5", "T7"}


def test_payload_marks_remote_scenarios_not_run() -> None:
    payload = bench.run_all()
    status = {s["id"]: s["status"] for s in payload["scenarios"]}
    assert status["T4"] == "LOCAL_MICRO"
    for sid in ("T1", "T2", "T3", "T8", "T9", "T10", "T11", "T12", "T6"):
        assert status[sid] == "NOT_RUN", f"{sid} 不能在本地被认领"
        assert payload["scenarios"][int(sid[1:]) - 1]["reason"]


def test_results_have_raw_numbers() -> None:
    payload = bench.run_all()
    assert len(payload["results"]) == 3
    for r in payload["results"]:
        assert r["ops_per_second"] > 0
        assert r["p95_ms"] >= r["p50_ms"]
        assert r["iterations"] > 0


def test_markdown_contains_required_fields() -> None:
    md = bench.render_markdown(bench.run_all())
    for keyword in ("机器规格", "原始结果", "ops/s", "P95", "不是压测报告", "NOT_RUN"):
        assert keyword in md, f"报告缺少 {keyword}"


def test_cli_writes_file(tmp_path: Path) -> None:
    out = tmp_path / "bench.md"
    assert bench.main(["--out", str(out)]) == 0
    text = out.read_text(encoding="utf-8")
    assert "容量压测本地微基准" in text


def test_thresholds_not_weakened() -> None:
    """阈值是验收线，不能为了"达标"改小数字。"""
    assert BY_ID["T4"].metric.startswith("P95 ≤200ms")
    assert BY_ID["T4"].threshold == "错误率 <0.1%"
    assert BY_ID["T7"].threshold.startswith("≤30min")
    assert BY_ID["T3"].workload == "50k/s × 5min"
    assert BY_ID["T2"].workload == "1 亿/日回放"


def test_no_scenario_without_environment() -> None:
    for s in SCENARIOS:
        assert s.environment.strip(), f"{s.id} 缺少所需环境说明"
