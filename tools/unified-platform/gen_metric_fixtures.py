#!/usr/bin/env python3
"""为注册表里每个 metricId 生成三组双跑夹具（T-14）。

为什么是"三组"而不是"一组"
--------------------------
只造"新旧相等"的夹具，`metric_diff` 只要永远返回 PASS 也能过——门禁就空转了。
所以每个指标都要有：

| 场景 | 期望 | 证明什么 |
|---|---|---|
| `same` | PASS | 完全一致的输入不会被误判 |
| `within` | PASS | 阈值内的差异（含纯格式差异）不制造假差异 |
| `beyond` | FAIL | 真差异必须被抓住，且卡在该指标自己的规则上 |

`blocked` / `none` / `sla` 类指标不参与数值比对，三个场景分别记 `BLOCKED` /
`SKIPPED` / `MANUAL`：**不比对 ≠ 不记账**，报告里必须看得见它们。

产物（不要手改，改生成器）
--------------------------
    tests/fixtures/metrics/{same,within,beyond}.{old,new}.csv
    tests/fixtures/metrics/manifest.json

用法
----
    python3 tools/unified-platform/gen_metric_fixtures.py
"""

from __future__ import annotations

import csv
import json
import sys
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parent))

import metric_diff as md  # noqa: E402

FIXTURES = Path(__file__).resolve().parent / "tests" / "fixtures" / "metrics"
COLUMNS = ("metricId", "scope", "windowStart", "windowEnd", "value")
WINDOWS = (("2026-12-01", "2026-12-01"), ("2026-12-02", "2026-12-02"))
SCOPE = "province"
BASE = 1000.0
SET_SIZE = 200


def _fmt(value: float) -> str:
    """整数值不带小数点，其余保留 6 位——顺带覆盖"1000 vs 1000.0"这类格式差异。"""

    if abs(value - round(value)) < 1e-9:
        return str(int(round(value)))
    return f"{value:.6f}".rstrip("0").rstrip(".")


def _topn_pair(tol: float, *, same: bool, beyond: bool) -> tuple[str, str]:
    """构造两组 Top-N 集合，按 Jaccard 重合度精确卡在阈值两侧。

    重合度 = (N-k)/(N+k)，k 为被替换的元素个数。取满足条件的最小/最大 k，
    避免"刚好压线"的浮点误差把夹具变成随机结果。
    """

    items = [f"s{i:03d}" for i in range(SET_SIZE)]
    old = items
    if same:
        return "|".join(old), "|".join(reversed(old))

    candidates = range(1, SET_SIZE)
    chosen = None
    for k in candidates:
        overlap = (SET_SIZE - k) / (SET_SIZE + k)
        if beyond and overlap < tol:
            chosen = k
            break
        if not beyond and overlap >= tol:
            chosen = k  # 继续找更大的 k，取"仍在阈值内的最大差异"
    if chosen is None:
        chosen = SET_SIZE if beyond else 0
    new = items[:-chosen] + [f"x{i:03d}" for i in range(chosen)] if chosen else items
    return "|".join(old), "|".join(new)


def _values(kind: str, tol: float, scenario: str) -> tuple[str, str]:
    """返回 (旧值, 新值)。scenario ∈ {same, within, beyond}。"""

    if kind == "topn":
        return _topn_pair(tol, same=(scenario == "same"), beyond=(scenario == "beyond"))

    # 百分比类指标的取值要像百分比（99.9），否则夹具读起来像笔数，容易误导排查的人
    base = 99.9 if kind == "pp" else BASE

    if kind in ("blocked", "none", "sla"):
        # 不比对类：两值故意不同，验证"不比对但仍然记账"
        return _fmt(base), _fmt(base * 1.5)

    if scenario == "same":
        return _fmt(base), _fmt(base)
    if scenario == "within":
        if kind == "exact":
            return _fmt(base), f"{base:.1f}"  # 1000 vs 1000.0：格式差异，不是数值差异
        if kind in ("abs", "pp"):
            return _fmt(base), _fmt(base + tol * 0.5)
        if kind == "rel":
            return _fmt(base), _fmt(base * (1 + tol / 200.0))
    else:  # beyond
        if kind == "exact":
            return _fmt(base), _fmt(base + 1)
        if kind in ("abs", "pp"):
            return _fmt(base), _fmt(base + tol * 2 + 0.001)
        if kind == "rel":
            return _fmt(base), _fmt(base * (1 + tol * 3 / 100.0))
    raise ValueError(f"未覆盖的组合: kind={kind} scenario={scenario}")


def build(registry: dict[str, dict[str, Any]]) -> tuple[dict[str, list[dict[str, str]]], dict[str, Any]]:
    """生成三对 CSV 的行，以及 manifest。"""

    rows: dict[str, list[dict[str, str]]] = {s: [] for s in ("same", "within", "beyond")}
    manifest: dict[str, Any] = {"version": 1, "metrics": {}}

    for metric_id in sorted(registry):
        tol = md.tolerance_for(registry[metric_id])
        entry: dict[str, Any] = {"rule": tol.kind, "scenarios": {}}
        for scenario in ("same", "within", "beyond"):
            if tol.kind in ("blocked", "none", "sla"):
                verdict = {"blocked": "BLOCKED", "none": "SKIPPED", "sla": "MANUAL"}[tol.kind]
            else:
                verdict = "PASS" if scenario != "beyond" else "FAIL"
            entry["scenarios"][scenario] = verdict

            for index, (start, end) in enumerate(WINDOWS):
                old_value, new_value = _values(tol.kind, tol.tol, scenario)
                if index == 1:
                    # 第二个窗口换个量级，避免"只有一个窗口"掩盖按窗口比对的问题；
                    # 集合类不缩放（缩放会改变重合度语义），换个前缀即可。
                    old_value = _shift(old_value, 2.0)
                    new_value = _shift(new_value, 2.0)
                rows[scenario].append({
                    "metricId": metric_id, "scope": SCOPE,
                    "windowStart": start, "windowEnd": end,
                    "old": old_value, "new": new_value,
                })
        manifest["metrics"][metric_id] = entry
    return rows, manifest


def _shift(value: str, factor: float) -> str:
    """把值放大若干倍；集合类保持原样（换前缀会让两侧重合度变成 0）。"""

    if "|" in value:
        return value
    try:
        return _fmt(float(value) * factor)
    except ValueError:
        return value


def write(rows: dict[str, list[dict[str, str]]], manifest: dict[str, Any]) -> list[Path]:
    FIXTURES.mkdir(parents=True, exist_ok=True)
    written: list[Path] = []
    for scenario, items in rows.items():
        for side in ("old", "new"):
            path = FIXTURES / f"{scenario}.{side}.csv"
            with path.open("w", encoding="utf-8", newline="") as fh:
                writer = csv.DictWriter(fh, fieldnames=COLUMNS, lineterminator="\n")
                writer.writeheader()
                for item in items:
                    writer.writerow({
                        "metricId": item["metricId"], "scope": item["scope"],
                        "windowStart": item["windowStart"], "windowEnd": item["windowEnd"],
                        "value": item[side],
                    })
            written.append(path)
    manifest_path = FIXTURES / "manifest.json"
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
                             encoding="utf-8")
    written.append(manifest_path)
    return written


def main() -> int:
    registry = md.load_registry(md.REGISTRY)
    rows, manifest = build(registry)
    written = write(rows, manifest)
    print(f"{len(registry)} 个指标 × 3 场景 -> {len(written)} 个文件，目录 {FIXTURES.relative_to(md.REPO_ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
