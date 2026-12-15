"""分布式 ID 生成：ULID、64 位雪花（Snowflake）与 UUIDv7。

为什么不用 uuid4：
- ULID 前缀单调，Iceberg 里按 `ingest_id` 排序即近似按时间排序；
- 26 字符定长，落库、日志、Kafka header 都不用变长处理；
- 同毫秒内自增（monotonic），排序稳定，不会出现"后写入的 id 更小"。

物理主键优化（docs/flink/29）需要两类有序 ID：
- `SnowflakeIdFactory`：64 位 bigint（8 字节），高位毫秒时间，索引顺序写；
- `Uuid7Factory`：128 位 UUIDv7（RFC 9562），时间有序，兼容 uuid 列。

只依赖标准库，避免为一个 id 生成器引三方包。
"""

from __future__ import annotations

import os
import threading
import time
import uuid

_ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
_DECODE = {c: i for i, c in enumerate(_ALPHABET)}
_DECODE.update({c.lower(): i for c, i in list(_DECODE.items())})
_DECODE.update({"i": 1, "l": 1, "o": 0})  # Crockford 的易混字符归一

_TIME_LEN = 10
_RAND_LEN = 16
_MAX_RAND = (1 << 80) - 1


def _encode(value: int, length: int) -> str:
    chars = []
    for _ in range(length):
        chars.append(_ALPHABET[value & 0x1F])
        value >>= 5
    return "".join(reversed(chars))


def encode(timestamp_ms: int, randomness: int) -> str:
    if not 0 <= timestamp_ms < (1 << 48):
        raise ValueError("timestamp 超出 ULID 48 位范围")
    if not 0 <= randomness <= _MAX_RAND:
        raise ValueError("randomness 超出 ULID 80 位范围")
    return _encode(timestamp_ms, _TIME_LEN) + _encode(randomness, _RAND_LEN)


def decode(value: str) -> tuple[int, int]:
    if len(value) != 26:
        raise ValueError("ULID 长度必须是 26")
    ts = 0
    for ch in value[:_TIME_LEN]:
        ts = (ts << 5) | _DECODE[ch]
    rand = 0
    for ch in value[_TIME_LEN:]:
        rand = (rand << 5) | _DECODE[ch]
    return ts, rand


def is_valid(value: str) -> bool:
    if not isinstance(value, str) or len(value) != 26:
        return False
    try:
        decode(value)
    except (KeyError, ValueError):
        return False
    return True


class UlidFactory:
    """线程安全、同毫秒单调的 ULID 工厂。"""

    def __init__(self, source: bytes | None = None) -> None:
        self._lock = threading.Lock()
        self._last_ms = -1
        self._last_rand = 0
        self._source = source

    def _random_bits(self) -> int:
        if self._source is not None:
            # 测试用：把固定字节铺满 80 位，保证可复现
            buf = (self._source * 10)[:10]
            return int.from_bytes(buf, "big")
        return int.from_bytes(os.urandom(10), "big")

    def new(self, timestamp_ms: int | None = None) -> str:
        with self._lock:
            now = int(time.time() * 1000) if timestamp_ms is None else int(timestamp_ms)
            if now > self._last_ms:
                self._last_ms = now
                self._last_rand = self._random_bits()
            else:
                # 时钟回拨或同毫秒：沿用上次时间戳并自增，保证严格单调
                self._last_rand += 1
                if self._last_rand > _MAX_RAND:
                    self._last_ms += 1
                    self._last_rand = self._random_bits()
            return encode(self._last_ms, self._last_rand)


_DEFAULT = UlidFactory()


def new_ulid(timestamp_ms: int | None = None) -> str:
    return _DEFAULT.new(timestamp_ms)


def ulid_time_ms(value: str) -> int:
    return decode(value)[0]


# ---------------------------------------------------------------------------
# 64 位雪花 ID：1 位符号(0) | 41 位毫秒时间 | 10 位 worker | 12 位序列
# ---------------------------------------------------------------------------

SNOWFLAKE_EPOCH_MS = 1_704_067_200_000  # 2024-01-01T00:00:00Z
_SNOWFLAKE_WORKER_BITS = 10
_SNOWFLAKE_SEQUENCE_BITS = 12
_SNOWFLAKE_MAX_WORKER = (1 << _SNOWFLAKE_WORKER_BITS) - 1
_SNOWFLAKE_MAX_SEQUENCE = (1 << _SNOWFLAKE_SEQUENCE_BITS) - 1
_SNOWFLAKE_TIME_SHIFT = _SNOWFLAKE_WORKER_BITS + _SNOWFLAKE_SEQUENCE_BITS  # 22
_SNOWFLAKE_MAX_ELAPSED = (1 << 41) - 1


class SnowflakeIdFactory:
    """线程安全、同毫秒单调的 64 位雪花 ID 工厂。

    `worker_id` 由部署配置 / 租约分配（0..1023），**不要硬编码**：
    两个进程共用同一个 worker_id 会在同一毫秒产生相同 ID。
    时钟回拨沿用上次时间戳并自增序列（与 `UlidFactory` 一致的"单调优先"策略），
    序列溢出时把逻辑时间 +1 ms，宁可短暂超前也不发出更小的值。
    """

    def __init__(self, worker_id: int, epoch_ms: int = SNOWFLAKE_EPOCH_MS) -> None:
        if not 0 <= worker_id <= _SNOWFLAKE_MAX_WORKER:
            raise ValueError(f"worker_id 必须在 0..{_SNOWFLAKE_MAX_WORKER} 之间")
        if epoch_ms < 0:
            raise ValueError("epoch_ms 不能为负")
        self.worker_id = worker_id
        self.epoch_ms = epoch_ms
        self._lock = threading.Lock()
        self._last_ms = -1
        self._sequence = 0

    def new(self, timestamp_ms: int | None = None) -> int:
        with self._lock:
            now = int(time.time() * 1000) if timestamp_ms is None else int(timestamp_ms)
            if now > self._last_ms:
                self._last_ms = now
                self._sequence = 0
            else:
                # 同毫秒或时钟回拨：沿用上次时间戳并自增，保证严格单调
                self._sequence += 1
                if self._sequence > _SNOWFLAKE_MAX_SEQUENCE:
                    self._last_ms += 1
                    self._sequence = 0
            elapsed = self._last_ms - self.epoch_ms
            if elapsed < 0:
                raise ValueError("timestamp_ms 早于 epoch_ms，无法生成 41 位时间戳")
            if elapsed > _SNOWFLAKE_MAX_ELAPSED:
                raise ValueError("timestamp_ms 超出 41 位范围")
            return (
                (elapsed << _SNOWFLAKE_TIME_SHIFT)
                | (self.worker_id << _SNOWFLAKE_SEQUENCE_BITS)
                | self._sequence
            )

    def decode(self, value: int) -> tuple[int, int, int]:
        """返回 `(timestamp_ms, worker_id, sequence)`。"""
        if not isinstance(value, int) or isinstance(value, bool):
            raise ValueError("雪花 ID 必须是整数")
        if not 0 <= value < (1 << 63):
            raise ValueError("雪花 ID 必须是 63 位正整数")
        sequence = value & _SNOWFLAKE_MAX_SEQUENCE
        worker_id = (value >> _SNOWFLAKE_SEQUENCE_BITS) & _SNOWFLAKE_MAX_WORKER
        elapsed = value >> _SNOWFLAKE_TIME_SHIFT
        return elapsed + self.epoch_ms, worker_id, sequence


# ---------------------------------------------------------------------------
# UUIDv7（RFC 9562）：48 位毫秒时间 | 4 位版本(7) | 12 位计数 | 2 位变体(10) | 62 位随机
# ---------------------------------------------------------------------------

_UUID7_VERSION = 7
_UUID7_VARIANT = 0b10
_UUID7_MAX_SEQ = (1 << 12) - 1
_UUID7_RAND_B_MASK = (1 << 62) - 1


class Uuid7Factory:
    """线程安全、同毫秒单调的 UUIDv7 工厂。

    同一毫秒内用 12 位计数自增（跨毫秒重置）；时钟回拨沿用上次时间戳，
    不产生比已发 UUID 更小的值。`source` 仅用于测试注入确定性随机字节。
    """

    def __init__(self, source: bytes | None = None) -> None:
        self._lock = threading.Lock()
        self._last_ms = -1
        self._seq = 0
        self._rand_b = 0
        self._source = source

    def _random_62(self) -> int:
        if self._source is not None:
            buf = (self._source * 8)[:8]
        else:
            buf = os.urandom(8)
        return int.from_bytes(buf, "big") & _UUID7_RAND_B_MASK

    def new(self, timestamp_ms: int | None = None) -> str:
        with self._lock:
            now = int(time.time() * 1000) if timestamp_ms is None else int(timestamp_ms)
            if now > self._last_ms:
                self._last_ms = now
                self._seq = 0
                self._rand_b = self._random_62()
            else:
                self._seq += 1
                if self._seq > _UUID7_MAX_SEQ:
                    self._last_ms += 1
                    self._seq = 0
                    self._rand_b = self._random_62()
            if not 0 <= self._last_ms < (1 << 48):
                raise ValueError("timestamp_ms 超出 48 位范围")
            value = (
                (self._last_ms << 80)
                | (_UUID7_VERSION << 76)
                | (self._seq << 64)
                | (_UUID7_VARIANT << 62)
                | self._rand_b
            )
            return str(uuid.UUID(int=value))


_UUID7_DEFAULT = Uuid7Factory()


def new_uuid7(timestamp_ms: int | None = None) -> str:
    return _UUID7_DEFAULT.new(timestamp_ms)


def uuid7_time_ms(value: str | uuid.UUID) -> int:
    """取 UUIDv7 的 48 位毫秒时间戳；不是 v7 或变体不对则抛 `ValueError`。"""
    parsed = value if isinstance(value, uuid.UUID) else uuid.UUID(str(value))
    if parsed.version != _UUID7_VERSION:
        raise ValueError(f"不是 UUIDv7（version={parsed.version}）")
    if parsed.variant != uuid.RFC_4122:
        raise ValueError("UUIDv7 变体不是 RFC 4122")
    return parsed.int >> 80


def is_valid_uuid7(value: str | uuid.UUID) -> bool:
    try:
        uuid7_time_ms(value)
    except (ValueError, AttributeError):
        return False
    return True
