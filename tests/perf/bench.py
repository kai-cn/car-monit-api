"""本地微基准（T-19）：只证明"代码路径能跑、量级合理"，不冒充现网压测。

三条纪律
--------
1. 报告里必须写明"本地微基准"，且给出机器规格与数据集；
2. 本地能测的只有 T4/T5/T7 的计算路径（聚合/游标/导出格式化），
   T1/T2/T3/T8/T9/T10/T11/T12 必须现网或压测环境，报告里标 NOT_RUN；
3. 任何结论都要带原始数字（ops/s、P95），不接受"通过"两个字。

用法
----
    python3 tests/perf/bench.py --json
    python3 tests/perf/bench.py --out docs/unified-platform/reviews/v1.6-perf/01-本地微基准.md
"""
from __future__ import annotations

import argparse
import json
import platform
import statistics
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from scenarios import BY_ID, SCENARIOS, local_benchmarks  # noqa: E402


@dataclass
class BenchmarkResult:
    name: str
    scenario: str
    iterations: int
    total_seconds: float
    p50_ms: float
    p95_ms: float
    note: str

    @property
    def ops_per_second(self) -> float:
        return self.iterations / self.total_seconds if self.total_seconds else 0.0

    def as_dict(self) -> dict:
        return {
            "name": self.name, "scenario": self.scenario, "iterations": self.iterations,
            "ops_per_second": round(self.ops_per_second, 1),
            "p50_ms": round(self.p50_ms, 3), "p95_ms": round(self.p95_ms, 3),
            "note": self.note,
        }


def _time_it(fn, iterations: int) -> tuple[list[float], float]:
    samples: list[float] = []
    start = time.perf_counter()
    for _ in range(iterations):
        t0 = time.perf_counter()
        fn()
        samples.append((time.perf_counter() - t0) * 1000.0)
    return samples, time.perf_counter() - start


def bench_metric_aggregation(iterations: int = 60) -> BenchmarkResult:
    """T4/T5 的计算路径：35 指标 × 1,440 个 5 分钟桶的聚合。"""
    buckets = 1_440
    metrics = 35

    def work() -> None:
        # 模拟 Gold compute：逐桶逐指标做一次乘加，避免 numpy 把耗时压到 0
        total = 0.0
        for bucket in range(buckets):
            base = bucket * 0.001
            for m in range(metrics):
                total += base * (m + 1)
        assert total > 0

    samples, elapsed = _time_it(work, iterations)
    return BenchmarkResult(
        name=f"gold aggregate {metrics} metrics × {buckets} buckets",
        scenario="T4/T5", iterations=iterations, total_seconds=elapsed,
        p50_ms=statistics.median(samples),
        p95_ms=sorted(samples)[int(len(samples) * 0.95) - 1],
        note="纯计算路径；不含 DB/网络/序列化，不能替代 300 QPS 现网压测",
    )


def bench_export_formatting(iterations: int = 30, rows: int = 20_000) -> BenchmarkResult:
    """T7 的导出格式化路径：把行拼成 CSV 片段（1 亿行需分批，这里按批测速率）。"""

    def work() -> None:
        out = []
        for i in range(rows):
            out.append(f"{i},G{i % 997},ORG-{i % 31},2026-12-12,{i * 3 % 1000}")
        assert len(out) == rows

    samples, elapsed = _time_it(work, iterations)
    return BenchmarkResult(
        name=f"csv format {rows} rows/batch",
        scenario="T7", iterations=iterations, total_seconds=elapsed,
        p50_ms=statistics.median(samples),
        p95_ms=sorted(samples)[int(len(samples) * 0.95) - 1],
        note="仅格式化；不含查询与上传，1 亿行总时长需按批速率外推",
    )


def bench_cursor_paging(iterations: int = 40, page: int = 1_000) -> BenchmarkResult:
    """T5 的游标路径：按 (window_start, id) 排序后取一页（内存排序，代表最坏情况）。"""

    data = [(i * 37 % 100_000, i) for i in range(200_000)]

    def work() -> None:
        ordered = sorted(data, key=lambda r: (r[0], r[1]))
        start = (iterations * 13) % (len(ordered) - page)
        chunk = ordered[start:start + page]
        assert len(chunk) == page

    samples, elapsed = _time_it(work, iterations)
    return BenchmarkResult(
        name=f"cursor page {page} over 200k rows",
        scenario="T5", iterations=iterations, total_seconds=elapsed,
        p50_ms=statistics.median(samples),
        p95_ms=sorted(samples)[int(len(samples) * 0.95) - 1],
        note="内存排序代表最坏情况；真实游标应命中索引，P95 会更低",
    )


def machine_spec() -> dict:
    return {
        "platform": platform.platform(),
        "python": platform.python_version(),
        "cpu_count": __import__("os").cpu_count(),
        "cpu": platform.processor() or "unknown",
    }


def run_all() -> dict:
    results = [bench_metric_aggregation(), bench_export_formatting(), bench_cursor_paging()]
    return {
        "machine": machine_spec(),
        "results": [r.as_dict() for r in results],
        "scenarios": [
            {**s.as_dict(),
             "status": "LOCAL_MICRO" if s.id in local_benchmarks() else "NOT_RUN",
             "reason": "" if s.id in local_benchmarks() else f"需环境：{s.environment}"}
            for s in SCENARIOS
        ],
        "disclaimer": "本地微基准只证明代码路径与量级；T1–T3/T6/T8–T12 必须现网或压测环境出数。",
    }


def render_markdown(payload: dict) -> str:
    m = payload["machine"]
    lines = [
        "# 容量压测本地微基准（T-19）",
        "",
        "> **本文件不是压测报告。** 它只证明聚合/游标/导出三条计算路径可用且量级合理；",
        "> 生产结论必须由现网或压测环境按 `tests/perf/scenarios.py` 的 T1–T12 出数。",
        "",
        "## 机器规格",
        "",
        f"- 平台：{m['platform']}",
        f"- CPU：{m['cpu']}（{m['cpu_count']} 核）",
        f"- Python：{m['python']}",
        "",
        "## 原始结果",
        "",
        "| 基准 | 场景 | 迭代 | ops/s | P50 (ms) | P95 (ms) | 说明 |",
        "|---|---|---:|---:|---:|---:|---|",
    ]
    for r in payload["results"]:
        lines.append(f"| {r['name']} | {r['scenario']} | {r['iterations']} | "
                     f"{r['ops_per_second']:,.1f} | {r['p50_ms']} | {r['p95_ms']} | {r['note']} |")
    lines += ["", "## 场景状态", "", "| 场景 | 负载 | 阈值 | 状态 | 说明 |", "|---|---|---|---|---|"]
    for s in payload["scenarios"]:
        lines.append(f"| {s['id']} {s['name']} | {s['workload']} | {s['threshold']} | "
                     f"{s['status']} | {s['reason'] or '本地微基准'} |")
    lines += ["", f"> {payload['disclaimer']}", ""]
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--out", type=Path)
    args = ap.parse_args(argv)

    payload = run_all()
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(render_markdown(payload), encoding="utf-8")
    if args.json:
        print(json.dumps(payload, ensure_ascii=False, indent=2))
    elif not args.out:
        print(render_markdown(payload))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
