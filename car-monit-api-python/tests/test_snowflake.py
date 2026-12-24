# -*- coding: utf-8 -*-
"""
@description Leaf-snowflake 生产化单元测试：18 号文档口径（2024 epoch + 10 位 worker + 12 位序列）、
             同毫秒单调/序列溢出、时钟回拨容忍与拒绝、启动期持久化回拨检测、
             worker_id 租约（静态配置 / 本机文件锁 / Redis 租约）、指标与健康探针。
@author Tencent Hunyuan Hy
@date 2026-12-24 10:57:49
@usage
    cd car-monit-api-python && python -m pytest tests/test_snowflake.py -q
@dependencies pytest；redis-py 不联网（使用内存 FakeRedis 验证 Redis 租约协议）
"""
from __future__ import annotations

import json
import threading

import pytest

from app.db import snowflake as snap

T0 = 1_800_000_000_000  # 远大于 2024 epoch 的毫秒时间戳


@pytest.fixture(autouse=True)
def _reset_default_snowflake():
    snap.shutdown_snowflake()
    yield
    snap.shutdown_snowflake()


class _FakeRedis:
    """只实现租约用到的最小命令集（SET NX PX / GET / SET / Lua 续约与释放）。"""

    def __init__(self) -> None:
        self.data: dict[str, str] = {}

    def set(self, key: str, value, nx: bool = False, px=None):
        if nx and key in self.data:
            return None
        self.data[key] = str(value)
        return True

    def get(self, key: str):
        return self.data.get(key)

    def eval(self, script: str, numkeys: int, key: str, *args):
        if "pexpire" in script:
            return 1 if self.data.get(key) == args[0] else 0
        if "del" in script:
            if self.data.get(key) == args[0]:
                del self.data[key]
                return 1
            return 0
        raise AssertionError("unexpected script: %s" % script)


# ---------------------------------------------------------------------------
# 布局与基础行为
# ---------------------------------------------------------------------------

def test_layout_and_decode_roundtrip() -> None:
    assert snap.EPOCH_MS == 1_704_067_200_000
    sequence = snap.Sequence(1023, clock=lambda: T0)
    value = sequence.nextId()
    # 2024 epoch + 10 位 worker + 12 位序列：worker=1023、seq=0
    assert value == ((T0 - snap.EPOCH_MS) << 22) | (1023 << 12)
    assert 0 < value < (1 << 63)
    ts, worker, seq = sequence.decode(value)
    assert (ts, worker, seq) == (T0, 1023, 0)
    assert snap.decode_snowflake(value) == (T0, 1023, 0)


def test_worker_id_range_and_clock_validation() -> None:
    with pytest.raises(ValueError):
        snap.Sequence(-1)
    with pytest.raises(ValueError):
        snap.Sequence(1024)
    with pytest.raises(ValueError):
        snap.Sequence(True)  # type: ignore[arg-type]
    with pytest.raises(ValueError):
        snap.Sequence(1, epoch_ms=-1)
    with pytest.raises(ValueError):
        snap.Sequence(1, max_backwards_ms=-1)


def test_timestamp_before_epoch_rejected() -> None:
    sequence = snap.Sequence(1, clock=lambda: snap.EPOCH_MS - 1)
    with pytest.raises(ValueError):
        sequence.nextId()


def test_monotonic_and_unique_within_same_millisecond() -> None:
    sequence = snap.Sequence(7, clock=lambda: T0)
    values = [sequence.nextId() for _ in range(5000)]
    assert values == sorted(values)
    assert len(set(values)) == 5000


def test_sequence_overflow_advances_logical_millisecond() -> None:
    sequence = snap.Sequence(1, clock=lambda: T0)
    values = [sequence.nextId() for _ in range(4097)]
    ts_last, worker, seq_last = sequence.decode(values[-1])
    assert (ts_last, worker, seq_last) == (T0 + 1, 1, 0)
    assert values[-1] > values[-2]


def test_concurrent_threads_are_unique() -> None:
    sequence = snap.Sequence(3, clock=lambda: T0)
    out: list[int] = []
    lock = threading.Lock()

    def run() -> None:
        vals = [sequence.nextId() for _ in range(1000)]
        with lock:
            out.extend(vals)

    threads = [threading.Thread(target=run) for _ in range(4)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    assert len(out) == len(set(out)) == 4000
    assert out == sorted(out)


# ---------------------------------------------------------------------------
# 时钟回拨（Leaf-snowflake 生产化策略）
# ---------------------------------------------------------------------------

def test_clock_backwards_within_tolerance_keeps_monotonic() -> None:
    clock = [T0]
    sequence = snap.Sequence(1, max_backwards_ms=5, clock=lambda: clock[0])
    first = sequence.nextId()
    clock[0] = T0 - 3
    second = sequence.nextId()
    assert second > first
    assert sequence.clock_backwards_total == 1
    assert sequence.clock_backwards_rejected_total == 0
    assert sequence.decode(second) == (T0, 1, 1)


def test_clock_backwards_beyond_tolerance_raises() -> None:
    clock = [T0]
    sequence = snap.Sequence(1, max_backwards_ms=5, clock=lambda: clock[0])
    first = sequence.nextId()
    clock[0] = T0 - 50
    with pytest.raises(snap.ClockBackwardsError):
        sequence.nextId()
    assert sequence.clock_backwards_rejected_total == 1
    stats = sequence.statistics()
    assert stats["clock_backwards_total"] == 1
    assert stats["clock_backwards_rejected_total"] == 1
    # 拒绝后状态不被破坏：时钟恢复后继续单调发号
    clock[0] = T0 + 10
    third = sequence.nextId()
    assert third > first


def test_restart_initial_last_timestamp_never_reuses_same_millisecond() -> None:
    # 重启后仍在同一毫秒：首个 ID 必须推进到下一毫秒，不能复用旧毫秒内已发过的 ID
    sequence = snap.Sequence(2, clock=lambda: T0, last_timestamp_ms=T0)
    value = sequence.nextId()
    ts, worker, seq = sequence.decode(value)
    assert (ts, worker, seq) == (T0 + 1, 2, 0)

    # 时钟正常前进：new sequence starts from now with seq=0
    later = snap.Sequence(2, clock=lambda: T0 + 100, last_timestamp_ms=T0)
    ts2, _, seq2 = later.decode(later.nextId())
    assert (ts2, seq2) == (T0 + 100, 0)


# ---------------------------------------------------------------------------
# worker_id 租约：静态配置 / 文件锁 / Redis
# ---------------------------------------------------------------------------

def test_explicit_worker_id_lease(tmp_path) -> None:
    env = {
        snap.WORKER_ID_ENV: "42",
        snap.LEASE_DIR_ENV: str(tmp_path),
    }
    lease = snap.acquire_worker_lease(env, sync_interval_ms=0)
    try:
        assert lease.worker_id == 42
        assert lease.backend == "static"
        assert lease.alive is True
        lease.save_last_timestamp(T0)
        assert lease.last_timestamp_ms == T0
    finally:
        lease.release()
    # 状态文件落盘：重新获取同一 worker_id 能读回 last_timestamp（重启回拨检测依据）
    again = snap.acquire_worker_lease(env, sync_interval_ms=0)
    try:
        assert again.last_timestamp_ms == T0
    finally:
        again.release()


def test_explicit_worker_id_invalid(tmp_path) -> None:
    for raw in ("abc", "-1", "1024", "1.5"):
        env = {snap.WORKER_ID_ENV: raw, snap.LEASE_DIR_ENV: str(tmp_path)}
        with pytest.raises(snap.WorkerIdError):
            snap.acquire_worker_lease(env)


def test_file_lease_allocates_distinct_worker_ids_and_recycles(tmp_path) -> None:
    first = snap.FileWorkerLease.acquire(str(tmp_path), sync_interval_ms=0)
    second = snap.FileWorkerLease.acquire(str(tmp_path), sync_interval_ms=0)
    assert (first.worker_id, second.worker_id) == (0, 1)
    first.release()
    third = snap.FileWorkerLease.acquire(str(tmp_path), sync_interval_ms=0)
    try:
        assert third.worker_id == 0
    finally:
        second.release()
        third.release()


def test_file_lease_persists_last_timestamp_across_restart(tmp_path) -> None:
    lease = snap.FileWorkerLease.acquire(str(tmp_path), sync_interval_ms=0)
    lease.save_last_timestamp(T0 + 5)
    lease.release()

    restarted = snap.FileWorkerLease.acquire(str(tmp_path), sync_interval_ms=0)
    try:
        assert restarted.worker_id == 0
        assert restarted.last_timestamp_ms == T0 + 5
    finally:
        restarted.release()
    saved = json.loads((tmp_path / "worker-0000.json").read_text(encoding="utf-8"))
    assert saved["worker_id"] == 0
    assert saved["last_timestamp_ms"] == T0 + 5


def test_prod_rejects_file_lease(tmp_path) -> None:
    env = {
        snap.RUNTIME_ENV: "prod",
        snap.LEASE_DIR_ENV: str(tmp_path),
    }
    with pytest.raises(snap.WorkerIdError, match="生产环境禁止本机文件租约"):
        snap.acquire_worker_lease(env)
    # 生产允许显式 worker_id（StatefulSet 序号）或 Redis 租约
    explicit = snap.acquire_worker_lease(
        dict(env, **{snap.WORKER_ID_ENV: "9"})
    )
    try:
        assert explicit.backend == "static"
        assert explicit.worker_id == 9
    finally:
        explicit.release()


def test_invalid_lease_backend_rejected() -> None:
    with pytest.raises(snap.WorkerIdError):
        snap.acquire_worker_lease({snap.LEASE_BACKEND_ENV: "zookeeper"})


def test_redis_lease_allocates_renews_releases() -> None:
    fake = _FakeRedis()
    prefix = snap.DEFAULT_REDIS_KEY_PREFIX
    fake.data["%s:worker:0:last_ts" % prefix] = str(T0)

    first = snap.RedisWorkerLease.acquire(fake, ttl_ms=3000, sync_interval_ms=0)
    assert first.worker_id == 0
    assert first.last_timestamp_ms == T0
    assert fake.data["%s:worker:0" % prefix].endswith(first._token)

    second = snap.RedisWorkerLease.acquire(fake, ttl_ms=3000, sync_interval_ms=0)
    try:
        assert second.worker_id == 1
        assert first.renew() is True
        assert second.renew() is True
    finally:
        second.release()
    # 释放后可回收
    assert first.alive is True
    first.release()
    assert "%s:worker:0" % prefix not in fake.data
    third = snap.RedisWorkerLease.acquire(fake, ttl_ms=3000, sync_interval_ms=0)
    try:
        assert third.worker_id in (0, 1)
    finally:
        third.release()


def test_redis_lease_renew_detects_stolen_or_expired_key() -> None:
    fake = _FakeRedis()
    lease = snap.RedisWorkerLease.acquire(fake, ttl_ms=3000, sync_interval_ms=0)
    try:
        key = "%s:worker:%d" % (snap.DEFAULT_REDIS_KEY_PREFIX, lease.worker_id)
        fake.data[key] = "another-process-token"
        assert lease.renew() is False
        assert lease.alive is False
    finally:
        lease.release()


def test_redis_lease_can_be_selected_via_env() -> None:
    fake = _FakeRedis()
    env = {snap.LEASE_BACKEND_ENV: "redis", snap.REDIS_URL_ENV: "redis://127.0.0.1:6379/0"}
    lease = snap.acquire_worker_lease(env, redis_client=fake, sync_interval_ms=0)
    try:
        assert lease.backend == "redis"
        assert lease.worker_id == 0
    finally:
        lease.release()


def test_redis_backend_without_url_rejected() -> None:
    env = {snap.LEASE_BACKEND_ENV: "redis"}
    with pytest.raises(snap.WorkerIdError):
        snap.acquire_worker_lease(env)


# ---------------------------------------------------------------------------
# 启动期时钟回拨检测（持久化 last_timestamp 比对）
# ---------------------------------------------------------------------------

def test_startup_clock_backwards_beyond_tolerance_refuses_to_start(tmp_path) -> None:
    now = T0
    (tmp_path / "worker-0003.json").write_text(
        json.dumps({"worker_id": 3, "last_timestamp_ms": now + 1000}),
        encoding="utf-8",
    )
    env = {
        snap.WORKER_ID_ENV: "3",
        snap.LEASE_DIR_ENV: str(tmp_path),
        snap.MAX_BACKWARDS_MS_ENV: "5",
    }
    with pytest.raises(snap.ClockBackwardsError, match="启动时检测到时钟回拨"):
        snap.init_snowflake(env=env, clock=lambda: now, force=True)


def test_startup_clock_backwards_within_tolerance_continues_strictly_greater(tmp_path) -> None:
    now = T0
    last_ts = now + 3
    (tmp_path / "worker-0004.json").write_text(
        json.dumps({"worker_id": 4, "last_timestamp_ms": last_ts}),
        encoding="utf-8",
    )
    env = {
        snap.WORKER_ID_ENV: "4",
        snap.LEASE_DIR_ENV: str(tmp_path),
        snap.MAX_BACKWARDS_MS_ENV: "5",
    }
    sequence = snap.init_snowflake(env=env, clock=lambda: now, force=True)
    value = sequence.nextId()
    ts, worker, _ = sequence.decode(value)
    assert worker == 4
    assert ts > last_ts  # 严格大于持久化时间戳，避免复用崩溃前已发出的 ID


# ---------------------------------------------------------------------------
# 进程级单例、指标与健康探针
# ---------------------------------------------------------------------------

def test_next_id_lazy_init_and_monotonic(tmp_path, monkeypatch) -> None:
    monkeypatch.delenv(snap.WORKER_ID_ENV, raising=False)
    monkeypatch.delenv(snap.LEASE_BACKEND_ENV, raising=False)
    monkeypatch.delenv(snap.RUNTIME_ENV, raising=False)
    monkeypatch.setenv(snap.LEASE_DIR_ENV, str(tmp_path))

    first = snap.next_id()
    second = snap.next_id()
    assert isinstance(first, int) and first > 0
    assert second > first
    status = snap.snowflake_status()
    assert status["initialized"] is True
    assert status["leaseBackend"] == "file"
    assert status["generated_total"] >= 2
    assert snap.snowflake_probe()["mode"] == "file"


def test_metrics_and_probe_report_status() -> None:
    fake = _FakeRedis()
    lease = snap.RedisWorkerLease.acquire(fake, ttl_ms=3000, sync_interval_ms=0)
    snap.init_snowflake(lease=lease, force=True, clock=lambda: T0)
    snap.next_id()
    snap.next_id()

    lines = snap.snowflake_metrics()
    text = "\n".join(lines)
    assert "snowflake_ids_generated_total 2" in text
    assert "snowflake_worker_id 0" in text
    assert "snowflake_clock_backwards_rejected_total 0" in text
    assert snap.snowflake_probe()["workerId"] == 0

    # 租约被抢占 → probe 抛错（readiness DOWN）且拒绝继续发号
    key = "%s:worker:%d" % (snap.DEFAULT_REDIS_KEY_PREFIX, lease.worker_id)
    fake.data[key] = "stolen"
    assert lease.renew() is False
    with pytest.raises(RuntimeError):
        snap.snowflake_probe()
    with pytest.raises(snap.WorkerLeaseLostError):
        snap.next_id()


def test_assign_uuid_is_32_hex_chars() -> None:
    value = snap.assign_uuid()
    assert len(value) == 32
    int(value, 16)
    assert "-" not in value
