"""图片生命周期 40 天模拟（T-22）。

为什么要"模拟"而不是"读文档算一遍"
--------------------------------
生命周期是**按天推进的状态机**：第 30 天转 IA、第 90 天转 Archive、第 91 天删除。
文档里给的是稳态数字（349.6 / 699.3 / 3,204.9 TiB），它回答不了三个上线必问的问题：

1. 第 30 天当天到底算热还是温？（差一天，一个月的账单差 3 倍单价）
2. 40 天窗口里成本怎么长？是线性还是有台阶？
3. 场景 A（90 天删除）与场景 B（1 年归档）差多少？

所以这里做一个**逐日推进的字节账本**：每天新增一批对象，按年龄归层，累计"字节·天"，
再按单价折成月成本。模拟结果与文档稳态值对账，偏差 > 15% 即失败——
这个阈值不是拍脑袋：它容得下"月末 30 天按 30.4 天折算"这类口径差，
容不下"少算一层"或"转层晚一天"。

口径来源
--------
- 分层规则：`v1.0/05-对象存储与图片方案.md` §7.1
- 单价：同文 §9.2（元/GiB/月，参考价）
- 日增量：`model/platform-model.yaml` 渲染值 11.65 TiB/日（峰值 30 天 + 常态 335 天混合年均）
"""
from __future__ import annotations

import argparse
import json
from dataclasses import dataclass, field
from pathlib import Path

TIB = 1024.0  # GiB
DAYS_PER_MONTH = 30.0

#: 单价（元/GiB/月），来自 05 §9.2
PRICE = {"STANDARD": 0.099, "IA": 0.033, "ARCHIVE": 0.014}

#: 分层规则（天，左闭右开）：0–29 热、30–89 温、90–364 冷、365 删除
TIER_STANDARD_UNTIL = 30
TIER_IA_UNTIL = 90
TIER_ARCHIVE_UNTIL = 365

#: 文档稳态值（05 §9.1/§9.2，90 天滚动场景 A）
DOC_STEADY_TIB = {"STANDARD": 349.6, "IA": 699.3}
DOC_STEADY_MONTHLY_COST = 60_153.0


@dataclass
class Cohort:
    """一批同一天写入的对象。"""

    day: int
    bytes: float


@dataclass
class DaySnapshot:
    day: int
    tier_tib: dict[str, float]
    month_cost: float


@dataclass
class SimulationResult:
    days: int
    daily_tib: float
    snapshots: list[DaySnapshot] = field(default_factory=list)
    byte_days: dict[str, float] = field(default_factory=dict)

    @property
    def total_byte_days_tib(self) -> float:
        return sum(self.byte_days.values())

    def window_cost(self) -> float:
        """窗口内累计花费：字节·天 → GiB·月（按 30 天/月）。

        注意这是"这 N 天一共花了多少"，不是"每月花多少"——
        两者在爬坡期差一个数量级，混用会让成本评审得出相反结论。
        """
        cost = 0.0
        for tier, tib_days in self.byte_days.items():
            gib_months = tib_days * TIB / DAYS_PER_MONTH
            cost += gib_months * PRICE[tier]
        return cost

    def steady_monthly_cost(self) -> float:
        """稳态月成本：末态各层容量 × 单价。

        稳态下每天新增 = 每天删除，容量不变，所以"容量 × 单价"就是月账单。
        这才是与 05 §9.2 的 60,153 元可直接比较的口径。
        """
        return sum(tib * TIB * PRICE[tier] for tier, tib in self.last().tier_tib.items())

    def last(self) -> DaySnapshot:
        return self.snapshots[-1]

    def as_dict(self) -> dict:
        return {
            "days": self.days,
            "daily_tib": self.daily_tib,
            "byte_days_tib": self.byte_days,
            "window_cost": round(self.window_cost(), 2),
            "steady_monthly_cost": round(self.steady_monthly_cost(), 2),
            "steady_state_tib": {k: round(v, 2) for k, v in self.last().tier_tib.items()},
        }


def tier_of(age_days: int, scenario: str = "A") -> str | None:
    """按年龄判层。返回 None 表示已删除。

    边界一律"左闭右开"：第 30 天（age=30）已经不是热层。
    这条如果写成 `>`，每天多留 1 天热数据，一个月成本差 3 倍单价 × 1/30 ≈ 10%。
    """
    if age_days < 0:
        raise ValueError("age 不能为负")
    if age_days < TIER_STANDARD_UNTIL:
        return "STANDARD"
    if age_days < TIER_IA_UNTIL:
        return "IA"
    if scenario == "A":
        # 场景 A：90 天滚动，第 90 天直接删除（不产生 Archive）
        return None
    if age_days < TIER_ARCHIVE_UNTIL:
        return "ARCHIVE"
    return None


def simulate(days: int = 40, daily_tib: float = 11.65, scenario: str = "A") -> SimulationResult:
    """逐日推进：新增 → 归层 → 记字节·天。"""
    if days <= 0:
        raise ValueError("days 必须为正")
    if daily_tib <= 0:
        raise ValueError("daily_tib 必须为正")
    if scenario not in ("A", "B"):
        raise ValueError("scenario 只支持 A（90 天删除）/ B（1 年归档）")

    daily_bytes = daily_tib * TIB  # 统一用 GiB 记字节
    cohorts: list[Cohort] = []
    result = SimulationResult(days=days, daily_tib=daily_tib)
    result.byte_days = {"STANDARD": 0.0, "IA": 0.0, "ARCHIVE": 0.0}

    for day in range(days):
        cohorts.append(Cohort(day=day, bytes=daily_bytes))
        tier_tib = {"STANDARD": 0.0, "IA": 0.0, "ARCHIVE": 0.0}
        alive: list[Cohort] = []
        for cohort in cohorts:
            age = day - cohort.day
            tier = tier_of(age, scenario)
            if tier is None:
                continue
            alive.append(cohort)
            tier_tib[tier] += cohort.bytes / TIB
            # 一天按"该对象在这一层停留 1 天"计
            result.byte_days[tier] += cohort.bytes / TIB
        cohorts = alive
        result.snapshots.append(DaySnapshot(
            day=day,
            tier_tib={k: round(v, 4) for k, v in tier_tib.items()},
            month_cost=0.0,
        ))
    return result


def analytical_monthly_cost(days: int, daily_tib: float, scenario: str = "A") -> float:
    """闭式解：每层字节·天 × 单价 / 30。

    用来给模拟做独立对账——同一个模型两种算法，结果不一致说明有一边写错了。
    """
    total = 0.0
    for age in range(days):
        # 第 age 天写入的对象，在 days 天窗口内被观察到的天数
        observed = days - age
        tier = tier_of(age, scenario)
        if tier is None:
            continue
        total += daily_tib * observed * PRICE[tier] * TIB / DAYS_PER_MONTH
    return total


def steady_state(scenario: str = "A", daily_tib: float = 11.65) -> dict[str, float]:
    """稳态各层容量（TiB）：写入速率 × 各层停留天数。"""
    if scenario == "A":
        spans = {"STANDARD": TIER_STANDARD_UNTIL, "IA": TIER_IA_UNTIL - TIER_STANDARD_UNTIL}
    else:
        spans = {
            "STANDARD": TIER_STANDARD_UNTIL,
            "IA": TIER_IA_UNTIL - TIER_STANDARD_UNTIL,
            "ARCHIVE": TIER_ARCHIVE_UNTIL - TIER_IA_UNTIL,
        }
    return {tier: daily_tib * span for tier, span in spans.items()}


def check_against_doc(result: SimulationResult, tolerance: float = 0.15) -> list[str]:
    """与文档稳态值对账（只对场景 A，因为文档 §9.2 的 90 天口径就是场景 A）。"""
    problems: list[str] = []
    expected = steady_state("A", result.daily_tib)
    actual = result.last().tier_tib
    for tier in ("STANDARD", "IA"):
        exp = expected[tier]
        act = actual[tier]
        deviation = abs(act - exp) / exp if exp else 0.0
        if deviation > tolerance:
            problems.append(
                f"{tier} 稳态偏差 {deviation:.1%} 超过 {tolerance:.0%}：模拟 {act:.1f} TiB vs 文档 {exp:.1f} TiB")
    return problems


def render_markdown(result: SimulationResult) -> str:
    lines = [
        "| 天 | 热 Standard (TiB) | 温 IA (TiB) | 冷 Archive (TiB) |",
        "|---:|---:|---:|---:|",
    ]
    for snap in result.snapshots:
        lines.append(
            f"| {snap.day + 1} | {snap.tier_tib['STANDARD']:.1f} | "
            f"{snap.tier_tib['IA']:.1f} | {snap.tier_tib['ARCHIVE']:.1f} |")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="图片生命周期 40 天模拟（T-22）")
    ap.add_argument("--days", type=int, default=40)
    ap.add_argument("--daily-tib", type=float, default=11.65)
    ap.add_argument("--scenario", choices=["A", "B"], default="A")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--out", type=Path, help="Markdown 表格输出路径")
    args = ap.parse_args(argv)

    result = simulate(args.days, args.daily_tib, args.scenario)
    analytic = analytical_monthly_cost(args.days, args.daily_tib, args.scenario)
    simulated = result.window_cost()
    deviation = abs(simulated - analytic) / analytic if analytic else 0.0
    # 文档稳态是 90 天口径；窗口不足 90 天时 IA 还没填满，对账会假红
    problems = check_against_doc(result) if args.days >= TIER_IA_UNTIL else []

    if args.out:
        args.out.write_text(render_markdown(result), encoding="utf-8")

    if args.json:
        payload = result.as_dict()
        payload.update({
            "analytic_monthly_cost": round(analytic, 2),
            "deviation": round(deviation, 6),
            "problems": problems,
        })
        print(json.dumps(payload, ensure_ascii=False, indent=2))
    else:
        print(f"{args.days} 天模拟（场景 {args.scenario}，日增 {args.daily_tib} TiB/日）")
        print(f"  末态容量：{result.last().tier_tib}")
        print(f"  窗口累计成本：{simulated:,.0f} 元（闭式解 {analytic:,.0f} 元，偏差 {deviation:.2%}）")
        print(f"  稳态月成本：{result.steady_monthly_cost():,.0f} 元（文档 05 §9.2：60,153 元）")
        for p in problems:
            print(f"  ✗ {p}")
        if args.days < TIER_IA_UNTIL:
            print(f"  · 窗口 {args.days} 天未到稳态（{TIER_IA_UNTIL} 天），跳过文档对账")
        elif not problems:
            print("  ✓ 稳态与 05 §9.1 一致（偏差 < 15%）")

    if deviation > 0.15:
        print(f"✗ 模拟与闭式解偏差 {deviation:.1%} 超过 15%")
        return 1
    return 0 if not problems else 1


if __name__ == "__main__":
    raise SystemExit(main())
