"""ULID 生成（Crockford Base32，48 位毫秒时间戳 + 80 位随机数）。

为什么不用 uuid4：
- ULID 前缀单调，Iceberg 里按 `ingest_id` 排序即近似按时间排序；
- 26 字符定长，落库、日志、Kafka header 都不用变长处理；
- 同毫秒内自增（monotonic），排序稳定，不会出现"后写入的 id 更小"。

只依赖标准库，避免为一个 id 生成器引三方包。
"""

from __future__ import annotations

import os
import threading
import time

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
