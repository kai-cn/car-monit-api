"""死信。

原则：**坏消息不能阻塞好数据**。单条事件校验失败就写死信并继续，绝不让一批
两万条因为一条脏数据整体回滚——那样会让一个字段的脏值停掉整条采集链路。

死信内容保留原始字节（base64）+ 错误码 + 位点，保证可重放、可追责。
"""

from __future__ import annotations

import base64
import json
import os
import threading
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Protocol

from .crypto import PayloadProtector
from .logging import get_logger
from .message import Message

log = get_logger("lakehouse.dlq")


class DeadLetterSink(Protocol):
    def write(self, record: dict[str, Any]) -> None: ...
    def close(self) -> None: ...


class NullDeadLetter:
    """没配死信目的地时用：只打日志，不落盘。"""

    def write(self, record: dict[str, Any]) -> None:
        log.error(
            "事件进入死信（未配置死信目的地）",
            extra={
                "code": record.get("code"),
                "topic": record.get("topic"),
                "partition": record.get("partition"),
                "offset": record.get("offset"),
                "message": record.get("message"),
            },
        )

    def close(self) -> None:  # pragma: no cover - 无资源
        pass


class JsonlDeadLetter:
    """按行追加的 JSONL。适合单机/预发，生产建议直接进 Kafka 死信主题。"""

    def __init__(self, path: str | Path) -> None:
        self.path = Path(path)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.Lock()

    def write(self, record: dict[str, Any]) -> None:
        line = json.dumps(record, ensure_ascii=False, default=str)
        with self._lock:
            with self.path.open("a", encoding="utf-8") as handle:
                handle.write(line + "\n")

    def close(self) -> None:  # pragma: no cover - 文件句柄即开即关
        pass


class KafkaDeadLetter:
    """生产用：写 Kafka 死信主题（注册表 dlq.topic）。"""

    def __init__(self, bootstrap: str, topic: str, options: dict[str, Any] | None = None) -> None:
        from confluent_kafka import Producer  # 延迟导入，测试无需装

        self.topic = topic
        conf = {"bootstrap.servers": bootstrap, "acks": "all", "enable.idempotence": True}
        conf.update(options or {})
        self._producer = Producer(conf)

    def write(self, record: dict[str, Any]) -> None:
        body = json.dumps(record, ensure_ascii=False, default=str).encode("utf-8")
        delivery_errors: list[Exception] = []

        def on_delivery(error: Any, _message: Any) -> None:
            if error is not None:
                delivery_errors.append(RuntimeError(f"Kafka DLQ delivery failed: {error}"))

        # A successful produce() only means the record entered the local producer queue.
        # Wait for broker delivery before allowing the source offset to advance.
        self._producer.produce(self.topic, value=body, callback=on_delivery)
        remaining = self._producer.flush(10)
        if remaining:
            raise TimeoutError(f"Kafka DLQ delivery timed out: {remaining} message(s) remain")
        if delivery_errors:
            raise delivery_errors[0]

    def close(self) -> None:
        remaining = self._producer.flush(10)
        if remaining:
            raise TimeoutError(f"Kafka DLQ close timed out: {remaining} message(s) remain")


class MultiDeadLetter:
    def __init__(self, *sinks: DeadLetterSink) -> None:
        self.sinks = sinks

    def write(self, record: dict[str, Any]) -> None:
        # Fail closed: the caller must not commit the source offset unless every
        # configured DLQ sink has durably accepted the record. Earlier sinks may
        # already have written it, so downstream DLQ consumers must deduplicate by
        # (topic, partition, offset) when fan-out is configured.
        for sink in self.sinks:
            try:
                sink.write(record)
            except Exception as exc:
                log.exception(
                    "死信写入失败，阻止源位点提交",
                    extra={"sink": type(sink).__name__, "error": str(exc)},
                )
                raise

    def close(self) -> None:
        errors: list[Exception] = []
        for sink in self.sinks:
            try:
                sink.close()
            except Exception as exc:
                errors.append(exc)
                log.exception("死信 Sink 关闭失败", extra={"sink": type(sink).__name__})
        if errors:
            raise RuntimeError(f"{len(errors)} DLQ sink(s) failed to close") from errors[0]


def build_record(
    msg: Message,
    *,
    code: str,
    message: str,
    protector: PayloadProtector,
    detail: dict[str, Any] | None = None,
    severity: str = "error",
) -> dict[str, Any]:
    # 原始事件和 Kafka key 都可能包含车牌等 PII。不能把 rawPreview/key 明文写进
    # DLQ；把两者一起交给与 Bronze 相同的 PayloadProtector（生产强制 AES-GCM）。
    protected = protector.protect(
        {
            "rawB64": base64.b64encode(msg.value).decode("ascii"),
            "keyB64": base64.b64encode(msg.key).decode("ascii") if msg.key else None,
        }
    )
    return {
        "ts": datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z"),
        "code": code,
        "severity": severity,
        "message": message,
        "detail": detail or {},
        "topic": msg.topic,
        "partition": msg.partition,
        "offset": msg.offset,
        "keySha256": __import__("hashlib").sha256(msg.key).hexdigest() if msg.key else None,
        "rawLen": len(msg.value),
        "rawB64": base64.b64encode(protected).decode("ascii"),
        "rawProtection": protector.mode,
        "rawSchemaVersion": 1,
        "rawPreview": None,
    }


def _safe_key(key: bytes | None) -> str | None:
    if not key:
        return None
    try:
        return key.decode("utf-8")
    except UnicodeDecodeError:
        return base64.b64encode(key).decode("ascii")


def _preview(value: bytes, limit: int = 512) -> str:
    try:
        return value[:limit].decode("utf-8", errors="replace")
    except Exception:  # noqa: BLE001
        return ""


def from_env(dlq_path: str, dlq_topic: str, kafka_bootstrap: str) -> DeadLetterSink:
    """按配置挑一个死信实现；两个都配就都写（文件留档 + Kafka 供下游重放）。"""

    sinks: list[DeadLetterSink] = []
    if dlq_path:
        sinks.append(JsonlDeadLetter(dlq_path))
    if dlq_topic:
        try:
            sinks.append(KafkaDeadLetter(kafka_bootstrap, dlq_topic))
        except Exception as exc:  # noqa: BLE001 - 配置了权威 Kafka DLQ 就不能静默降级
            log.exception("Kafka 死信初始化失败，拒绝启动归档消费者")
            raise RuntimeError("Kafka DLQ 初始化失败，拒绝降级到本地文件/日志") from exc
    if not sinks:
        raise RuntimeError(
            "未配置可靠的 DLQ 目的地；必须设置 LAKEHOUSE_DLQ_TOPIC（生产）或 "
            "LAKEHOUSE_DLQ_PATH（本地/测试），禁止仅记录日志后提交源位点"
        )
    if len(sinks) == 1:
        return sinks[0]
    return MultiDeadLetter(*sinks)


def ensure_dir(path: str) -> None:
    if path:
        os.makedirs(Path(path).parent, exist_ok=True)
