#!/usr/bin/env python3
"""指标双跑比对：旧实现 vs 新口径。

灰度放量前必须回答"新旧算出来的数一样吗"。本工具按指标注册表声明的阈值
逐指标比对，输出可附在灰度记录后的 Markdown 报告，并以退出码阻断不合格项。

输入
----
两份 CSV（旧实现导出 / 新实现导出），列固定为：

    metricId,scope,windowStart,windowEnd,value

- `scope`：维度键，如 `province`、`gantry=G3601000101`、`station=S01`
- `value`：数值；集合类指标用 `|` 分隔的 Top-N 列表（顺序无关）
- 两侧键集合不一致即视为差异，不做"缺失当 0"处理——那会把故障伪装成一致

阈值来源
--------
`docs/unified-platform/appendix/C-指标注册表.csv` 的「阈值」列。无法识别的
阈值文本会让工具**直接失败**，而不是猜一个宽容值（04 §5：未知差异=失败）。

用法
----
    python3 tools/unified-platform/metric_diff.py \\
        --old legacy.csv --new v1.csv --out report.md

    python3 tools/unified-platform/metric_diff.py --selftest
"""

from __future__ import annotations

import argparse
import csv
import json
import re
import sys
import tempfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[2]
REGISTRY = REPO_ROOT / "docs/unified-platform/appendix/C-指标注册表.csv"

COLUMNS = ("metricId", "scope", "windowStart", "windowEnd", "value")


# --------------------------------------------------------------------------
# 阈值解析
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class Tolerance:
    """单个指标的比对规则。

    kind:
      exact    绝对差为 0（金额/笔数）
      abs      绝对差 ≤ tol（单位同指标）
      pp       百分点差 ≤ tol
      rel      相对差 ≤ tol（百分数）
      topn     Top-N 集合重合度 ≥ tol
      blocked  业务口径未定，不比对
      none     已废弃，不比对
      sla      新鲜度类，按文档节人工判定
    """

    kind: str
    tol: float = 0.0
    ref: str = ""

    @property
    def comparable(self) -> bool:
        return self.kind in ("exact", "abs", "pp", "rel", "topn")

    def describe(self) -> str:
        return {
            "exact": "绝对差 = 0",
            "abs": f"绝对差 ≤ {self.tol:g}",
            "pp": f"百分点差 ≤ {self.tol:g}",
            "rel": f"相对差 ≤ {self.tol:g}%",
            "topn": f"Top-N 重合度 ≥ {self.tol:g}",
            "blocked": "业务阻断，不比对",
            "none": "已废弃，不比对",
            "sla": f"按 {self.ref} 分级",
        }[self.kind]


def parse_rule(rule: str) -> Tolerance:
    """解析注册表「阈值规则」列。无法识别即失败，不猜宽容值。"""
    raw = (rule or "").strip()
    if not raw:
        raise ValueError("阈值规则为空")
    if raw == "exact":
        return Tolerance("exact")
    if raw == "blocked":
        return Tolerance("blocked")
    if raw == "none":
        return Tolerance("none")
    m = re.fullmatch(r"abs:([0-9.]+)", raw)
    if m:
        return Tolerance("abs", float(m.group(1)))
    m = re.fullmatch(r"pp:([0-9.]+)", raw)
    if m:
        return Tolerance("pp", float(m.group(1)))
    m = re.fullmatch(r"rel:([0-9.]+)%?", raw)
    if m:
        return Tolerance("rel", float(m.group(1)))
    m = re.fullmatch(r"topn:([0-9.]+)", raw)
    if m:
        return Tolerance("topn", float(m.group(1)))
    m = re.fullmatch(r"sla:(.+)", raw)
    if m:
        return Tolerance("sla", ref=m.group(1).strip())
    raise ValueError(f"无法识别的阈值规则: {rule!r}")


def parse_tolerance(text: str) -> Tolerance:
    """兼容路径：从人类可读的「阈值」文本推断规则（仅当没有「阈值规则」列）。"""
    raw = (text or "").strip().replace(" ", "")
    if not raw:
        raise ValueError("阈值为空")
    if raw in ("BLOCKED", "BLOCKED_BUSINESS"):
        return Tolerance("blocked")
    if raw.startswith("已废弃"):
        return Tolerance("none")
    if raw.startswith("按0"):
        return Tolerance("sla", ref="04 §5")
    if re.fullmatch(r"0差|精确0差|0分|原始万元0差|原始换算0差|与源查询0差", raw):
        return Tolerance("exact")
    m = re.fullmatch(r"Top-N集合≥([0-9.]+)%", raw)
    if m:
        return Tolerance("topn", float(m.group(1)) / 100)
    m = re.fullmatch(r"≤([0-9.]+)pp", raw)
    if m:
        return Tolerance("pp", float(m.group(1)))
    m = re.fullmatch(r"≤([0-9.]+)%", raw)
    if m:
        return Tolerance("rel", float(m.group(1)))
    m = re.fullmatch(r"≤([0-9.]+)min", raw)
    if m:
        return Tolerance("abs", float(m.group(1)))
    raise ValueError(f"无法识别的阈值: {text!r}")


def tolerance_for(row: dict[str, Any]) -> Tolerance:
    """优先读机读列；没有则回退到人类文本。"""
    if (row.get("阈值规则") or "").strip():
        return parse_rule(row["阈值规则"])
    return parse_tolerance(row.get("阈值", ""))


def load_registry(path: Path) -> dict[str, dict[str, Any]]:
    with path.open(encoding="utf-8-sig", newline="") as fh:
        rows = list(csv.DictReader(fh))
    return {r["metricId"]: r for r in rows}


# --------------------------------------------------------------------------
# 数据装载
# --------------------------------------------------------------------------


@dataclass
class Series:
    """metricId -> (scope, window) -> value。"""

    values: dict[tuple[str, str, str], str] = field(default_factory=dict)
    duplicates: list[str] = field(default_factory=list)

    def add(self, metric: str, scope: str, window: str, value: str) -> None:
        key = (metric, scope, window)
        if key in self.values:
            self.duplicates.append(f"{metric}/{scope}/{window}")
            return
        self.values[key] = value


def load_series(path: Path) -> Series:
    series = Series()
    with path.open(encoding="utf-8-sig", newline="") as fh:
        reader = csv.DictReader(fh)
        missing = [c for c in COLUMNS if c not in (reader.fieldnames or [])]
        if missing:
            raise ValueError(f"{path.name} 缺少列 {missing}")
        for row in reader:
            window = f"{row['windowStart']}~{row['windowEnd']}"
            series.add(row["metricId"], row["scope"], window, row["value"].strip())
    return series


# --------------------------------------------------------------------------
# 比对
# --------------------------------------------------------------------------


@dataclass
class Diff:
    metric: str
    scope: str
    window: str
    old: str | None
    new: str | None
    verdict: str  # PASS | FAIL | MISSING_OLD | MISSING_NEW | UNKNOWN_METRIC
    detail: str
    delta: float | None = None
    tolerance: str = ""


def _as_number(text: str | None) -> float | None:
    if text is None:
        return None
    try:
        return float(text)
    except ValueError:
        return None


def _as_set(text: str | None) -> list[str]:
    if not text:
        return []
    return [x.strip() for x in text.split("|") if x.strip()]


def compare_value(old: str | None, new: str | None, tol: Tolerance) -> tuple[str, float | None, str]:
    if tol.kind == "topn":
        a, b = _as_set(old), _as_set(new)
        if not a and not b:
            return "PASS", 1.0, "两侧均为空集"
        union = set(a) | set(b)
        overlap = len(set(a) & set(b)) / len(union) if union else 1.0
        detail = f"重合 {len(set(a) & set(b))}/{len(union)}"
        return ("PASS" if overlap >= tol.tol else "FAIL"), overlap, detail

    a, b = _as_number(old), _as_number(new)
    if a is None or b is None:
        if old == new:
            return "PASS", 0.0, "非数值且字面相同"
        return "FAIL", None, "非数值且字面不同"

    delta = b - a
    if tol.kind == "exact":
        return ("PASS" if abs(delta) < 1e-9 else "FAIL"), delta, f"差 {delta:+.6g}"
    if tol.kind in ("pp", "abs"):
        unit = "pp" if tol.kind == "pp" else ""
        return ("PASS" if abs(delta) <= tol.tol + 1e-12 else "FAIL"), delta, f"差 {delta:+.4f}{unit}"
    if tol.kind == "rel":
        base = abs(a) if abs(a) > 1e-12 else 1.0
        rel = abs(delta) / base * 100
        return ("PASS" if rel <= tol.tol + 1e-12 else "FAIL"), delta, f"相对差 {rel:.4f}%"
    raise ValueError(f"未知容差类型 {tol.kind}")


def diff_series(
    old: Series,
    new: Series,
    registry: dict[str, dict[str, Any]],
    tolerances: dict[str, Tolerance],
) -> list[Diff]:
    results: list[Diff] = []
    keys = sorted(set(old.values) | set(new.values))
    for metric, scope, window in keys:
        if metric not in registry:
            results.append(
                Diff(metric, scope, window, old.values.get((metric, scope, window)),
                     new.values.get((metric, scope, window)), "UNKNOWN_METRIC",
                     "指标未在注册表登记", tolerance="—")
            )
            continue
        tol = tolerances[metric]
        o = old.values.get((metric, scope, window))
        n = new.values.get((metric, scope, window))

        # 业务未定/已废弃/新鲜度类：不参与数值比对，但要如实记账，
        # 不能因为"不比对"就让它们从报告里消失。
        if not tol.comparable:
            verdict = {"blocked": "BLOCKED", "none": "SKIPPED", "sla": "MANUAL"}[tol.kind]
            results.append(
                Diff(metric, scope, window, o, n, verdict, tol.describe(), tolerance=tol.describe())
            )
            continue

        if o is None:
            results.append(
                Diff(metric, scope, window, None, n, "MISSING_OLD", "旧实现无此键", tolerance=tol.describe())
            )
            continue
        if n is None:
            results.append(
                Diff(metric, scope, window, o, None, "MISSING_NEW", "新实现无此键", tolerance=tol.describe())
            )
            continue
        verdict, delta, detail = compare_value(o, n, tol)
        results.append(
            Diff(metric, scope, window, o, n, verdict, detail, delta, tol.describe())
        )
    return results


# --------------------------------------------------------------------------
# 报告
# --------------------------------------------------------------------------


def render_markdown(
    diffs: list[Diff],
    old_name: str,
    new_name: str,
    duplicates: list[str],
) -> str:
    NON_BLOCKING = ("PASS", "BLOCKED", "SKIPPED", "MANUAL")
    total = len(diffs)
    passed = sum(1 for d in diffs if d.verdict == "PASS")
    failed = [d for d in diffs if d.verdict not in NON_BLOCKING]
    by_verdict: dict[str, int] = {}
    for d in diffs:
        by_verdict[d.verdict] = by_verdict.get(d.verdict, 0) + 1

    lines = [
        "# 指标双跑比对报告",
        "",
        f"- 旧实现：`{old_name}`",
        f"- 新实现：`{new_name}`",
        f"- 比对键数：**{total}**，通过 **{passed}**，不通过 **{len(failed)}**",
        f"- 结论：**{'通过' if not failed else '不通过'}**",
        "",
        "## 结果分布",
        "",
        "| 判定 | 数量 | 含义 |",
        "|---|---|---|",
    ]
    meaning = {
        "PASS": "在阈值内",
        "FAIL": "超出阈值",
        "MISSING_OLD": "旧实现缺键",
        "MISSING_NEW": "新实现缺键",
        "UNKNOWN_METRIC": "未登记指标",
        "BLOCKED": "业务口径未定，未比对",
        "SKIPPED": "已废弃，未比对",
        "MANUAL": "新鲜度类，需人工判定",
    }
    for k in ("PASS", "FAIL", "MISSING_OLD", "MISSING_NEW", "UNKNOWN_METRIC", "BLOCKED", "SKIPPED", "MANUAL"):
        if by_verdict.get(k):
            lines.append(f"| {k} | {by_verdict[k]} | {meaning[k]} |")

    if duplicates:
        lines += ["", "## 重复键（已忽略，需排查导出）", ""]
        for d in duplicates[:20]:
            lines.append(f"- `{d}`")
        if len(duplicates) > 20:
            lines.append(f"- …共 {len(duplicates)} 条")

    if failed:
        lines += [
            "",
            "## 不通过明细",
            "",
            "| 指标 | 维度 | 窗口 | 旧值 | 新值 | 差值 | 阈值 | 说明 | 判定 |",
            "|---|---|---|---|---|---|---|---|---|",
        ]
        for d in failed[:200]:
            if d.delta is None:
                delta = "—"
            elif "重合度" in d.tolerance:
                delta = f"重合率 {d.delta:.4f}"
            else:
                delta = f"{d.delta:+.6g}"
            lines.append(
                f"| `{d.metric}` | {d.scope} | {d.window} | {d.old or '—'} | "
                f"{d.new or '—'} | {delta} | {d.tolerance} | {d.detail} | {d.verdict} |"
            )
        if len(failed) > 200:
            lines.append(f"| … | | | | | | | | 共 {len(failed)} 条 |")

    lines += [
        "",
        "## 口径",
        "",
        "- 缺失键按差异计，不按 0 补齐：补齐会把「新实现漏算」伪装成「数值一致」。",
        "- 集合类指标比对 Top-N 重合度，顺序无关。",
        "- 阈值读 `appendix/C-指标注册表.csv` 的「阈值规则」列；规则缺失或无法解析时工具直接失败，不猜宽容值。",
        "- `blocked` / `none` / `sla` 类指标不参与数值比对，但在报告中单独记账，不会静默消失。",
        "",
    ]
    return "\n".join(lines)


# --------------------------------------------------------------------------
# 自检
# --------------------------------------------------------------------------


def selftest() -> int:
    """用构造数据验证四类阈值都能正确判定。"""
    registry = {
        "m.exact": {"阈值": "0 差", "阈值规则": "exact"},
        "m.pp": {"阈值": "≤0.01pp", "阈值规则": "pp:0.01"},
        "m.rel": {"阈值": "≤0.5%", "阈值规则": "rel:0.5"},
        "m.set": {"阈值": "Top-N 集合≥99%", "阈值规则": "topn:0.99"},
        "m.blocked": {"阈值": "BLOCKED", "阈值规则": "blocked"},
        "m.old": {"阈值": "已废弃，建议退役", "阈值规则": "none"},
    }
    tols = {k: tolerance_for(v) for k, v in registry.items()}

    old = Series()
    new = Series()
    rows = [
        ("m.exact", "p", "2026-12-01", "2026-12-01", "1000", "1000"),
        ("m.exact", "p", "2026-12-02", "2026-12-02", "1000", "1001"),
        ("m.pp", "p", "2026-12-01", "2026-12-01", "99.90", "99.905"),
        ("m.pp", "p", "2026-12-02", "2026-12-02", "99.90", "99.95"),
        ("m.rel", "p", "2026-12-01", "2026-12-01", "200", "201"),
        ("m.rel", "p", "2026-12-02", "2026-12-02", "200", "210"),
        ("m.set", "p", "2026-12-01", "2026-12-01", "a|b|c", "c|b|a"),
        ("m.set", "p", "2026-12-02", "2026-12-02", "a|b|c", "a|b|x"),
    ]
    for metric, scope, ws, we, o, n in rows:
        old.add(metric, scope, f"{ws}~{we}", o)
        new.add(metric, scope, f"{ws}~{we}", n)
    old.add("m.exact", "q", "2026-12-01~2026-12-01", "5")  # 新实现缺键
    old.add("m.blocked", "p", "2026-12-01~2026-12-01", "1")
    new.add("m.blocked", "p", "2026-12-01~2026-12-01", "2")  # 不比对
    old.add("m.old", "p", "2026-12-01~2026-12-01", "1")
    new.add("m.old", "p", "2026-12-01~2026-12-01", "9")  # 不比对

    diffs = diff_series(old, new, registry, tols)
    expect = {
        ("m.exact", "p", "2026-12-01~2026-12-01"): "PASS",
        ("m.exact", "p", "2026-12-02~2026-12-02"): "FAIL",
        ("m.pp", "p", "2026-12-01~2026-12-01"): "PASS",
        ("m.pp", "p", "2026-12-02~2026-12-02"): "FAIL",
        ("m.rel", "p", "2026-12-01~2026-12-01"): "PASS",
        ("m.rel", "p", "2026-12-02~2026-12-02"): "FAIL",
        ("m.set", "p", "2026-12-01~2026-12-01"): "PASS",
        ("m.set", "p", "2026-12-02~2026-12-02"): "FAIL",
        ("m.exact", "q", "2026-12-01~2026-12-01"): "MISSING_NEW",
        ("m.blocked", "p", "2026-12-01~2026-12-01"): "BLOCKED",
        ("m.old", "p", "2026-12-01~2026-12-01"): "SKIPPED",
    }
    bad = 0
    for d in diffs:
        want = expect.get((d.metric, d.scope, d.window))
        if want and d.verdict != want:
            bad += 1
            print(f"  FAIL {d.metric}/{d.scope}/{d.window} 期望 {want} 实际 {d.verdict} ({d.detail})")
    print(f"阈值判定自检: {len(expect) - bad}/{len(expect)} 通过")

    # 注册表阈值必须全部可解析
    if REGISTRY.exists():
        reg = load_registry(REGISTRY)
        unparsed = []
        for mid, row in reg.items():
            try:
                tolerance_for(row)
            except ValueError as exc:
                unparsed.append(f"{mid}: {exc}")
        if unparsed:
            bad += len(unparsed)
            for u in unparsed:
                print(f"  阈值无法解析 {u}")
        print(f"注册表阈值规则解析: {len(reg) - len(unparsed)}/{len(reg)} 通过")
    return 1 if bad else 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="指标双跑比对")
    parser.add_argument("--old", help="旧实现 CSV")
    parser.add_argument("--new", help="新实现 CSV")
    parser.add_argument("--registry", default=str(REGISTRY))
    parser.add_argument("--out", help="Markdown 报告输出路径")
    parser.add_argument("--json", action="store_true", help="输出 JSON")
    parser.add_argument("--selftest", action="store_true")
    args = parser.parse_args(argv)

    if args.selftest:
        return selftest()
    if not (args.old and args.new):
        parser.error("需要 --old 与 --new")

    registry = load_registry(Path(args.registry))
    tolerances: dict[str, Tolerance] = {}
    for mid, row in registry.items():
        try:
            tolerances[mid] = tolerance_for(row)
        except ValueError as exc:
            print(f"注册表阈值规则无法解析 {mid}: {exc}", file=sys.stderr)
            return 2

    old = load_series(Path(args.old))
    new = load_series(Path(args.new))
    diffs = diff_series(old, new, registry, tolerances)

    failed = [d for d in diffs if d.verdict not in ("PASS", "BLOCKED", "SKIPPED", "MANUAL")]

    if args.json:
        print(
            json.dumps(
                {
                    "ok": not failed,
                    "total": len(diffs),
                    "failed": len(failed),
                    "duplicates": old.duplicates + new.duplicates,
                    "diffs": [d.__dict__ for d in diffs],
                },
                ensure_ascii=False,
                indent=2,
            )
        )
    else:
        report = render_markdown(
            diffs, Path(args.old).name, Path(args.new).name, old.duplicates + new.duplicates
        )
        if args.out:
            Path(args.out).write_text(report, encoding="utf-8")
            print(f"报告已写入 {args.out}")
        else:
            print(report)

    # --json 时 stdout 必须是纯 JSON：下游用 jq/管道消费，多一行中文摘要就解析失败
    if failed:
        print(f"\n不通过 {len(failed)}/{len(diffs)} 项", file=sys.stderr)
        return 1
    print(f"全部通过 {len(diffs)} 项", file=sys.stderr if args.json else sys.stdout)
    return 0


if __name__ == "__main__":
    sys.exit(main())
