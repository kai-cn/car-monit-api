#!/usr/bin/env python3
"""Bronze offset 对账：Kafka 位点覆盖 vs Iceberg 实际落盘。

回答一个问题：**从 `bronze_start_at` 起，Kafka 里出现过的每一条消息，Bronze
里是不是都有一行？** 缺的那些，是保留期过期（不可追）还是消费者停摆（可回放）。

输入
----
1. Kafka 位点快照 CSV：`topic,partition,lowWatermark,highWatermark`
   `kafka-get-offsets.sh` / AdminClient 都能导出。`highWatermark` 是下一条待写位点。
2. Bronze 覆盖区间 CSV：`topic,partition,startOffset,endOffset`
   用 `--emit-sql` 生成的 SQL 在 Trino 上跑出来，按 offset 连续性聚合。
   （也支持 `--mode offsets` 直接给逐条 offset，用于小数据量核对。）

输出
----
Markdown 报告 + 缺口清单；有未解释缺口时退出码 1。

判定
----
- 区间内缺失且不在 `pre_bronze_gap` 登记表里 → **UNEXPLAINED**，阻断
- 区间内缺失但已登记且状态 SIGNED → **SIGNED_GAP**，不阻断但计入统计
- 区间内缺失且登记为 PENDING → **PENDING_GAP**，阻断（未签字不能放行）
- 位点低于 lowWatermark 的历史缺口 → **RETENTION_EXPIRED**，仅提示

用法
----
    python3 tools/unified-platform/reconcile_bronze.py --emit-sql
    python3 tools/unified-platform/reconcile_bronze.py \\
        --kafka kafka.csv --bronze bronze.csv --gaps gaps.csv --out report.md
"""

from __future__ import annotations

import argparse
import csv
import json
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable

REPO_ROOT = Path(__file__).resolve().parents[2]

GAP_SQL = """-- Bronze offset 覆盖区间（gap-and-islands）
-- 在 Trino 上对 Iceberg 表执行；输出可直接喂给 reconcile_bronze.py --bronze
WITH ordered AS (
  SELECT
    kafka_topic                AS topic,
    kafka_partition            AS partition,
    kafka_offset               AS off,
    kafka_offset - row_number() OVER (
      PARTITION BY kafka_topic, kafka_partition
      ORDER BY kafka_offset
    )                          AS grp
  FROM lake.bronze.bronze_raw_event
  WHERE event_time >= TIMESTAMP '{since}'
    AND archive_source = 'KAFKA'
)
SELECT
  topic,
  partition,
  min(off) AS startOffset,
  max(off) AS endOffset
FROM ordered
GROUP BY topic, partition, grp
ORDER BY topic, partition, startOffset;
"""

GAP_REGISTRY_SQL = """-- 已登记的缺口（ctl.pre_bronze_gap），导出后作为 --gaps 输入
SELECT
  topic,
  partition_id  AS partition,
  gap_from_offset AS startOffset,
  gap_to_offset   AS endOffset,
  reason,
  signed_status,
  business_owner,
  evidence_ref
FROM ctl.pre_bronze_gap
ORDER BY topic, partition_id, gap_from_offset;
"""


@dataclass
class Partition:
    topic: str
    partition: int
    low: int
    high: int

    @property
    def key(self) -> tuple[str, int]:
        return (self.topic, self.partition)

    @property
    def expected(self) -> int:
        return max(0, self.high - self.low)


@dataclass
class Gap:
    topic: str
    partition: int
    start: int
    end: int  # 闭区间
    kind: str = "UNEXPLAINED"
    reason: str = ""
    owner: str = ""
    evidence: str = ""

    @property
    def size(self) -> int:
        return self.end - self.start + 1

    def overlaps(self, start: int, end: int) -> bool:
        return not (self.end < start or self.start > end)


@dataclass
class PartitionResult:
    part: Partition
    covered: int = 0
    gaps: list[Gap] = field(default_factory=list)

    @property
    def missing(self) -> int:
        return sum(g.size for g in self.gaps)

    @property
    def unexplained(self) -> int:
        return sum(g.size for g in self.gaps if g.kind == "UNEXPLAINED")

    @property
    def pending(self) -> int:
        return sum(g.size for g in self.gaps if g.kind == "PENDING_GAP")


# --------------------------------------------------------------------------
# 装载
# --------------------------------------------------------------------------


def _int(value: str, field_name: str) -> int:
    try:
        return int(str(value).strip())
    except (TypeError, ValueError) as exc:
        raise ValueError(f"字段 {field_name} 不是整数: {value!r}") from exc


def load_kafka(path: Path) -> dict[tuple[str, int], Partition]:
    out: dict[tuple[str, int], Partition] = {}
    with path.open(encoding="utf-8-sig", newline="") as fh:
        for row in csv.DictReader(fh):
            part = Partition(
                topic=row["topic"].strip(),
                partition=_int(row["partition"], "partition"),
                low=_int(row["lowWatermark"], "lowWatermark"),
                high=_int(row["highWatermark"], "highWatermark"),
            )
            if part.high < part.low:
                raise ValueError(f"{part.key} highWatermark < lowWatermark")
            out[part.key] = part
    return out


def merge_ranges(ranges: Iterable[tuple[int, int]]) -> list[tuple[int, int]]:
    """合并重叠/相邻闭区间。"""
    ordered = sorted(ranges)
    merged: list[tuple[int, int]] = []
    for start, end in ordered:
        if merged and start <= merged[-1][1] + 1:
            merged[-1] = (merged[-1][0], max(merged[-1][1], end))
        else:
            merged.append((start, end))
    return merged


def complement(merged: list[tuple[int, int]], low: int, high: int) -> list[tuple[int, int]]:
    """[low, high) 内未被覆盖的闭区间。"""
    missing: list[tuple[int, int]] = []
    cursor = low
    for start, end in merged:
        if end < low:
            continue
        if start >= high:
            break
        if start > cursor:
            missing.append((cursor, min(start - 1, high - 1)))
        cursor = max(cursor, end + 1)
        if cursor >= high:
            break
    if cursor < high:
        missing.append((cursor, high - 1))
    return missing


def load_bronze_ranges(path: Path) -> dict[tuple[str, int], list[tuple[int, int]]]:
    out: dict[tuple[str, int], list[tuple[int, int]]] = {}
    with path.open(encoding="utf-8-sig", newline="") as fh:
        for row in csv.DictReader(fh):
            key = (row["topic"].strip(), _int(row["partition"], "partition"))
            out.setdefault(key, []).append(
                (_int(row["startOffset"], "startOffset"), _int(row["endOffset"], "endOffset"))
            )
    return out


def load_bronze_offsets(path: Path) -> dict[tuple[str, int], list[tuple[int, int]]]:
    """逐条 offset：topic,partition,offset。"""
    out: dict[tuple[str, int], list[tuple[int, int]]] = {}
    with path.open(encoding="utf-8-sig", newline="") as fh:
        for row in csv.DictReader(fh):
            key = (row["topic"].strip(), _int(row["partition"], "partition"))
            off = _int(row["offset"], "offset")
            out.setdefault(key, []).append((off, off))
    return out


def load_gaps(path: Path | None) -> list[Gap]:
    if path is None or not path.exists():
        return []
    gaps: list[Gap] = []
    with path.open(encoding="utf-8-sig", newline="") as fh:
        for row in csv.DictReader(fh):
            status = (row.get("signed_status") or "").strip().upper()
            gaps.append(
                Gap(
                    topic=row["topic"].strip(),
                    partition=_int(row["partition"], "partition"),
                    start=_int(row["startOffset"], "startOffset"),
                    end=_int(row["endOffset"], "endOffset"),
                    kind="SIGNED_GAP" if status == "SIGNED" else "PENDING_GAP",
                    reason=(row.get("reason") or "").strip(),
                    owner=(row.get("business_owner") or "").strip(),
                    evidence=(row.get("evidence_ref") or "").strip(),
                )
            )
    return gaps


# --------------------------------------------------------------------------
# 对账
# --------------------------------------------------------------------------


def reconcile(
    kafka: dict[tuple[str, int], Partition],
    bronze: dict[tuple[str, int], list[tuple[int, int]]],
    registered: list[Gap],
) -> list[PartitionResult]:
    results: list[PartitionResult] = []
    for key, part in sorted(kafka.items()):
        merged = merge_ranges(bronze.get(key, []))
        covered = sum(
            max(0, min(end, part.high - 1) - max(start, part.low) + 1)
            for start, end in merged
        )
        result = PartitionResult(part=part, covered=covered)

        for start, end in complement(merged, part.low, part.high):
            # 已被登记表覆盖的部分不重复计为未解释
            remaining = [(start, end)]
            for reg in registered:
                if reg.topic != part.topic or reg.partition != part.partition:
                    continue
                nxt: list[tuple[int, int]] = []
                for s, e in remaining:
                    if not reg.overlaps(s, e):
                        nxt.append((s, e))
                        continue
                    if s < reg.start:
                        nxt.append((s, reg.start - 1))
                    if e > reg.end:
                        nxt.append((reg.end + 1, e))
                remaining = nxt
                if not remaining:
                    break

            explained_size = (end - start + 1) - sum(e - s + 1 for s, e in remaining)
            if explained_size > 0:
                # 记录被解释的部分（按登记类型归类，取首个匹配）
                for reg in registered:
                    if reg.topic == part.topic and reg.partition == part.partition and reg.overlaps(start, end):
                        s = max(start, reg.start)
                        e = min(end, reg.end)
                        result.gaps.append(
                            Gap(part.topic, part.partition, s, e, reg.kind, reg.reason, reg.owner, reg.evidence)
                        )
                        break
            for s, e in remaining:
                result.gaps.append(Gap(part.topic, part.partition, s, e, "UNEXPLAINED"))

        # 位点低于 lowWatermark 的部分：已过期，不算缺口，单独提示
        below = sum(
            max(0, min(end, part.low - 1) - start + 1) for start, end in merged if start < part.low
        )
        if below:
            result.gaps.append(
                Gap(part.topic, part.partition, 0, 0, "RETENTION_EXPIRED",
                    reason=f"{below} 条早于当前 lowWatermark，已不在 Kafka 保留期")
            )

        results.append(result)
    return results


# --------------------------------------------------------------------------
# 报告
# --------------------------------------------------------------------------


def summarize(results: list[PartitionResult]) -> dict[str, int]:
    return {
        "partitions": len(results),
        "expected": sum(r.part.expected for r in results),
        "covered": sum(r.covered for r in results),
        "missing": sum(r.missing for r in results),
        "unexplained": sum(r.unexplained for r in results),
        "pending": sum(r.pending for r in results),
    }


def render_markdown(results: list[PartitionResult], kafka_file: str, bronze_file: str) -> str:
    s = summarize(results)
    ok = s["unexplained"] == 0 and s["pending"] == 0
    ratio = (s["covered"] / s["expected"] * 100) if s["expected"] else 100.0

    lines = [
        "# Bronze offset 对账报告",
        "",
        f"- Kafka 位点：`{kafka_file}`",
        f"- Bronze 覆盖：`{bronze_file}`",
        f"- 分区数：**{s['partitions']}**",
        f"- 应有消息：**{s['expected']:,}**，已覆盖 **{s['covered']:,}**（{ratio:.4f}%）",
        f"- 未解释缺口：**{s['unexplained']:,}**，待签字缺口：**{s['pending']:,}**",
        f"- 结论：**{'通过' if ok else '不通过'}**",
        "",
        "## 分区明细",
        "",
        "| Topic | 分区 | low | high | 应有 | 已覆盖 | 未解释 | 待签字 | 覆盖率 |",
        "|---|---|---|---|---|---|---|---|---|",
    ]
    for r in results:
        cov = (r.covered / r.part.expected * 100) if r.part.expected else 100.0
        lines.append(
            f"| {r.part.topic} | {r.part.partition} | {r.part.low:,} | {r.part.high:,} | "
            f"{r.part.expected:,} | {r.covered:,} | {r.unexplained:,} | {r.pending:,} | {cov:.3f}% |"
        )

    actionable = [g for r in results for g in r.gaps if g.kind in ("UNEXPLAINED", "PENDING_GAP")]
    if actionable:
        lines += [
            "",
            "## 需处理缺口",
            "",
            "| Topic | 分区 | offset 区间 | 条数 | 类型 | 已登记原因 | Owner |",
            "|---|---|---|---|---|---|---|",
        ]
        for g in actionable[:200]:
            lines.append(
                f"| {g.topic} | {g.partition} | {g.start:,}–{g.end:,} | {g.size:,} | "
                f"{g.kind} | {g.reason or '—'} | {g.owner or '—'} |"
            )
        if len(actionable) > 200:
            lines.append(f"| … | | | | | | 共 {len(actionable)} 段 |")

    expired = [g for r in results for g in r.gaps if g.kind == "RETENTION_EXPIRED"]
    if expired:
        lines += ["", "## 保留期外（不计入缺口）", ""]
        for g in expired:
            lines.append(f"- {g.topic}/{g.partition}：{g.reason}")

    lines += [
        "",
        "## 口径",
        "",
        "- `expected = highWatermark - lowWatermark`，`highWatermark` 是下一条待写位点。",
        "- 覆盖区间按 offset 连续性聚合；`is_duplicate=true` 的重复行不改变覆盖判定（offset 唯一）。",
        "- 缺失区间先与 `ctl.pre_bronze_gap` 求差：`SIGNED` 不阻断，`PENDING` 阻断。",
        "- 早于 `lowWatermark` 的部分属 Kafka 保留期外，单独列出，不冒充已归档。",
        "",
    ]
    return "\n".join(lines)


def emit_sql(since: str) -> str:
    return GAP_SQL.format(since=since) + "\n" + GAP_REGISTRY_SQL


# --------------------------------------------------------------------------
# 自检
# --------------------------------------------------------------------------


def selftest() -> int:
    kafka = {"t": {("t", 0): Partition("t", 0, 100, 200)}}
    bronze = {("t", 0): [(100, 149), (160, 199)]}
    results = reconcile(kafka[("t")], bronze, [])
    s = summarize(results)
    # 期望：缺 150-159 共 10 条
    assert s["expected"] == 100, s
    assert s["covered"] == 90, s
    assert s["unexplained"] == 10, s
    gap = results[0].gaps[0]
    assert (gap.start, gap.end) == (150, 159), gap

    # 登记为 SIGNED 后不再算未解释
    reg = [Gap("t", 0, 150, 159, "SIGNED_GAP")]
    results2 = reconcile(kafka[("t")], bronze, reg)
    s2 = summarize(results2)
    assert s2["unexplained"] == 0, s2
    assert s2["pending"] == 0, s2

    # 登记为 PENDING 仍阻断
    reg2 = [Gap("t", 0, 150, 159, "PENDING_GAP")]
    s3 = summarize(reconcile(kafka[("t")], bronze, reg2))
    assert s3["pending"] == 10 and s3["unexplained"] == 0, s3

    # 部分重叠登记：150-154 已签，155-159 仍未解释
    reg3 = [Gap("t", 0, 150, 154, "SIGNED_GAP")]
    s4 = summarize(reconcile(kafka[("t")], bronze, reg3))
    assert s4["unexplained"] == 5, s4

    # 相邻区间应合并（100-149 与 150-199 相邻）
    merged = merge_ranges([(100, 149), (150, 199)])
    assert merged == [(100, 199)], merged

    # 完全覆盖
    s5 = summarize(reconcile(kafka[("t")], {("t", 0): [(100, 199)]}, []))
    assert s5["unexplained"] == 0 and s5["covered"] == 100, s5

    # 位点外数据（低于 low）不应算缺口
    s6 = summarize(reconcile(kafka[("t")], {("t", 0): [(50, 199)]}, []))
    assert s6["unexplained"] == 0, s6

    print("对账逻辑自检: 7/7 通过")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Bronze offset 对账")
    parser.add_argument("--kafka", help="Kafka 位点 CSV")
    parser.add_argument("--bronze", help="Bronze 覆盖区间 CSV")
    parser.add_argument("--gaps", help="已登记缺口 CSV（ctl.pre_bronze_gap 导出）")
    parser.add_argument("--mode", choices=("ranges", "offsets"), default="ranges")
    parser.add_argument("--out", help="Markdown 报告路径")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--emit-sql", action="store_true", help="输出取数 SQL")
    parser.add_argument("--since", default="2026-01-01", help="SQL 中的起始日期")
    parser.add_argument("--selftest", action="store_true")
    args = parser.parse_args(argv)

    if args.emit_sql:
        print(emit_sql(args.since))
        return 0
    if args.selftest:
        return selftest()
    if not (args.kafka and args.bronze):
        parser.error("需要 --kafka 与 --bronze")

    kafka = load_kafka(Path(args.kafka))
    bronze = (
        load_bronze_ranges(Path(args.bronze))
        if args.mode == "ranges"
        else load_bronze_offsets(Path(args.bronze))
    )
    registered = load_gaps(Path(args.gaps) if args.gaps else None)

    results = reconcile(kafka, bronze, registered)
    s = summarize(results)

    if args.json:
        print(
            json.dumps(
                {
                    "ok": s["unexplained"] == 0 and s["pending"] == 0,
                    "summary": s,
                    "partitions": [
                        {
                            "topic": r.part.topic,
                            "partition": r.part.partition,
                            "expected": r.part.expected,
                            "covered": r.covered,
                            "gaps": [g.__dict__ for g in r.gaps],
                        }
                        for r in results
                    ],
                },
                ensure_ascii=False,
                indent=2,
            )
        )
    else:
        report = render_markdown(results, Path(args.kafka).name, Path(args.bronze).name)
        if args.out:
            Path(args.out).write_text(report, encoding="utf-8")
            print(f"报告已写入 {args.out}")
        else:
            print(report)

    ok = s["unexplained"] == 0 and s["pending"] == 0
    print(
        f"应有 {s['expected']} 已覆盖 {s['covered']} 未解释 {s['unexplained']} 待签字 {s['pending']}",
        file=sys.stderr,
    )
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
