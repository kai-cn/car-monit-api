"""去重缓存。

Bronze 是 append-only：重复投递**照样落一行**，只是标 `is_duplicate=true` 并指回首个
`ingest_id`。所以这里不是"过滤"，是"认亲"。

为什么用内存缓存而不是每次查表：
- 50,000 条/s 下做 Iceberg 反查不现实；
- 重复绝大多数发生在分钟级（生产者重试、消费者 rebalance 重放），窗口很短。

代价与边界（必须说清楚）：
- 缓存只在最近 `seed_days` 天分区内回填；超出窗口的重复仍会写入但不打标；
- 缓存满了按 LRU 淘汰，淘汰后可能漏标 —— `dedupe_evictions_total` 会涨，需要告警；
- 漏标不影响正确性：Silver 按 `eventId` 去重，Gold 按窗口重算。
"""

from __future__ import annotations

import time
from collections import OrderedDict
from typing import Callable, Iterable

DEFAULT_MAX_ENTRIES = 2_000_000
DEFAULT_TTL_S = 3 * 24 * 3600


class DedupeCache:
    def __init__(
        self,
        max_entries: int = DEFAULT_MAX_ENTRIES,
        ttl_s: float = DEFAULT_TTL_S,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        if max_entries <= 0:
            raise ValueError("max_entries 必须 > 0")
        self.max_entries = max_entries
        self.ttl_s = ttl_s
        self._clock = clock
        self._data: "OrderedDict[str, tuple[str, float]]" = OrderedDict()
        self.evictions = 0
        self.expired = 0
        self.seeded = 0

    def __len__(self) -> int:
        return len(self._data)

    def seed(self, items: Iterable[tuple[str, str]]) -> int:
        """回填 (dedupe_key, 首个 ingest_id)。重复 key 保留更早的 ingest_id。"""

        now = self._clock()
        count = 0
        for key, ingest_id in items:
            if not key or not ingest_id:
                continue
            existing = self._data.get(key)
            if existing is None:
                self._data[key] = (ingest_id, now)
                count += 1
            elif ingest_id < existing[0]:
                # ULID 单调，字典序小即更早
                self._data[key] = (ingest_id, existing[1])
            self._trim()
        self.seeded += count
        return count

    def observe(self, key: str, ingest_id: str) -> str | None:
        """登记一次投递。返回 `duplicate_of`（首次的 ingest_id）或 None。"""

        now = self._clock()
        entry = self._data.get(key)
        if entry is not None:
            first_id, ts = entry
            if self.ttl_s <= 0 or now - ts <= self.ttl_s:
                self._data.move_to_end(key)
                return first_id
            self.expired += 1
            del self._data[key]

        self._data[key] = (ingest_id, now)
        self._data.move_to_end(key)
        self._trim()
        return None

    def _trim(self) -> None:
        while len(self._data) > self.max_entries:
            self._data.popitem(last=False)
            self.evictions += 1

    def stats(self) -> dict[str, int]:
        return {
            "entries": len(self._data),
            "max_entries": self.max_entries,
            "seeded": self.seeded,
            "evictions": self.evictions,
            "expired": self.expired,
        }

    def clear(self) -> None:
        self._data.clear()
