"""Bronze 写入器。

三个必须成立的性质：

1. **提交幂等**。每批带一个 `batch_id` 写进快照 summary。提交结果未知（网络断、
   catalog 超时）时先回查快照：batch_id 已在 → 认为成功，不再重写。否则重试会把
   同一批写两遍，虽然去重能吸收，但会凭空多出一批 `is_duplicate=true` 的噪声行。

2. **冲突可重试**。多副本并发提交时 Iceberg 抛 `CommitFailedException`，
   必须 refresh 后重试；不 refresh 会一直拿旧 metadata 撞墙。

3. **失败不静默**。重试用尽仍失败 → 抛 `WriteFailed`，由上层停止提交 Kafka 位点。
   宁可重复消费，不可丢数。
"""

from __future__ import annotations

import json
import random
import time
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any, Callable, Mapping

from pyiceberg.exceptions import CommitFailedException, CommitStateUnknownException
from pyiceberg.table import Table

from . import ids, offsets as offsets_mod, schema
from .config import WriterConfig
from .catalog import table_name
from .logging import get_logger
from .metrics import Metrics

log = get_logger("lakehouse.writer")

WRITER_VERSION = "car-monit-lakehouse/1.0.0"


class WriteFailed(RuntimeError):
    """提交最终失败。调用方必须不提交 Kafka 位点。"""


@dataclass(frozen=True)
class WriteResult:
    batch_id: str
    rows: int
    duplicates: int
    attempts: int
    elapsed_s: float
    already_committed: bool = False
    snapshot_id: int | None = None


class BronzeWriter:
    def __init__(
        self,
        table: Table,
        cfg: WriterConfig,
        *,
        metrics: Metrics | None = None,
        sleep: Callable[[float], None] = time.sleep,
        clock: Callable[[], float] = time.time,
    ) -> None:
        self._table = table
        self.cfg = cfg
        self.metrics = metrics
        self._sleep = sleep
        self._clock = clock

    @property
    def table(self) -> Table:
        return self._table

    def refresh(self) -> None:
        self._table.refresh()

    def write(
        self,
        rows: list[dict[str, Any]],
        offsets: Mapping[tuple[str, int], int],
    ) -> WriteResult:
        if not rows:
            return WriteResult(
                batch_id="", rows=0, duplicates=0, attempts=0, elapsed_s=0.0
            )

        started = self._clock()
        batch_id = ids.new_ulid()
        arrow = schema.rows_to_arrow(rows)
        duplicates = sum(1 for row in rows if row.get("is_duplicate"))

        last_error: Exception | None = None
        for attempt in range(1, self.cfg.max_retries + 1):
            if attempt > 1:
                try:
                    self._table.refresh()
                except Exception as exc:  # noqa: BLE001 - refresh 失败也要继续重试
                    log.warning("刷新表元数据失败，继续重试", extra={"error": str(exc)})
                if self._is_committed(batch_id):
                    log.info(
                        "批次已提交（提交结果未知后回查确认）",
                        extra={"batch_id": batch_id, "attempt": attempt},
                    )
                    return WriteResult(
                        batch_id=batch_id,
                        rows=len(rows),
                        duplicates=duplicates,
                        attempts=attempt,
                        elapsed_s=self._clock() - started,
                        already_committed=True,
                        snapshot_id=self._current_snapshot_id(),
                    )
                if self.metrics:
                    self.metrics.commit_retries.inc()

            # 每次尝试都基于当前快照重算合并位点：多副本各自只提交自己消费的分区，
            # 若快照只写本实例 pending_offsets，最新快照会缺少其他分区的位点（/v1/status
            # 汇总偏小，重启 seek 也会漏掉那些分区导致重复消费）。Iceberg 乐观并发保证
            # 发生冲突时下次 refresh 后会把对方的位点一起合并进来。
            merged_offsets = offsets_mod.merge_offsets(
                offsets_mod.offsets_from_table(self._table), offsets
            )
            props = {
                offsets_mod.BATCH_KEY: batch_id,
                offsets_mod.SUMMARY_KEY: offsets_mod.encode_offsets(merged_offsets),
                "lakehouse.rows": str(len(rows)),
                "lakehouse.duplicates": str(duplicates),
                "lakehouse.writer": WRITER_VERSION,
                "lakehouse.schema.version": "1",
            }
            try:
                self._table.append(arrow, snapshot_properties=props)
                elapsed = self._clock() - started
                self._record_success(len(rows), duplicates, elapsed)
                return WriteResult(
                    batch_id=batch_id,
                    rows=len(rows),
                    duplicates=duplicates,
                    attempts=attempt,
                    elapsed_s=elapsed,
                    snapshot_id=self._current_snapshot_id(),
                )
            except (CommitFailedException, CommitStateUnknownException) as exc:
                last_error = exc
                log.warning(
                    "Iceberg 提交未成功，准备重试",
                    extra={
                        "batch_id": batch_id,
                        "attempt": attempt,
                        "error": type(exc).__name__,
                        "detail": str(exc)[:300],
                    },
                )
                if attempt < self.cfg.max_retries:
                    # 指数退避 + 抖动：多副本同时重试时避免再次撞车
                    backoff = self.cfg.retry_backoff_s * (2 ** (attempt - 1))
                    self._sleep(backoff * (0.5 + random.random()))
            except Exception as exc:  # noqa: BLE001 - 非冲突错误不重试
                if self.metrics:
                    self.metrics.commit_failures.inc()
                raise WriteFailed(f"写入 Bronze 失败：{exc}") from exc

        if self.metrics:
            self.metrics.commit_failures.inc()
        raise WriteFailed(
            f"提交重试 {self.cfg.max_retries} 次仍失败：{last_error}"
        ) from last_error

    # ------------------------------------------------------------------
    def _is_committed(self, batch_id: str) -> bool:
        return batch_id in offsets_mod.batch_ids(self._table)

    def _current_snapshot_id(self) -> int | None:
        snapshot = self._table.current_snapshot()
        return snapshot.snapshot_id if snapshot else None

    def _record_success(self, rows: int, duplicates: int, elapsed: float) -> None:
        if not self.metrics:
            return
        self.metrics.written_rows.inc(rows)
        if duplicates:
            self.metrics.duplicates.labels(reason="dedupe_key").inc(duplicates)
        self.metrics.batch_rows.observe(rows)
        self.metrics.batch_duration.observe(elapsed)
        self.metrics.last_commit_ts.set(self._clock())
        self.metrics.last_commit_rows.set(rows)

    # ------------------------------------------------------------------
    def describe(self) -> dict[str, Any]:
        table = self._table
        return {
            "identifier": table_name(table),
            "location": table.location(),
            "schemaId": table.schema().schema_id,
            "columns": len(table.schema().fields),
            "partitionSpec": str(table.spec()),
            "properties": dict(table.properties),
            "snapshots": len(table.snapshots()),
        }


def utcnow() -> datetime:
    return datetime.now(timezone.utc).replace(tzinfo=None)


def dumps(value: Any) -> str:
    return json.dumps(value, ensure_ascii=False, sort_keys=True)
