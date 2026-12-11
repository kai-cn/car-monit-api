#!/usr/bin/env python3
"""层间契约检查：Gold 声明的 Silver 输入（表 + 列）是否真的由 Silver 产出。

为什么需要这个脚本
------------------
C 线（Gold）不 import B 线（Silver）的 Python 模块，两者唯一的耦合点是
**Iceberg 表名 + 列名**（`docs/unified-platform/parallel-dev/00-本轮分工.md` §3）。
这个耦合没有编译器管：Gold 声明读 `dwd_device_availability`，Silver 实际产出
`dwd_device_status`，两边各自的测试全绿，合到一起设备主题永远 INPUT_MISSING。

端到端测试能发现它，但要先把 Bronze→Silver 全链路搭起来；本脚本只做静态比对，
在集成之前就能把名字对不上的地方点出来，而且能指出**是表缺、还是列缺、还是
Gold 的镜像写错了**。

三张清单的关系
--------------
1. Silver 实际产出：`lakehouse.silver.tables.TABLES`（B 线的唯一事实源）。
2. Gold 侧镜像：`lakehouse.gold.tables.silver_columns()`（C 线按 03 §4.3 抄的列清单）。
3. Gold 指标需求：`MetricImpl.source_tables` + 分子/分母/过滤列/dims。

**阻塞判定只认 1↔3**：指标要的列，Silver 实际产出里没有 → 这个指标在生产上永远
INPUT_MISSING。2 只是 C 线的抄本，抄错不算生产事故，但会让 1↔3 的结论失真，
所以单独列成"镜像漂移"提示。Silver 多出来的列（1 有 2 无）不是问题——Gold 按名
取列，多一列不影响读取，只提示不阻断。

第四类检查：**有没有人写这张表**（第三轮新增）
--------------------------------------------
"表在、列在、永远没数据"是最难发现的一种缺口：三边测试全绿，生产上指标恒为
`INPUT_MISSING`。`silver.tables.PRODUCERS` 登记了每张表的生产者类型：

| 类型 | 含义 | 处置 |
|---|---|---|
| `event` | Bronze 事件经 standardize 落表 | 正常 |
| `derived` | 本仓派生作业写入（设备日可用性） | 正常 |
| `external` | 外部系统写入（Flink 轨迹作业） | 报"待接生产"，等 T-05 |
| `pending` | 尚无来源 | 报"待接生产"，等业务/新来源 |

`external` / `pending` 不计入"阻塞"：契约没错，缺的是数据供给，`--strict` 不该红。
但必须打印出来，否则"指标算不出"会被误当成"代码写错了"。

用法::

    PYTHONPATH=src python3 scripts/check_layer_contract.py            # 报告，总是 exit 0
    PYTHONPATH=src python3 scripts/check_layer_contract.py --strict   # 有阻塞项则 exit 1

口径边界
--------
只查**声明层**，不查语义：名字对上、口径算错，这里看不出来。列的可空性、
类型、时区也不在比对范围（那是 Iceberg schema 演进与 dq 规则的事）。
"""

from __future__ import annotations

import argparse
import sys
from collections import defaultdict
from dataclasses import dataclass

from lakehouse.gold import registry as gold_reg
from lakehouse.gold import tables as gold_tables
from lakehouse.silver import tables as silver_tables
from lakehouse.silver.tables import TABLES as SILVER_ACTUAL


@dataclass(frozen=True)
class Drift:
    scope: str  # "阻塞" | "镜像"
    subject: str  # metric_id 或表名
    table: str
    kind: str  # "缺表" | "缺列"
    detail: str


def _gold_impls() -> list[gold_reg.MetricImpl]:
    return [m.impl for theme in gold_reg.THEMES for m in gold_reg.metrics_for_theme(theme)]


def _required_fields(impl: gold_reg.MetricImpl) -> set[str]:
    names = {
        impl.numerator_field,
        impl.denominator_field,
        impl.filter_field,
        impl.numerator_filter_field,
        impl.denominator_filter_field,
        *impl.dims,
    }
    return {n for n in names if n}


def _actual_columns(table: str) -> set[str] | None:
    spec = SILVER_ACTUAL.get(table)
    return None if spec is None else {f.name for f in spec.fields}


def _declared_columns(table: str) -> set[str] | None:
    cols = gold_tables.silver_columns(table)
    return None if cols is None else set(cols)


def collect_blocking() -> list[Drift]:
    """指标要的列 vs Silver 实际列——这是"生产上会不会永远缺输入"的唯一判据。"""

    drifts: list[Drift] = []
    for impl in _gold_impls():
        if not impl.source_tables:
            continue
        for table in impl.source_tables:
            actual = _actual_columns(table)
            if actual is None:
                drifts.append(
                    Drift("阻塞", impl.metric_id, table, "缺表", "Silver 不产出该表")
                )
                continue
            missing = sorted(_required_fields(impl) - actual)
            if missing:
                drifts.append(Drift("阻塞", impl.metric_id, table, "缺列", ", ".join(missing)))
    return drifts


def collect_mirror() -> list[Drift]:
    """Gold 的列清单 vs Silver 的实际列：只报"声明有、Silver 无"（抄多会掩盖缺口）。"""

    drifts: list[Drift] = []
    declared_tables = set(gold_tables.SILVER_TABLES) | set(gold_tables.SILVER_PENDING_TABLES)
    for table in sorted(declared_tables):
        declared = _declared_columns(table) or set()
        actual = _actual_columns(table)
        if actual is None:
            continue  # 已在阻塞项里按"缺表"报过
        missing = sorted(declared - actual)
        if missing:
            drifts.append(Drift("镜像", table, table, "缺列", "Gold 清单有、Silver 无: " + ", ".join(missing)))
    return drifts


def collect_extras() -> dict[str, list[str]]:
    """Silver 多出的列：不影响读取，只做提示（Gold 按名取列）。"""

    extras: dict[str, list[str]] = {}
    declared_tables = set(gold_tables.SILVER_TABLES) | set(gold_tables.SILVER_PENDING_TABLES)
    for table in sorted(declared_tables):
        actual = _actual_columns(table)
        if actual is None:
            continue
        extra = sorted(actual - (_declared_columns(table) or set()))
        if extra:
            extras[table] = extra
    return extras


def collect_producers() -> list[tuple[str, str, str, list[str]]]:
    """Gold 要读的表，其生产者类型是否已就绪。

    返回 `(表, 类型, 说明, 受影响指标)`；只列 `external` / `pending` / 未登记的，
    `event` 与 `derived` 是"有人在写"，不报。
    """

    consumed: dict[str, list[str]] = defaultdict(list)
    for impl in _gold_impls():
        for table in impl.source_tables:
            consumed[table].append(impl.metric_id)

    out: list[tuple[str, str, str, list[str]]] = []
    for table in sorted(consumed):
        producer = silver_tables.producer_of(table)
        if producer is None:
            out.append((table, "未登记", "PRODUCERS 里没有这张表", sorted(set(consumed[table]))))
            continue
        kind, detail = producer
        if kind in (silver_tables.PRODUCER_EXTERNAL, silver_tables.PRODUCER_PENDING):
            out.append((table, kind, detail, sorted(set(consumed[table]))))
    return out


def _theme_readiness() -> dict[str, tuple[int, int]]:
    """每个主题：(指标数, 被阻塞的指标数)。"""

    total: dict[str, int] = defaultdict(int)
    bad: dict[str, int] = defaultdict(int)
    broken = {d.subject for d in collect_blocking()}
    for theme in gold_reg.THEMES:
        for metric in gold_reg.metrics_for_theme(theme):
            total[theme] += 1
            if metric.metric_id in broken:
                bad[theme] += 1
    return {t: (total[t], bad[t]) for t in total}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--strict", action="store_true", help="有阻塞项时 exit 1")
    args = parser.parse_args(argv)

    blocking = collect_blocking()
    mirror = collect_mirror()
    extras = collect_extras()
    producers = collect_producers()

    print("== Gold 主题就绪度（指标数 / 被阻塞的指标数） ==")
    for theme, (total, bad) in _theme_readiness().items():
        print(f"  {'OK   ' if bad == 0 else 'BLOCK'} {theme:34s} {total:2d} / {bad}")

    print()
    print(f"== 阻塞项（指标要的列，Silver 实际没有）: {len(blocking)} 处 ==")
    grouped: dict[tuple[str, str, str], list[str]] = defaultdict(list)
    for d in blocking:
        grouped[(d.table, d.kind, d.detail)].append(d.subject)
    for (table, kind, detail), subjects in sorted(grouped.items()):
        print(f"  [{kind}] {table}: {detail}")
        for subject in sorted(set(subjects)):
            print(f"      - {subject}")

    print()
    print(f"== 镜像漂移（Gold 列清单抄多/抄错）: {len(mirror)} 处 ==")
    for d in mirror:
        print(f"  [镜像] {d.table}: {d.detail}")

    print()
    print(f"== 待接生产（表与列都对，但暂时没人写）: {len(producers)} 张 ==")
    for table, kind, detail, subjects in producers:
        print(f"  [{kind}] {table}: {detail}")
        for subject in subjects:
            print(f"      - {subject}")

    print()
    print("== 提示（Silver 多出的列，不影响读取） ==")
    for table, cols in extras.items():
        print(f"  {table}: {', '.join(cols)}")

    print()
    if not blocking:
        tail = ""
        if producers:
            tail = f"；另有 {len(producers)} 张表待接生产（不计入阻塞）"
        print(f"== 层间契约: PASS（Gold 指标要的表与列，Silver 全部产出{tail}） ==")
        return 0
    print(f"== 层间契约: FAIL（{len(blocking)} 处阻塞，涉及 "
          f"{len({d.subject for d in blocking})} 个指标） ==")
    return 1 if args.strict else 0



if __name__ == "__main__":
    sys.exit(main())
