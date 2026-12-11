"""Envelope → Bronze 行。

这一段是"契约落地"的全部逻辑，纯函数、无 IO，便于逐条断言：
`dedupe_key` 三种规则、`version_quality`、业务日按来源时区切、payload 加密、
车牌令牌化、墓碑标记。

刻意不做的事：
- 不做清洗（不改 payload 字段、不补默认值）——Bronze 要保真，清洗在 Silver；
- 不判断重复（由 DedupeCache 判定后传入 `duplicate_of`）；
- 不写 `ingested_at` 之外的时间（时间全部来自信封或平台时钟，可复现）。
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime
from typing import Any

from . import jcs
from .crypto import PayloadProtector, PlateTokenizer
from .envelope import Envelope, business_date
from .message import Message
from .registry import SourceDef

VERSION_QUALITY_ORDERED = "ORDERED"
VERSION_QUALITY_UNKNOWN = "SOURCE_VERSION_UNKNOWN"


@dataclass(frozen=True)
class NormalizeContext:
    protector: PayloadProtector
    tokenizer: PlateTokenizer
    archive_source: str = "KAFKA"


def payload_hash(env: Envelope) -> str:
    """信封自带就用自带的（DQ 会核对），缺了就现算，保证 dedupe_key 可用。"""

    if env.payload_hash:
        return env.payload_hash
    return jcs.payload_hash(
        {
            "sourceSystem": env.source_system,
            "sourceEventType": env.source_event_type,
            "sourceKey": env.source_key,
            "operation": env.operation,
            "payload": env.payload,
        }
    )


def version_quality(env: Envelope) -> str:
    return VERSION_QUALITY_ORDERED if env.source_version else VERSION_QUALITY_UNKNOWN


def build_dedupe_key(env: Envelope, msg: Message | None, digest: str) -> str:
    """02 §12.1 的三条规则，顺序不能换。

    1. 有 source_version：`event_id|source_version|operation`
    2. 无版本、有 Kafka 位点：`event_id|offset:{topic}:{partition}:{offset}`
    3. 都没有：`event_id|operation|payload_hash`
    """

    if env.source_version:
        return f"{env.event_id}|{env.source_version}|{env.operation}"
    if msg is not None:
        return f"{env.event_id}|offset:{msg.topic}:{msg.partition}:{msg.offset}"
    return f"{env.event_id}|{env.operation}|{digest}"


def build_row(
    env: Envelope,
    msg: Message,
    source: SourceDef,
    ctx: NormalizeContext,
    *,
    ingest_id: str,
    ingested_at: datetime,
    duplicate_of: str | None = None,
) -> dict[str, Any]:
    """构造一行 Bronze。列名与 `schema.COLUMNS` 完全一致。"""

    digest = payload_hash(env)
    dedupe_key = build_dedupe_key(env, msg, digest)
    tombstone = env.is_delete
    payload = {} if tombstone else env.payload

    plate_token = ctx.tokenizer.token(env.plate_group_key)
    plate_raw_cipher = (
        ctx.protector.protect({"plateRaw": env.plate_raw}) if env.plate_raw else None
    )

    return {
        "ingest_id": ingest_id,
        "event_id": env.event_id,
        "source_key": env.source_key,
        "source_version": env.source_version,
        "version_quality": version_quality(env),
        "operation": env.operation,
        "dedupe_key": dedupe_key,
        "payload_hash": digest,
        "is_duplicate": duplicate_of is not None,
        "duplicate_of": duplicate_of,
        "source_system": env.source_system,
        "source_event_type": env.source_event_type,
        "event_time": env.event_time,
        "ingest_time": env.ingest_time,
        "business_date": business_date(env.event_time, source.timezone),
        "kafka_topic": msg.topic,
        "kafka_partition": msg.partition,
        "kafka_offset": msg.offset,
        "raw_ref": msg.raw_ref,
        "schema_version": env.schema_version,
        "payload_cipher": ctx.protector.protect(payload),
        "plate_token": plate_token,
        "plate_raw_cipher": plate_raw_cipher,
        "tombstone": tombstone,
        "archive_source": ctx.archive_source,
        "ingested_at": ingested_at,
    }
