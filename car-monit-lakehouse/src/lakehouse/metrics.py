"""Prometheus 指标。

命名遵循 Prometheus 惯例：`<namespace>_<subject>_<unit>`，计数器带 `_total`。
全部指标挂在自建 `CollectorRegistry` 上，不污染默认注册表——否则同进程跑两个
Pipeline（测试里很常见）会因重复注册直接崩。
"""

from __future__ import annotations

from prometheus_client import CollectorRegistry, Counter, Gauge, Histogram, generate_latest

NAMESPACE = "lakehouse"


class Metrics:
    def __init__(self, registry: CollectorRegistry | None = None) -> None:
        self.registry = registry or CollectorRegistry(auto_describe=True)

        self.consumed = Counter(
            f"{NAMESPACE}_events_consumed_total",
            "从 Kafka 取出的事件数（按处理结果分类）",
            ["result"],
            registry=self.registry,
        )
        self.written_rows = Counter(
            f"{NAMESPACE}_rows_written_total",
            "写入 Bronze 的行数（含重复行）",
            registry=self.registry,
        )
        self.duplicates = Counter(
            f"{NAMESPACE}_duplicate_rows_total",
            "被标记为 is_duplicate 的行数",
            ["reason"],
            registry=self.registry,
        )
        self.dq_violations = Counter(
            f"{NAMESPACE}_dq_violations_total",
            "数据质量规则命中次数",
            ["rule", "severity"],
            registry=self.registry,
        )
        self.dlq_writes = Counter(
            f"{NAMESPACE}_dlq_writes_total",
            "进入死信的事件数",
            ["reason"],
            registry=self.registry,
        )
        self.batch_rows = Histogram(
            f"{NAMESPACE}_batch_rows",
            "单次提交的行数",
            buckets=(1, 100, 1000, 5000, 10000, 20000, 50000, 100000),
            registry=self.registry,
        )
        self.batch_duration = Histogram(
            f"{NAMESPACE}_batch_duration_seconds",
            "单次 Iceberg 提交耗时",
            buckets=(0.05, 0.1, 0.25, 0.5, 1, 2, 5, 10, 30, 60),
            registry=self.registry,
        )
        self.commit_retries = Counter(
            f"{NAMESPACE}_commit_retries_total",
            "Iceberg 提交冲突重试次数",
            registry=self.registry,
        )
        self.commit_failures = Counter(
            f"{NAMESPACE}_commit_failures_total",
            "Iceberg 提交最终失败次数",
            registry=self.registry,
        )
        self.offset_commit_failures = Counter(
            f"{NAMESPACE}_offset_commit_failures_total",
            "Kafka 位点提交失败次数",
            registry=self.registry,
        )
        self.buffer_rows = Gauge(
            f"{NAMESPACE}_buffer_rows",
            "当前缓冲区行数",
            registry=self.registry,
        )
        self.dedupe_entries = Gauge(
            f"{NAMESPACE}_dedupe_entries",
            "去重缓存条目数",
            registry=self.registry,
        )
        self.dedupe_evictions = Counter(
            f"{NAMESPACE}_dedupe_evictions_total",
            "去重缓存淘汰次数（淘汰后重复可能漏标）",
            registry=self.registry,
        )
        self.last_commit_ts = Gauge(
            f"{NAMESPACE}_last_commit_timestamp_seconds",
            "最近一次成功提交的 Unix 时间戳",
            registry=self.registry,
        )
        self.last_commit_rows = Gauge(
            f"{NAMESPACE}_last_commit_rows",
            "最近一次成功提交的行数",
            registry=self.registry,
        )
        self.consumer_lag = Gauge(
            f"{NAMESPACE}_consumer_lag",
            "消费滞后（end offset - 已处理 offset）",
            ["topic", "partition"],
            registry=self.registry,
        )
        self.pipeline_up = Gauge(
            f"{NAMESPACE}_pipeline_up",
            "采集循环是否在运行（1=运行中）",
            registry=self.registry,
        )
        self.reconcile_runs = Counter(
            f"{NAMESPACE}_reconcile_runs_total",
            "对账执行次数",
            ["result"],
            registry=self.registry,
        )

    def render(self) -> bytes:
        return generate_latest(self.registry)
