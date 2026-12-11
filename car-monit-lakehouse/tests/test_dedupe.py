"""去重缓存：认亲、TTL、LRU 淘汰。"""

from __future__ import annotations

from lakehouse.dedupe import DedupeCache


class FakeClock:
    def __init__(self) -> None:
        self.now = 0.0

    def __call__(self) -> float:
        return self.now

    def advance(self, seconds: float) -> None:
        self.now += seconds


def test_first_delivery_not_duplicate() -> None:
    cache = DedupeCache()
    assert cache.observe("k1", "01A") is None


def test_second_delivery_points_to_first() -> None:
    cache = DedupeCache()
    cache.observe("k1", "01A")
    assert cache.observe("k1", "01B") == "01A"
    assert cache.observe("k1", "01C") == "01A"


def test_seed_keeps_earliest_ingest_id() -> None:
    cache = DedupeCache()
    cache.seed([("k1", "01B"), ("k1", "01A")])
    assert cache.observe("k1", "01Z") == "01A"


def test_seed_skips_empty() -> None:
    cache = DedupeCache()
    assert cache.seed([("", "01A"), ("k1", "")]) == 0
    assert len(cache) == 0


def test_ttl_expiry_allows_new_first() -> None:
    clock = FakeClock()
    cache = DedupeCache(ttl_s=10, clock=clock)
    cache.observe("k1", "01A")
    clock.advance(11)
    assert cache.observe("k1", "01B") is None
    assert cache.expired == 1


def test_within_ttl_still_duplicate() -> None:
    clock = FakeClock()
    cache = DedupeCache(ttl_s=10, clock=clock)
    cache.observe("k1", "01A")
    clock.advance(9)
    assert cache.observe("k1", "01B") == "01A"


def test_lru_eviction_counted() -> None:
    cache = DedupeCache(max_entries=2)
    cache.observe("k1", "01A")
    cache.observe("k2", "01B")
    cache.observe("k3", "01C")
    assert len(cache) == 2
    assert cache.evictions == 1


def test_hit_refreshes_lru_order() -> None:
    cache = DedupeCache(max_entries=2)
    cache.observe("k1", "01A")
    cache.observe("k2", "01B")
    cache.observe("k1", "01C")  # 命中，k1 变最近
    cache.observe("k3", "01D")  # 淘汰 k2
    assert cache.observe("k1", "01E") == "01A"
    assert cache.observe("k2", "01F") is None


def test_stats() -> None:
    cache = DedupeCache(max_entries=10)
    cache.seed([("k1", "01A")])
    cache.observe("k1", "01B")
    stats = cache.stats()
    assert stats["entries"] == 1
    assert stats["seeded"] == 1
