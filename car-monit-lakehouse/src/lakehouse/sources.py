"""消息来源。

`Source` 是唯一与 Kafka 耦合的地方，抽象出来之后：
- 测试可以用 `ReplaySource` 精确重放"重复投递""乱序""脏数据"，不用起 broker；
- 生产用 `KafkaSource`，手动提交位点（`enable.auto.commit=False`），
  只有 Iceberg 提交成功后才提交位点。

位点语义统一为 **next offset**：`commit({("t",0): 101})` 表示 101 之前的都处理完了。
"""

from __future__ import annotations

import json
import time
from pathlib import Path
from typing import Any, Iterable, Mapping, Protocol, Sequence

from .config import KafkaConfig
from .logging import get_logger
from .message import Message

log = get_logger("lakehouse.source")

OffsetKey = tuple[str, int]


class Source(Protocol):
    def poll(self, max_messages: int, timeout: float) -> list[Message]: ...
    def commit(self, offsets: Mapping[OffsetKey, int]) -> None: ...
    def seek(self, offsets: Mapping[OffsetKey, int]) -> None: ...
    def assignment(self) -> list[OffsetKey]: ...
    def end_offsets(self, partitions: Sequence[OffsetKey] | None = None) -> dict[OffsetKey, int]: ...
    def close(self) -> None: ...


class KafkaSource:
    def __init__(
        self,
        cfg: KafkaConfig,
        *,
        topics: Sequence[str] | None = None,
    ) -> None:
        from confluent_kafka import Consumer  # 延迟导入

        self.cfg = cfg
        self.topics = list(topics or [cfg.topic])
        self._pending_seek: dict[OffsetKey, int] = {}
        self._cooperative = (
            "cooperative" in (cfg.consumer_options().get("partition.assignment.strategy") or "")
        )
        self._consumer = Consumer(cfg.consumer_options())
        # 位点必须在 rebalance 回调里应用：等到 poll 之后再 seek，第一批消息已经从
        # earliest 读进来了（新消费组场景），等于白读一遍历史。
        self._consumer.subscribe(
            self.topics, on_assign=self._on_assign, on_revoke=self._on_revoke
        )

    # ------------------------------------------------------------------
    def _on_assign(self, consumer: Any, partitions: list[Any]) -> None:
        applied = 0
        for tp in partitions:
            key = (tp.topic, tp.partition)
            if key in self._pending_seek:
                tp.offset = self._pending_seek.pop(key)
                applied += 1
        # cooperative 协议要求增量分配；一次性 assign 会把消费者打成 Erroneous state
        if self._cooperative:
            consumer.incremental_assign(partitions)
        else:
            consumer.assign(partitions)
        if applied:
            log.info("rebalance 时按恢复位点 seek", extra={"partitions": applied})

    def _on_revoke(self, consumer: Any, partitions: list[Any]) -> None:
        if self._cooperative:
            consumer.incremental_unassign(partitions)
        else:
            consumer.unassign()

    def poll(self, max_messages: int, timeout: float) -> list[Message]:
        raw = self._consumer.consume(num_messages=max_messages, timeout=timeout)
        out: list[Message] = []
        for item in raw:
            if item is None:
                continue
            error = item.error()
            if error is not None:
                # 分区 EOF 不是错误，忽略；其余记录后继续
                if not getattr(error, "fatal", lambda: False)():
                    log.warning("消费返回错误", extra={"error": str(error)})
                    continue
                raise RuntimeError(f"Kafka 致命错误：{error}")
            out.append(
                Message(
                    topic=item.topic(),
                    partition=item.partition(),
                    offset=item.offset(),
                    value=item.value() or b"",
                    key=item.key(),
                    timestamp_ms=item.timestamp()[1] if item.timestamp() else None,
                    headers=dict(item.headers() or []),
                )
            )
        return out

    def commit(self, offsets: Mapping[OffsetKey, int]) -> None:
        if not offsets:
            return
        from confluent_kafka import TopicPartition

        tps = [TopicPartition(topic, partition, offset) for (topic, partition), offset in offsets.items()]
        self._consumer.commit(offsets=tps, asynchronous=False)

    def seek(self, offsets: Mapping[OffsetKey, int]) -> None:
        """记录待应用的位点；已有分配则立即 seek，否则等下一次 rebalance。"""

        self._pending_seek.update(offsets)
        from confluent_kafka import TopicPartition

        for tp in self._consumer.assignment():
            key = (tp.topic, tp.partition)
            if key in self._pending_seek:
                self._consumer.seek(TopicPartition(tp.topic, tp.partition, self._pending_seek.pop(key)))

    def assignment(self) -> list[OffsetKey]:
        return [(tp.topic, tp.partition) for tp in self._consumer.assignment()]

    def end_offsets(self, partitions: Sequence[OffsetKey] | None = None) -> dict[OffsetKey, int]:
        keys = list(partitions) if partitions is not None else self.assignment()
        result: dict[OffsetKey, int] = {}
        from confluent_kafka import TopicPartition

        for topic, partition in keys:
            try:
                _, high = self._consumer.get_watermark_offsets(
                    TopicPartition(topic, partition), timeout=5.0, cached=False
                )
                result[(topic, partition)] = high
            except Exception as exc:  # noqa: BLE001
                log.warning(
                    "获取分区水位失败",
                    extra={"topic": topic, "partition": partition, "error": str(exc)},
                )
        return result

    def close(self) -> None:
        try:
            self._consumer.close()
        except Exception:  # noqa: BLE001
            pass


class ReplaySource:
    """从内存/JSONL 重放，测试与本地联调用。

    JSONL 每行两种写法：
      {"topic":"t","partition":0,"offset":1,"value":{...信封...}}
      {...信封...}                      # 自动分配 offset
    """

    def __init__(self, messages: Iterable[Message]) -> None:
        self._messages = sorted(messages, key=lambda m: (m.topic, m.partition, m.offset))
        self._position: dict[OffsetKey, int] = {}
        for msg in self._messages:
            key = msg.position
            self._position[key] = min(self._position.get(key, msg.offset), msg.offset)
        self.committed: dict[OffsetKey, int] = {}
        self.commits = 0

    @classmethod
    def from_jsonl(cls, path: str | Path) -> "ReplaySource":
        messages: list[Message] = []
        counters: dict[OffsetKey, int] = {}
        for line in Path(path).read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            record = json.loads(line)
            topic = record.get("topic", "traffic.raw.v1")
            partition = int(record.get("partition", 0))
            key = (topic, partition)
            offset = record.get("offset")
            if offset is None:
                offset = counters.get(key, 0)
            counters[key] = int(offset) + 1
            value = record.get("value", record)
            payload = value if isinstance(value, str) else json.dumps(value, ensure_ascii=False)
            messages.append(
                Message(
                    topic=topic,
                    partition=partition,
                    offset=int(offset),
                    value=payload.encode("utf-8"),
                    key=(record.get("key") or "").encode("utf-8") or None,
                )
            )
        return cls(messages)

    def poll(self, max_messages: int, timeout: float) -> list[Message]:
        out: list[Message] = []
        for msg in self._messages:
            if len(out) >= max_messages:
                break
            if msg.offset >= self._position.get(msg.position, 0):
                out.append(msg)
                self._position[msg.position] = msg.offset + 1
        if not out:
            # 模拟 Kafka 的空轮询阻塞，否则回放模式会 100% 占 CPU
            time.sleep(min(timeout, 0.05))
        return out

    def commit(self, offsets: Mapping[OffsetKey, int]) -> None:
        self.committed.update(offsets)
        self.commits += 1

    def seek(self, offsets: Mapping[OffsetKey, int]) -> None:
        self._position.update(offsets)

    def assignment(self) -> list[OffsetKey]:
        return sorted(self._position)

    def end_offsets(self, partitions: Sequence[OffsetKey] | None = None) -> dict[OffsetKey, int]:
        result: dict[OffsetKey, int] = {}
        for msg in self._messages:
            key = msg.position
            result[key] = max(result.get(key, 0), msg.offset + 1)
        if partitions is not None:
            result = {k: v for k, v in result.items() if k in set(partitions)}
        return result

    def close(self) -> None:
        pass


def build_source(cfg: KafkaConfig, topics: Sequence[str] | None = None) -> Source:
    return KafkaSource(cfg, topics=topics)


def parse_jsonl_events(path: str | Path) -> list[dict[str, Any]]:
    """只取信封，用于生成样本/压测数据。"""

    out: list[dict[str, Any]] = []
    for line in Path(path).read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        record = json.loads(line)
        out.append(record.get("value", record))
    return out
