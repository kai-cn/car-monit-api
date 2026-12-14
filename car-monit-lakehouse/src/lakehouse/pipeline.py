"""采集主循环。

顺序是刻意的，任何一步调换都会引入一类线上事故：

    poll → 解码/契约 → 语义 DQ → 去重认亲 → 构造行 → 攒批 → 写 Iceberg → 提交 Kafka 位点

- **先写湖、后提交位点**：中间崩溃只会重放，去重能吸收；反过来会丢数。
- **坏消息不阻塞**：单条失败进死信，同批其余照常提交。
- **写失败不吞**：`WriteFailed` 直接抛到顶层，进程退出由编排重启，绝不"跳过这一批继续"。
"""

from __future__ import annotations

import time
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta, timezone
from typing import Any, Callable, Mapping

import pyarrow.compute as pc
from pyiceberg.expressions import GreaterThanOrEqual
from pyiceberg.table import Table

from . import ids, normalize
from .config import Config
from .crypto import PayloadProtector, PlateTokenizer
from .dedupe import DedupeCache
from .dlq import DeadLetterSink, build_record
from .dq import DataQuality
from .envelope import ContractValidator, EnvelopeError, build_envelope, decode
from .logging import get_logger
from .message import Message
from .metrics import Metrics
from .registry import Registry, SourceDef
from .sources import Source
from .writer import BronzeWriter

log = get_logger("lakehouse.pipeline")


@dataclass
class PipelineStats:
    polls: int = 0
    consumed: int = 0
    written: int = 0
    duplicates: int = 0
    invalid: int = 0
    batches: int = 0
    offset_commits: int = 0
    started_at: float = field(default_factory=time.time)

    def as_dict(self) -> dict[str, Any]:
        elapsed = max(time.time() - self.started_at, 1e-9)
        return {
            "polls": self.polls,
            "consumed": self.consumed,
            "written": self.written,
            "duplicates": self.duplicates,
            "invalid": self.invalid,
            "batches": self.batches,
            "offsetCommits": self.offset_commits,
            "eventsPerSecond": round(self.consumed / elapsed, 2),
            "uptimeSeconds": round(elapsed, 1),
        }


class IngestPipeline:
    def __init__(
        self,
        cfg: Config,
        *,
        source: Source,
        writer: BronzeWriter,
        registry: Registry,
        validator: ContractValidator,
        dedupe: DedupeCache,
        dlq: DeadLetterSink,
        metrics: Metrics,
        dq: DataQuality | None = None,
        protector: PayloadProtector | None = None,
        tokenizer: PlateTokenizer | None = None,
        clock: Callable[[], datetime] | None = None,
    ) -> None:
        self.cfg = cfg
        self.source = source
        self.writer = writer
        self.registry = registry
        self.validator = validator
        self.dedupe = dedupe
        self.dlq = dlq
        self.metrics = metrics
        self.dq = dq or DataQuality(cfg.limits)
        self.protector = protector or PayloadProtector.from_config(cfg.crypto)
        self.tokenizer = tokenizer or PlateTokenizer.from_config(cfg.crypto)
        self._clock = clock or (lambda: datetime.now(timezone.utc).replace(tzinfo=None))
        self._ulid = ids.UlidFactory()

        self.buffer: list[dict[str, Any]] = []
        self.pending_offsets: dict[tuple[str, int], int] = {}
        self.stats = PipelineStats()
        self._last_flush = time.monotonic()
        self._last_lag_at = 0.0
        self._stop = False

    # ------------------------------------------------------------------
    # 主循环
    # ------------------------------------------------------------------
    def run(self, max_batches: int | None = None, idle_timeout_s: float | None = None) -> PipelineStats:
        """跑循环。`max_batches` 与 `idle_timeout_s` 只给测试/回放用。"""

        log.info(
            "采集循环启动",
            extra={
                "table": self.cfg.fqn,
                "batchMessages": self.cfg.kafka.batch_messages,
                "flushRows": self.cfg.writer.flush_rows,
                "flushIntervalS": self.cfg.writer.flush_interval_s,
            },
        )
        self.metrics.pipeline_up.set(1)
        idle_since = time.monotonic()
        try:
            while not self._stop:
                messages = self.source.poll(self.cfg.kafka.batch_messages, self.cfg.kafka.poll_timeout_s)
                self.stats.polls += 1
                if messages:
                    idle_since = time.monotonic()
                    self._ingest(messages)
                else:
                    if self.buffer and self._due_for_flush():
                        self.flush()
                    if idle_timeout_s is not None and time.monotonic() - idle_since > idle_timeout_s:
                        log.info("空闲超时，退出循环", extra={"idleTimeoutS": idle_timeout_s})
                        break

                if self._due_for_flush():
                    self.flush()

                if max_batches is not None and self.stats.batches >= max_batches and not self.buffer:
                    break
                self._maybe_report_lag()
        finally:
            self.flush()
            self.metrics.pipeline_up.set(0)
            log.info("采集循环结束", extra=self.stats.as_dict())
        return self.stats

    def stop(self) -> None:
        self._stop = True

    # ------------------------------------------------------------------
    def _ingest(self, messages: list[Message]) -> None:
        for msg in messages:
            self.stats.consumed += 1
            row = self._handle(msg)
            if row is not None:
                self.buffer.append(row)
            self.pending_offsets[msg.position] = msg.next_offset
        self.metrics.buffer_rows.set(len(self.buffer))
        if len(self.buffer) >= self.cfg.writer.flush_rows or (
            not self.buffer and self.pending_offsets
        ):
            # 纯 DLQ poll 批次没有 Bronze 行，必须立即提交已持久化死信的位点，
            # 不能等到 30 秒 flush interval 或消费者空闲/退出。
            self.flush()

    def _handle(self, msg: Message) -> dict[str, Any] | None:
        ingest_id = self._ulid.new()
        try:
            doc = decode(msg.value)
            self.validator.validate(doc)
            env = build_envelope(doc)
        except EnvelopeError as exc:
            self._reject(msg, exc.code, exc.message, exc.detail)
            return None
        except Exception as exc:  # noqa: BLE001 - 单条异常不得中断整批
            self._reject(msg, "E999", f"解析异常：{exc}")
            return None

        # 契约层已经用 enum 拦了未注册来源，这里是第二道：防 schema 与注册表漂移
        source = self.registry.get(env.source_system, env.source_event_type)
        if source is None:
            self._reject(
                msg,
                "E002",
                f"来源未注册：{env.source_system}.{env.source_event_type}",
                {"sourceSystem": env.source_system, "sourceEventType": env.source_event_type},
            )
            return None

        violations = self.dq.check(env, msg, source, now=self._clock())
        blocking = [v for v in violations if v.blocking]
        for violation in violations:
            self.metrics.dq_violations.labels(
                rule=violation.rule, severity=violation.severity
            ).inc()
            log.warning(
                "数据质量规则命中",
                extra={
                    "rule": violation.rule,
                    "severity": violation.severity,
                    "topic": msg.topic,
                    "partition": msg.partition,
                    "offset": msg.offset,
                    "detail": dict(violation.detail),
                },
            )
        if blocking:
            first = blocking[0]
            self._reject(msg, first.rule, first.message, dict(first.detail))
            return None

        digest = normalize.payload_hash(env)
        dedupe_key = normalize.build_dedupe_key(env, msg, digest)
        duplicate_of = self.dedupe.observe(dedupe_key, ingest_id)
        self.metrics.dedupe_entries.set(len(self.dedupe))
        if duplicate_of is not None:
            self.stats.duplicates += 1

        row = normalize.build_row(
            env,
            msg,
            source,
            normalize.NormalizeContext(protector=self.protector, tokenizer=self.tokenizer),
            ingest_id=ingest_id,
            ingested_at=self._clock(),
            duplicate_of=duplicate_of,
        )
        self.metrics.consumed.labels(result="duplicate" if duplicate_of else "ok").inc()
        return row

    def _reject(
        self,
        msg: Message,
        code: str,
        message: str,
        detail: Mapping[str, Any] | None = None,
    ) -> None:
        self.stats.invalid += 1
        self.metrics.consumed.labels(result="invalid").inc()
        self.metrics.dlq_writes.labels(reason=code).inc()
        self.dlq.write(
            build_record(
                msg,
                code=code,
                message=message,
                protector=self.protector,
                detail=dict(detail or {}),
            )
        )

    # ------------------------------------------------------------------
    def _due_for_flush(self) -> bool:
        if not self.buffer and not self.pending_offsets:
            return False
        return (
            (bool(self.buffer) and len(self.buffer) >= self.cfg.writer.flush_rows)
            or (time.monotonic() - self._last_flush) >= self.cfg.writer.flush_interval_s
        )

    def flush(self) -> None:
        """先持久化 Bronze（如有），再提交已处理消息的位点。

        纯 DLQ 批次没有 Bronze 行，但 DLQ 写入已在 _reject 中同步确认，
        仍必须提交其位点；否则全坏消息批次会被无限重放。
        """

        if not self.buffer and not self.pending_offsets:
            return
        rows, self.buffer = self.buffer, []
        offsets = dict(self.pending_offsets)
        result = None
        try:
            if rows:
                result = self.writer.write(rows, offsets)
        except Exception:
            # 行放回缓冲区，位点不提交；由上层决定退出重启还是继续重试
            self.buffer = rows + self.buffer
            self.metrics.buffer_rows.set(len(self.buffer))
            raise

        if result is not None:
            self.stats.written += result.rows
            self.stats.batches += 1
        self.metrics.buffer_rows.set(len(self.buffer))

        # 无论 Kafka commit 成败都启动下一次重试间隔，避免失败时在热循环中
        # 每次 poll 都重复提交；失败时 pending_offsets 仍保留。
        self._last_flush = time.monotonic()
        try:
            self.source.commit(offsets)
            self.stats.offset_commits += 1
            # 仅在 Kafka 确认提交成功后清理；失败时保留，以便后续重试。
            self.pending_offsets.clear()
        except Exception as exc:  # noqa: BLE001 - 位点提交失败可重放，不致命
            self.metrics.offset_commit_failures.inc()
            log.error(
                "Kafka 位点提交失败（已持久化数据/DLQ 将在重放时幂等处理）",
                extra={"error": str(exc), "offsets": len(offsets)},
            )

        if result is not None:
            log.info(
                "Bronze 批次已提交",
                extra={
                    "batchId": result.batch_id,
                    "rows": result.rows,
                    "duplicates": result.duplicates,
                    "attempts": result.attempts,
                    "elapsedS": round(result.elapsed_s, 3),
                    "alreadyCommitted": result.already_committed,
                    "snapshotId": result.snapshot_id,
                },
            )
        else:
            log.info("仅 DLQ 批次位点已提交", extra={"offsets": len(offsets)})

    # ------------------------------------------------------------------
    def _maybe_report_lag(self, interval_s: float = 30.0) -> None:
        now = time.monotonic()
        if now - self._last_lag_at < interval_s:
            return
        self._last_lag_at = now
        try:
            ends = self.source.end_offsets()
        except Exception as exc:  # noqa: BLE001
            log.debug("获取水位失败", extra={"error": str(exc)})
            return
        for (topic, partition), end in ends.items():
            position = self.pending_offsets.get((topic, partition))
            if position is None:
                continue
            self.metrics.consumer_lag.labels(topic=topic, partition=str(partition)).set(
                max(end - position, 0)
            )

    # ------------------------------------------------------------------
    def close(self) -> None:
        try:
            self.flush()
        finally:
            try:
                self.source.close()
            finally:
                self.dlq.close()


def seed_dedupe(table: Table, cache: DedupeCache, days: int, *, now: datetime | None = None) -> int:
    """从最近 `days` 天分区回填去重缓存（只取首次出现的行）。"""

    if days <= 0:
        return 0
    now = now or datetime.now(timezone.utc).replace(tzinfo=None)
    since = (now - timedelta(days=days)).replace(hour=0, minute=0, second=0, microsecond=0)
    scan = table.scan(
        row_filter=GreaterThanOrEqual("event_time", since),
        selected_fields=("dedupe_key", "ingest_id", "is_duplicate"),
    )
    seeded = 0
    for batch in scan.to_arrow_batch_reader():
        mask = pc.equal(batch.column("is_duplicate"), False)
        keys = batch.column("dedupe_key").filter(mask).to_pylist()
        idents = batch.column("ingest_id").filter(mask).to_pylist()
        seeded += cache.seed(zip(keys, idents))
    return seeded


def today_utc() -> date:
    return datetime.now(timezone.utc).date()
