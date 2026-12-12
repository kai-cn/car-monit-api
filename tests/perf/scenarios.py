"""容量压测场景 T1–T12（T-19）。

口径唯一来源：`spec-legacy/07-容量模型与成本基线.md` §压测场景表（v1.0/06 §7.2 引用同一张表）。
这里把表变成**可执行的数据结构**，再由 `test_perf_harness.py` 反向校验表里的数字没被改走样。

为什么要场景化而不是"跑个 JMeter 出个数"：压测报告最常见的失败不是数字难看，
而是**测的不是那个场景**——用 7 天数据测出 P95 200ms，就宣称"1 亿/日达标"。
每个场景必须同时带：数据规模、负载形态、判定阈值、证据要求。
"""
from __future__ import annotations

import re
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = ROOT / "docs/unified-platform/spec-legacy/07-容量模型与成本基线.md"


@dataclass(frozen=True)
class Scenario:
    id: str
    name: str
    workload: str
    metric: str
    threshold: str
    #: 需要什么环境才能出"生产证据"；本地微基准只能证明代码路径可用
    environment: str

    def as_dict(self) -> dict:
        return {
            "id": self.id, "name": self.name, "workload": self.workload,
            "metric": self.metric, "threshold": self.threshold,
            "environment": self.environment,
        }


SCENARIOS: tuple[Scenario, ...] = (
    Scenario("T1", "常态吞吐", "1,000 万/日回放", "端到端延迟",
             "P95 ≤5s（Kafka→GaussDB），Bronze ≤1min", "Flink 集群 + Kafka + openGauss 7"),
    Scenario("T2", "峰值吞吐", "1 亿/日回放", "无积压",
             "lag 可追平，无 DLQ 激增", "Flink 集群 + Kafka + 对象存储"),
    Scenario("T3", "5 分钟突发", "50k/s × 5min", "不熔断",
             "反压可控，恢复 ≤10min", "Flink 集群 + Kafka"),
    Scenario("T4", "大屏并发", "300 QPS 指标", "P95 ≤200ms（缓存）",
             "错误率 <0.1%", "pro-business-api + Redis + StarRocks"),
    Scenario("T5", "列表深分页", "90d，1,000 页", "游标稳定",
             "P95 ≤800ms，无重复/漏行", "StarRocks 90 天数据"),
    Scenario("T6", "模糊检索", "90d，1,000 QPS 峰值 50", "P95 ≤500ms",
             "无 ES 拒绝", "ES 9.5.7 三节点 + 90 天索引"),
    Scenario("T7", "全字段导出", "1 亿行", "完成时间",
             "≤30min，文件可读，行数一致", "StarRocks + OBS"),
    Scenario("T8", "图片上传", "6,000 张/s", "成功率",
             "≥99.9%，P95 ≤300ms", "OBS + 媒体 API"),
    Scenario("T9", "图片下载", "500 QPS", "成功率",
             "≥99.9%，P95 ≤300ms", "OBS + CDN"),
    Scenario("T10", "归档追平", "停机 4h 后重启", "追平时间",
             "≤2h，无缺口", "Flink + Kafka 保留 72h"),
    Scenario("T11", "历史重算", "30 天分区", "可并行",
             "不影响在线 SLO", "StarRocks + 调度"),
    Scenario("T12", "故障注入", "Kafka/ES/OBS/GaussDB/StarRocks 各宕 1 节点", "降级正确",
             "按 L0–L5 行为，无假空结果", "全套环境 + 故障注入工具"),
)

BY_ID = {s.id: s for s in SCENARIOS}


def spec_rows(path: Path = SPEC) -> dict[str, list[str]]:
    """从规格文档解析 T1–T12 表格行，用于反向校验。"""
    rows: dict[str, list[str]] = {}
    text = path.read_text(encoding="utf-8")
    for line in text.splitlines():
        if not line.startswith("|"):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) == 5 and re.fullmatch(r"T\d{1,2}", cells[0]):
            rows[cells[0]] = cells
    return rows


def local_benchmarks() -> list[str]:
    """哪些场景在本地能给出"代码路径"级证据（其余必须现网）。

    明确写出来是为了防止一种常见造假：拿本地 micro-benchmark 的数字
    去填 T2/T3 的"1 亿/日""50k/s"，然后在报告里写"通过"。
    """
    return ["T4", "T5", "T7"]


def validate() -> list[str]:
    problems: list[str] = []
    rows = spec_rows()
    if set(rows) != {s.id for s in SCENARIOS}:
        problems.append(f"场景集合与规格文档不一致：文档 {sorted(rows)} vs 代码 {sorted(BY_ID)}")
    for scenario in SCENARIOS:
        row = rows.get(scenario.id)
        if not row:
            continue
        # 文档列：| Tn | 场景 | 负载 | 判定指标 | 阈值 |
        if scenario.name != row[1]:
            problems.append(f"{scenario.id} 名称不一致：{scenario.name!r} vs {row[1]!r}")
        if scenario.workload != row[2]:
            problems.append(f"{scenario.id} 负载不一致：{scenario.workload!r} vs {row[2]!r}")
        if scenario.metric != row[3]:
            problems.append(f"{scenario.id} 指标不一致：{scenario.metric!r} vs {row[3]!r}")
        if scenario.threshold != row[4]:
            problems.append(f"{scenario.id} 阈值不一致：{scenario.threshold!r} vs {row[4]!r}")
    return problems
