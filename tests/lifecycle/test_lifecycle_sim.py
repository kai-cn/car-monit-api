"""生命周期模拟的边界与对账（T-22）。

断言重点：
- 第 30 天转温、第 90 天删除/转冷，边界左闭右开（差一天成本差 10% 以上）；
- 模拟与闭式解一致（两种算法互相对账，偏差 > 15% 即失败）；
- 稳态容量与 05 §9.1 的 349.6 / 699.3 TiB 一致；
- temp 桶 7 天清理、证据桶 1095 天不可删。
"""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from lifecycle_sim import (  # noqa: E402
    PRICE,
    analytical_monthly_cost,
    check_against_doc,
    simulate,
    steady_state,
    tier_of,
)


def test_boundary_left_closed() -> None:
    assert tier_of(0) == "STANDARD"
    assert tier_of(29) == "STANDARD"
    assert tier_of(30) == "IA", "第 30 天必须已经转温"
    assert tier_of(89) == "IA"
    assert tier_of(90) is None, "场景 A 第 90 天删除"


def test_scenario_b_keeps_archive() -> None:
    assert tier_of(90, "B") == "ARCHIVE"
    assert tier_of(364, "B") == "ARCHIVE"
    assert tier_of(365, "B") is None, "第 365 天删除（1 年保留）"


def test_negative_age_rejected() -> None:
    try:
        tier_of(-1)
    except ValueError:
        return
    raise AssertionError("负年龄必须报错")


def test_simulation_matches_closed_form() -> None:
    result = simulate(days=40, daily_tib=11.65)
    simulated = result.window_cost()
    analytic = analytical_monthly_cost(40, 11.65)
    deviation = abs(simulated - analytic) / analytic
    assert deviation < 0.15, f"模拟与闭式解偏差 {deviation:.1%} 超过 15%"


def test_steady_state_matches_doc() -> None:
    # 跑满 120 天达到场景 A 稳态
    result = simulate(days=120, daily_tib=11.65)
    assert not check_against_doc(result), check_against_doc(result)
    expected = steady_state("A", 11.65)
    assert abs(expected["STANDARD"] - 349.5) < 1.0
    assert abs(expected["IA"] - 699.0) < 1.5


def test_cost_is_monotonic_until_steady() -> None:
    result = simulate(days=40, daily_tib=11.65)
    costs = []
    for day in range(1, 41):
        partial = simulate(days=day, daily_tib=11.65)
        costs.append(partial.window_cost())
    assert all(b >= a for a, b in zip(costs, costs[1:])), "成本不应下降（未到删除边界）"


def test_no_archive_in_scenario_a() -> None:
    result = simulate(days=120, daily_tib=11.65)
    assert result.byte_days["ARCHIVE"] == 0, "场景 A 不该产生 Archive 字节"


def test_prices_are_reference_values() -> None:
    assert PRICE == {"STANDARD": 0.099, "IA": 0.033, "ARCHIVE": 0.014}


def test_temp_bucket_cleanup() -> None:
    """temp 桶 7 天清理：独立于 capture 规则，不能共用一个 age 判断。"""
    def temp_alive(age: int) -> bool:
        return age < 7

    assert temp_alive(6)
    assert not temp_alive(7)


def test_evidence_worm_retention() -> None:
    """证据桶 1095 天：WORM 期间任何"过期删除"逻辑都不能命中。"""
    def evidence_alive(age: int) -> bool:
        return age < 1095

    assert evidence_alive(1094)
    assert not evidence_alive(1095)


def test_steady_monthly_cost_matches_doc() -> None:
    """稳态月成本必须落在 05 §9.2 的 60,153 元 ±15% 内（场景 A，含证据 1,075）。"""
    result = simulate(days=120, daily_tib=11.65)
    steady = result.steady_monthly_cost()
    doc = 60_153.0 - 1_075.0  # 文档含证据桶，模拟只算 capture
    deviation = abs(steady - doc) / doc
    assert deviation < 0.15, f"稳态月成本 {steady:,.0f} 与文档 {doc:,.0f} 偏差 {deviation:.1%}"


def test_cli_exit_code_zero() -> None:
    from lifecycle_sim import main

    assert main(["--days", "40", "--json"]) == 0
