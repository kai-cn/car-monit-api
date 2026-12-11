"""Kafka 消息的统一表示。

不直接暴露 confluent_kafka.Message，原因有两个：
1. 测试要能构造消息，不该依赖 broker 或 C 扩展；
2. `raw_ref`、`dedupe_key` 需要 topic/partition/offset 三元组，抽象成值对象后
   这两处的拼装逻辑只写一次。
"""

from __future__ import annotations

from dataclasses import dataclass, field


@dataclass(frozen=True)
class Message:
    topic: str
    partition: int
    offset: int
    value: bytes
    key: bytes | None = None
    timestamp_ms: int | None = None
    headers: dict[str, bytes] = field(default_factory=dict)

    @property
    def position(self) -> tuple[str, int]:
        return (self.topic, self.partition)

    @property
    def next_offset(self) -> int:
        return self.offset + 1

    @property
    def raw_ref(self) -> str:
        return f"bronze://{self.topic}/{self.partition}/{self.offset}"

    def header_str(self, name: str) -> str | None:
        value = self.headers.get(name)
        if value is None:
            return None
        try:
            return value.decode("utf-8")
        except UnicodeDecodeError:
            return None
