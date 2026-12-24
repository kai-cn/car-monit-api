"""
@description 统一分布式 ID 规范生成器：ULID（Iceberg ingest_id）、64 位雪花（Leaf-snowflake 生产化）
             与 UUIDv7（RFC 9562）。雪花口径对齐 docs/unified-platform/v1.0/18-主键与分布式ID设计.md
             §4.1：1 位符号 | 41 位毫秒（epoch=2024-01-01T00:00:00Z）| 10 位 worker_id | 12 位序列；
             并提供 worker_id 租约（静态配置 / 文件锁 / Redis）、时钟回拨保护与启动期持久化比对。
@author Tencent Hunyuan Hy
@date 2026-12-24 11:24:31
@usage
    from lakehouse.ids import SnowflakeIdFactory, init_snowflake, next_snowflake_id
    factory = SnowflakeIdFactory(worker_id=7)          # 已知 worker_id（测试/工具）
    value = factory.new()                               # 64 位雪花
    # 生产/多副本：显式 LAKEHOUSE_SNOWFLAKE_WORKER_ID 或 LAKEHOUSE_REDIS_URL +
    # LAKEHOUSE_SNOWFLAKE_LEASE_BACKEND=redis；由 init_snowflake()/from_env() 分配租约
@dependencies 仅标准库；Redis 租约依赖可选 redis-py（仅启用 Redis 租约时导入）。
"""
from __future__ import annotations

import json
import logging
import os
import socket
import tempfile
import threading
import time
import uuid
from typing import Any, Callable, Mapping, Optional

log = logging.getLogger(__name__)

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
# 64 位雪花 ID（统一 ID 规范 · 18 号文档 §4.1）
#   1 位符号(0) | 41 位毫秒时间（相对 2024-01-01T00:00:00Z）| 10 位 worker_id | 12 位序列
# ---------------------------------------------------------------------------

SNOWFLAKE_EPOCH_MS = 1_704_067_200_000  # 2024-01-01T00:00:00Z；41 位毫秒可用约 69 年（到 2093 年）
SNOWFLAKE_WORKER_BITS = 10
SNOWFLAKE_SEQUENCE_BITS = 12
SNOWFLAKE_MAX_WORKER = (1 << SNOWFLAKE_WORKER_BITS) - 1          # 1023
SNOWFLAKE_MAX_SEQUENCE = (1 << SNOWFLAKE_SEQUENCE_BITS) - 1      # 4095
SNOWFLAKE_WORKER_SHIFT = SNOWFLAKE_SEQUENCE_BITS                 # 12
SNOWFLAKE_TIMESTAMP_SHIFT = SNOWFLAKE_WORKER_BITS + SNOWFLAKE_SEQUENCE_BITS  # 22
SNOWFLAKE_MAX_ELAPSED = (1 << 41) - 1
#: 运行期时钟回拨容忍阈值（毫秒）：≤ 阈值沿用逻辑时间并自增序列；> 阈值拒绝发号
DEFAULT_MAX_BACKWARDS_MS = 5
DEFAULT_LEASE_TTL_MS = 30_000
DEFAULT_STATE_SYNC_INTERVAL_MS = 1_000
DEFAULT_REDIS_KEY_PREFIX = "car-monit:snowflake"

# 环境变量：湖仓部署注入（与 car-monit-api-python 的 CAR_MONIT_SNOWFLAKE_* 口径一致，仅前缀不同）
WORKER_ID_ENV = "LAKEHOUSE_SNOWFLAKE_WORKER_ID"
LEASE_BACKEND_ENV = "LAKEHOUSE_SNOWFLAKE_LEASE_BACKEND"
LEASE_DIR_ENV = "LAKEHOUSE_SNOWFLAKE_LEASE_DIR"
LEASE_TTL_MS_ENV = "LAKEHOUSE_SNOWFLAKE_LEASE_TTL_MS"
MAX_BACKWARDS_MS_ENV = "LAKEHOUSE_SNOWFLAKE_MAX_BACKWARDS_MS"
REDIS_URL_ENV = "LAKEHOUSE_REDIS_URL"
RUNTIME_ENV = "LAKEHOUSE_ENV"

# Redis 租约原子续约 / 释放：仅当值仍是本进程 token 才生效（与 api-python 完全一致）
_RENEW_SCRIPT = (
    "if redis.call('get', KEYS[1]) == ARGV[1] then "
    "return redis.call('pexpire', KEYS[1], ARGV[2]) else return 0 end"
)
_RELEASE_SCRIPT = (
    "if redis.call('get', KEYS[1]) == ARGV[1] then "
    "return redis.call('del', KEYS[1]) else return 0 end"
)


class SnowflakeError(RuntimeError):
    """雪花 ID 生成/分配相关错误的公共基类。"""


class ClockBackwardsError(SnowflakeError):
    """时钟回拨超过容忍阈值（运行期或启动期），拒绝发号以避免重复/乱序 ID。"""


class WorkerIdError(SnowflakeError):
    """worker_id 配置非法或租约分配失败。"""


class WorkerLeaseLostError(SnowflakeError):
    """运行期间 worker_id 租约失效（心跳续约失败/键被删除）。"""


def _current_millis() -> int:
    return int(time.time() * 1000)


def _env_text(e: Mapping[str, str], key: str, default: str = "") -> str:
    return (e.get(key) or default).strip()


def _env_int(e: Mapping[str, str], key: str, default: int) -> int:
    raw = _env_text(e, key)
    if not raw:
        return default
    try:
        return int(raw)
    except ValueError as error:
        raise WorkerIdError("%s=%r 不是整数" % (key, raw)) from error


def _validate_worker_id(worker_id: Any) -> int:
    if isinstance(worker_id, bool) or not isinstance(worker_id, int):
        raise ValueError("worker_id 必须是 0..%d 的整数，实际 %r" % (SNOWFLAKE_MAX_WORKER, worker_id))
    if not 0 <= worker_id <= SNOWFLAKE_MAX_WORKER:
        raise ValueError("worker_id 必须在 0..%d 之间，实际 %r" % (SNOWFLAKE_MAX_WORKER, worker_id))
    return worker_id


def default_lease_dir(env: Optional[Mapping[str, str]] = None) -> str:
    """文件租约与 last_timestamp 持久化的默认目录（默认落在 LAKEHOUSE_STATE_DIR 下）。"""
    e = os.environ if env is None else env
    configured = _env_text(e, LEASE_DIR_ENV)
    if configured:
        return configured
    state_dir = _env_text(e, "LAKEHOUSE_STATE_DIR") or "/tmp/lakehouse"
    return os.path.join(state_dir, "snowflake-leases")


class SnowflakeIdFactory:
    """线程安全、同毫秒单调的 64 位雪花 ID 工厂（Leaf-snowflake 生产化语义）。

    * 同毫秒：序列自增；4096 个用尽后逻辑时间 +1 ms（宁可短暂超前也不发更小值）；
    * 回拨 ≤ ``max_backwards_ms``：沿用上次逻辑时间并自增序列，保持严格单调（不倒退）；
    * 回拨 > ``max_backwards_ms``：抛 :class:`ClockBackwardsError`（fail-closed），并计数；
    * 重启传入上次持久化 ``last_timestamp_ms``：即使仍在同一毫秒，首个 ID 也推进到下一毫秒，
      避免与重启前已发出的 ID 重复。
    """

    def __init__(
        self,
        worker_id: int,
        epoch_ms: int = SNOWFLAKE_EPOCH_MS,
        *,
        max_backwards_ms: int = DEFAULT_MAX_BACKWARDS_MS,
        clock: Optional[Callable[[], int]] = None,
        last_timestamp_ms: int = 0,
        on_generate: Optional[Callable[[int], None]] = None,
    ) -> None:
        self.worker_id = _validate_worker_id(worker_id)
        if epoch_ms < 0:
            raise ValueError("epoch_ms 不能为负")
        if max_backwards_ms < 0:
            raise ValueError("max_backwards_ms 不能为负")
        self.epoch_ms = int(epoch_ms)
        self.max_backwards_ms = int(max_backwards_ms)
        self._clock = clock or _current_millis
        self._on_generate = on_generate
        self._lock = threading.Lock()
        self._last_ms = int(last_timestamp_ms or 0)
        # 有历史时间戳时序列置最大值：重启后同毫秒/回拨窗口内首个 ID 推进到下一毫秒（不重复）
        self._sequence = SNOWFLAKE_MAX_SEQUENCE if self._last_ms > 0 else 0
        self.generated_total = 0
        self.clock_backwards_total = 0
        self.clock_backwards_rejected_total = 0
        self._lease: Optional["WorkerLease"] = None

    @property
    def last_timestamp_ms(self) -> int:
        with self._lock:
            return self._last_ms

    def new(self, timestamp_ms: int | None = None) -> int:
        """生成下一个雪花 ID（``timestamp_ms`` 仅测试/回放用，默认取注入时钟/系统时间）。

        :raises ClockBackwardsError: 时钟回拨超过容忍阈值
        :raises ValueError: 时钟早于 epoch 或超出 41 位范围
        """
        persisted_ms = 0
        with self._lock:
            now = int(self._clock()) if timestamp_ms is None else int(timestamp_ms)
            if now < self._last_ms:
                diff = self._last_ms - now
                self.clock_backwards_total += 1
                if diff > self.max_backwards_ms:
                    self.clock_backwards_rejected_total += 1
                    raise ClockBackwardsError(
                        "时钟回拨 %d ms 超过容忍阈值 %d ms（worker_id=%s）；拒绝发号以避免重复/乱序 ID"
                        % (diff, self.max_backwards_ms, self.worker_id)
                    )
                log.debug(
                    "snowflake clock backwards %d ms within tolerance=%d ms, keep logical clock",
                    diff, self.max_backwards_ms,
                )
                timestamp = self._last_ms
            else:
                timestamp = now
            if timestamp == self._last_ms:
                self._sequence += 1
                if self._sequence > SNOWFLAKE_MAX_SEQUENCE:
                    self._last_ms += 1
                    timestamp = self._last_ms
                    self._sequence = 0
            else:
                self._last_ms = timestamp
                self._sequence = 0
            elapsed = timestamp - self.epoch_ms
            if elapsed < 0:
                raise ValueError("timestamp_ms 早于 epoch_ms，无法生成 41 位时间戳")
            if elapsed > SNOWFLAKE_MAX_ELAPSED:
                raise ValueError("timestamp_ms 超出 41 位范围")
            value = (
                (elapsed << SNOWFLAKE_TIMESTAMP_SHIFT)
                | (self.worker_id << SNOWFLAKE_WORKER_SHIFT)
                | self._sequence
            )
            self.generated_total += 1
            persisted_ms = timestamp
        callback = self._on_generate
        if callback is not None:
            try:
                callback(persisted_ms)
            except Exception as error:  # noqa: BLE001 - 持久化失败不阻断发号，但必须告警
                log.warning("snowflake persist callback failed: %s", error)
        return value

    def decode(self, value: int) -> tuple[int, int, int]:
        """返回 `(timestamp_ms, worker_id, sequence)`。"""
        if isinstance(value, bool) or not isinstance(value, int):
            raise ValueError("雪花 ID 必须是整数")
        if not 0 <= value < (1 << 63):
            raise ValueError("雪花 ID 必须是 63 位正整数")
        sequence = value & SNOWFLAKE_MAX_SEQUENCE
        worker_id = (value >> SNOWFLAKE_WORKER_SHIFT) & SNOWFLAKE_MAX_WORKER
        elapsed = value >> SNOWFLAKE_TIMESTAMP_SHIFT
        return elapsed + self.epoch_ms, worker_id, sequence

    def statistics(self) -> dict[str, Any]:
        """状态快照（指标/健康检查用，不含敏感信息）。"""
        with self._lock:
            stats: dict[str, Any] = {
                "worker_id": self.worker_id,
                "epoch_ms": self.epoch_ms,
                "max_backwards_ms": self.max_backwards_ms,
                "last_timestamp_ms": self._last_ms,
                "generated_total": self.generated_total,
                "clock_backwards_total": self.clock_backwards_total,
                "clock_backwards_rejected_total": self.clock_backwards_rejected_total,
            }
        lease = self._lease
        if lease is not None:
            stats["leaseBackend"] = lease.backend
            stats["leaseAlive"] = lease.alive
        return stats

    @classmethod
    def from_env(
        cls,
        env: Optional[Mapping[str, str]] = None,
        *,
        redis_client: Any = None,
        clock: Optional[Callable[[], int]] = None,
        lease_dir: Optional[str] = None,
        start: int = 0,
        sync_interval_ms: int = DEFAULT_STATE_SYNC_INTERVAL_MS,
    ) -> "SnowflakeIdFactory":
        """按环境变量获取 worker_id 租约并构造工厂（生产/多副本入口）。

        启动期做时钟回拨检测：租约存储里上次的 ``last_timestamp_ms`` 若比当前时间超前
        超过容忍阈值，拒绝启动（fail-closed），避免重启后发出重复/更小的 ID。

        :raises ClockBackwardsError: 启动期时钟回拨超过容忍阈值
        :raises WorkerIdError: worker_id 配置/租约获取失败
        """
        e = os.environ if env is None else env
        lease = acquire_worker_lease(
            e, lease_dir=lease_dir, redis_client=redis_client,
            start=start, sync_interval_ms=sync_interval_ms,
        )
        max_backwards = _env_int(e, MAX_BACKWARDS_MS_ENV, DEFAULT_MAX_BACKWARDS_MS)
        if max_backwards < 0:
            lease.release()
            raise WorkerIdError("%s 不能为负" % MAX_BACKWARDS_MS_ENV)
        now = (clock or _current_millis)()
        last_ts = lease.last_timestamp_ms
        if last_ts > now:
            diff = last_ts - now
            if diff > max_backwards:
                lease.release()
                raise ClockBackwardsError(
                    "启动时检测到时钟回拨 %d ms（持久化时间戳 %d > 当前时间 %d，worker_id=%s）："
                    "拒绝启动以避免生成重复 ID，请校准系统时钟后重试"
                    % (diff, last_ts, now, lease.worker_id)
                )
            log.warning(
                "snowflake startup clock backwards %d ms within tolerance=%d ms (worker_id=%s)",
                diff, max_backwards, lease.worker_id,
            )
        factory = cls(
            lease.worker_id,
            max_backwards_ms=max_backwards,
            clock=clock,
            last_timestamp_ms=last_ts,
            on_generate=lease.save_last_timestamp,
        )
        factory._lease = lease
        log.info(
            "snowflake ready: worker_id=%s backend=%s epoch_ms=%s max_backwards_ms=%s",
            lease.worker_id, lease.backend, SNOWFLAKE_EPOCH_MS, max_backwards,
        )
        return factory

    def close(self) -> None:
        """释放工厂持有的 worker 租约（直接构造的工厂无租约时为空操作）。"""
        lease, self._lease = self._lease, None
        if lease is not None:
            try:
                lease.release()
            except Exception as error:  # noqa: BLE001
                log.warning("snowflake lease release failed: %s", error)


# ---------------------------------------------------------------------------
# worker_id 租约（静态配置 / 本机文件锁 / Redis）
# ---------------------------------------------------------------------------

class WorkerLease:
    """worker_id 租约基类：节流持久化 last_timestamp 与生命周期管理。"""

    backend = "none"

    def __init__(
        self,
        worker_id: int,
        *,
        backend: str,
        last_timestamp_ms: int = 0,
        sync_interval_ms: int = DEFAULT_STATE_SYNC_INTERVAL_MS,
    ) -> None:
        self.worker_id = _validate_worker_id(worker_id)
        self.backend = backend
        self.sync_interval_ms = max(0, int(sync_interval_ms))
        self._state_lock = threading.Lock()
        self._persisted_ms = int(last_timestamp_ms or 0)
        self._last_sync_at = 0.0
        self._released = False
        self._lost = False

    @property
    def last_timestamp_ms(self) -> int:
        with self._state_lock:
            return self._persisted_ms

    @property
    def alive(self) -> bool:
        return not self._released and not self._lost

    def save_last_timestamp(self, timestamp_ms: int) -> None:
        with self._state_lock:
            if timestamp_ms > self._persisted_ms:
                self._persisted_ms = timestamp_ms
            if self._released or self._lost:
                return
            now = time.monotonic()
            if (now - self._last_sync_at) * 1000 < self.sync_interval_ms:
                return
            self._last_sync_at = now
            value = self._persisted_ms
        try:
            self._write_last_timestamp(value)
        except Exception as error:  # noqa: BLE001
            log.warning(
                "snowflake lease state write failed (worker_id=%s backend=%s): %s",
                self.worker_id, self.backend, error,
            )

    def flush_last_timestamp(self) -> None:
        self._write_last_timestamp(self.last_timestamp_ms)

    def _write_last_timestamp(self, value: int) -> None:
        raise NotImplementedError

    def renew(self) -> bool:
        return self.alive

    def release(self) -> None:
        with self._state_lock:
            if self._released:
                return
        try:
            self.flush_last_timestamp()
        except Exception as error:  # noqa: BLE001
            log.warning(
                "snowflake lease final state write failed (worker_id=%s backend=%s): %s",
                self.worker_id, self.backend, error,
            )
        with self._state_lock:
            self._released = True


def _read_state_last_ts(path: str) -> int:
    try:
        with open(path, "r", encoding="utf-8") as fh:
            data = json.load(fh)
        value = int(data.get("last_timestamp_ms") or 0)
        return value if value > 0 else 0
    except FileNotFoundError:
        return 0
    except Exception as error:  # noqa: BLE001
        log.warning("snowflake state file %s unreadable: %s", path, error)
        return 0


def _write_state_file(path: str, payload: dict[str, Any]) -> None:
    tmp = "%s.%s.tmp" % (path, os.getpid())
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(payload, fh, ensure_ascii=False)
    os.replace(tmp, path)


def _try_lock_file(fd: int) -> bool:
    """非阻塞独占文件锁：POSIX flock / Windows msvcrt.locking，随进程退出自动释放。"""
    try:
        if os.name == "nt":
            import msvcrt

            os.lseek(fd, 0, os.SEEK_SET)
            msvcrt.locking(fd, msvcrt.LK_NBLCK, 1)
        else:
            import fcntl

            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return False
    return True


def _unlock_file(fd: int) -> None:
    if os.name == "nt":
        import msvcrt

        os.lseek(fd, 0, os.SEEK_SET)
        msvcrt.locking(fd, msvcrt.LK_UNLCK, 1)
    else:
        import fcntl

        fcntl.flock(fd, fcntl.LOCK_UN)


class StaticWorkerLease(WorkerLease):
    """显式 worker_id（StatefulSet 序号 / 部署脚本注入），仍持久化 last_timestamp。"""

    backend = "static"

    def __init__(
        self,
        worker_id: int,
        *,
        state_dir: Optional[str] = None,
        last_timestamp_ms: int = 0,
        sync_interval_ms: int = DEFAULT_STATE_SYNC_INTERVAL_MS,
    ) -> None:
        super().__init__(
            worker_id, backend="static",
            last_timestamp_ms=last_timestamp_ms, sync_interval_ms=sync_interval_ms,
        )
        self._state_path = (
            os.path.join(state_dir, "worker-%04d.json" % worker_id) if state_dir else None
        )
        self._io_lock = threading.Lock()
        self._persistence_enabled = bool(state_dir)
        if self._persistence_enabled and state_dir:
            try:
                os.makedirs(state_dir, mode=0o700, exist_ok=True)
            except OSError as error:
                self._persistence_enabled = False
                log.warning("snowflake static lease state dir unusable (%s): %s", state_dir, error)

    @classmethod
    def acquire(
        cls, worker_id: int, *, state_dir: Optional[str] = None,
        sync_interval_ms: int = DEFAULT_STATE_SYNC_INTERVAL_MS,
    ) -> "StaticWorkerLease":
        _validate_worker_id(worker_id)
        last_ts = 0
        if state_dir:
            last_ts = _read_state_last_ts(os.path.join(state_dir, "worker-%04d.json" % worker_id))
        return cls(
            worker_id, state_dir=state_dir, last_timestamp_ms=last_ts,
            sync_interval_ms=sync_interval_ms,
        )

    def _write_last_timestamp(self, value: int) -> None:
        if not self._persistence_enabled or not self._state_path:
            return
        with self._io_lock:
            _write_state_file(self._state_path, {
                "worker_id": self.worker_id,
                "pid": os.getpid(),
                "hostname": socket.gethostname(),
                "last_timestamp_ms": value,
                "backend": self.backend,
            })


class FileWorkerLease(WorkerLease):
    """单机多进程文件锁租约：扫描 0..1023 对 worker-XXXX.lock 拿独占锁。"""

    backend = "file"

    def __init__(
        self,
        worker_id: int,
        *,
        lock_path: str,
        state_path: str,
        fd: int,
        last_timestamp_ms: int = 0,
        sync_interval_ms: int = DEFAULT_STATE_SYNC_INTERVAL_MS,
    ) -> None:
        super().__init__(
            worker_id, backend="file",
            last_timestamp_ms=last_timestamp_ms, sync_interval_ms=sync_interval_ms,
        )
        self._lock_path = lock_path
        self._state_path = state_path
        self._fd = fd
        self._io_lock = threading.Lock()

    @classmethod
    def acquire(
        cls,
        directory: Optional[str] = None,
        *,
        env: Optional[Mapping[str, str]] = None,
        start: int = 0,
        sync_interval_ms: int = DEFAULT_STATE_SYNC_INTERVAL_MS,
    ) -> "FileWorkerLease":
        directory = directory or default_lease_dir(env)
        try:
            os.makedirs(directory, mode=0o700, exist_ok=True)
        except OSError as error:
            raise WorkerIdError("无法创建雪花租约目录 %s: %s" % (directory, error)) from error
        start = start % (SNOWFLAKE_MAX_WORKER + 1)
        order = list(range(start, SNOWFLAKE_MAX_WORKER + 1)) + list(range(0, start))
        for worker_id in order:
            lock_path = os.path.join(directory, "worker-%04d.lock" % worker_id)
            try:
                fd = os.open(lock_path, os.O_RDWR | os.O_CREAT, 0o600)
            except OSError as error:
                raise WorkerIdError("无法打开雪花租约锁文件 %s: %s" % (lock_path, error)) from error
            try:
                if os.fstat(fd).st_size == 0:
                    os.write(fd, b"\0")
                    os.lseek(fd, 0, os.SEEK_SET)
                if not _try_lock_file(fd):
                    os.close(fd)
                    continue
            except Exception:
                os.close(fd)
                raise
            state_path = os.path.join(directory, "worker-%04d.json" % worker_id)
            last_ts = _read_state_last_ts(state_path)
            lease = cls(
                worker_id, lock_path=lock_path, state_path=state_path, fd=fd,
                last_timestamp_ms=last_ts, sync_interval_ms=sync_interval_ms,
            )
            log.info("snowflake file lease acquired: worker_id=%s dir=%s", worker_id, directory)
            return lease
        raise WorkerIdError(
            "没有可用 worker_id：%s 下 0..%d 全部被占用，请扩缩容或改用 Redis 租约"
            % (directory, SNOWFLAKE_MAX_WORKER)
        )

    def _write_last_timestamp(self, value: int) -> None:
        with self._io_lock:
            _write_state_file(self._state_path, {
                "worker_id": self.worker_id,
                "pid": os.getpid(),
                "hostname": socket.gethostname(),
                "last_timestamp_ms": value,
                "backend": self.backend,
            })

    def release(self) -> None:
        super().release()
        with self._io_lock:
            fd = self._fd
            self._fd = -1
        if fd >= 0:
            try:
                _unlock_file(fd)
            except OSError:
                pass
            try:
                os.close(fd)
            except OSError:
                pass


def _redis_client(url: str) -> Any:
    try:
        import redis
    except ImportError as error:
        raise WorkerIdError("Redis 租约需要 redis-py（pip install redis）") from error
    return redis.Redis.from_url(
        url, decode_responses=True,
        socket_connect_timeout=2, socket_timeout=5, health_check_interval=30,
    )


class RedisWorkerLease(WorkerLease):
    """多副本 Redis 租约：SET NX PX 抢占 + 心跳续约 + 释放/TTL 回收。"""

    backend = "redis"

    def __init__(
        self,
        worker_id: int,
        *,
        client: Any,
        token: str,
        lease_key: str,
        state_key: str,
        ttl_ms: int,
        last_timestamp_ms: int = 0,
        sync_interval_ms: int = DEFAULT_STATE_SYNC_INTERVAL_MS,
    ) -> None:
        super().__init__(
            worker_id, backend="redis",
            last_timestamp_ms=last_timestamp_ms, sync_interval_ms=sync_interval_ms,
        )
        self._client = client
        self._token = token
        self._lease_key = lease_key
        self._state_key = state_key
        self._ttl_ms = max(1000, int(ttl_ms))
        self._heartbeat_stop = threading.Event()
        self._heartbeat_thread: Optional[threading.Thread] = None
        self._last_renew_ok_at = time.monotonic()
        self._io_lock = threading.Lock()

    @classmethod
    def acquire(
        cls,
        client: Any,
        *,
        start: int = 0,
        ttl_ms: int = DEFAULT_LEASE_TTL_MS,
        key_prefix: str = DEFAULT_REDIS_KEY_PREFIX,
        sync_interval_ms: int = DEFAULT_STATE_SYNC_INTERVAL_MS,
    ) -> "RedisWorkerLease":
        token = "%s:%s:%s" % (socket.gethostname(), os.getpid(), uuid.uuid4().hex)
        ttl_ms = max(1000, int(ttl_ms))
        start = start % (SNOWFLAKE_MAX_WORKER + 1)
        order = list(range(start, SNOWFLAKE_MAX_WORKER + 1)) + list(range(0, start))
        for worker_id in order:
            lease_key = "%s:worker:%d" % (key_prefix, worker_id)
            try:
                acquired = bool(client.set(lease_key, token, nx=True, px=ttl_ms))
            except Exception as error:  # noqa: BLE001
                raise WorkerIdError("Redis 租约获取失败（%s）: %s" % (lease_key, error)) from error
            if not acquired:
                continue
            state_key = "%s:worker:%d:last_ts" % (key_prefix, worker_id)
            last_ts = 0
            try:
                raw = client.get(state_key)
                if raw is not None:
                    last_ts = max(0, int(raw))
            except Exception as error:  # noqa: BLE001
                log.warning("snowflake redis last_ts read failed (%s): %s", state_key, error)
            lease = cls(
                worker_id, client=client, token=token, lease_key=lease_key,
                state_key=state_key, ttl_ms=ttl_ms,
                last_timestamp_ms=last_ts, sync_interval_ms=sync_interval_ms,
            )
            lease.start_heartbeat()
            log.info("snowflake redis lease acquired: worker_id=%s ttl_ms=%s", worker_id, ttl_ms)
            return lease
        raise WorkerIdError(
            "没有可用 worker_id：Redis 中 0..%d 全部被占用，请检查是否有僵尸租约"
            % SNOWFLAKE_MAX_WORKER
        )

    def start_heartbeat(self) -> None:
        if self._heartbeat_thread is not None:
            return
        interval = max(0.2, self._ttl_ms / 3000.0)
        self._heartbeat_thread = threading.Thread(
            target=self._heartbeat_loop, args=(interval,),
            name="snowflake-lease-heartbeat", daemon=True,
        )
        self._heartbeat_thread.start()

    def _heartbeat_loop(self, interval: float) -> None:
        while not self._heartbeat_stop.wait(interval):
            if not self.renew():
                break

    def renew(self) -> bool:
        if self._released or self._lost:
            return False
        try:
            renewed = int(self._client.eval(
                _RENEW_SCRIPT, 1, self._lease_key, self._token, self._ttl_ms
            ))
        except Exception as error:  # noqa: BLE001 - 弱依赖：网络抖动时继续尝试，超过 TTL 才判失效
            elapsed = time.monotonic() - self._last_renew_ok_at
            log.warning(
                "snowflake lease renew failed (worker_id=%s, %.1fs since last ok): %s",
                self.worker_id, elapsed, error,
            )
            if elapsed * 1000 >= self._ttl_ms:
                self._lost = True
                log.error(
                    "snowflake worker lease lost after %.1fs without renew (worker_id=%s)",
                    elapsed, self.worker_id,
                )
                return False
            return True
        if renewed:
            self._last_renew_ok_at = time.monotonic()
            return True
        self._lost = True
        log.error(
            "snowflake worker lease no longer owned (worker_id=%s key=%s)",
            self.worker_id, self._lease_key,
        )
        return False

    def _write_last_timestamp(self, value: int) -> None:
        with self._io_lock:
            self._client.set(self._state_key, value)

    def release(self) -> None:
        self._heartbeat_stop.set()
        thread = self._heartbeat_thread
        if thread is not None and thread.is_alive():
            thread.join(timeout=1.0)
        super().release()
        try:
            self._client.eval(_RELEASE_SCRIPT, 1, self._lease_key, self._token)
        except Exception as error:  # noqa: BLE001
            log.warning(
                "snowflake lease release failed (worker_id=%s key=%s): %s",
                self.worker_id, self._lease_key, error,
            )


def acquire_worker_lease(
    env: Optional[Mapping[str, str]] = None,
    *,
    lease_dir: Optional[str] = None,
    redis_client: Any = None,
    start: int = 0,
    sync_interval_ms: int = DEFAULT_STATE_SYNC_INTERVAL_MS,
) -> WorkerLease:
    """按环境变量分配 worker_id 租约（与 car-monit-api-python 优先级/规则一致）。

    1. ``LAKEHOUSE_SNOWFLAKE_WORKER_ID`` 显式指定（0..1023）→ 静态租约；
    2. ``LAKEHOUSE_SNOWFLAKE_LEASE_BACKEND`` = ``auto``（默认）/``redis``/``file``；
       ``auto`` 时有 ``LAKEHOUSE_REDIS_URL`` 走 Redis，否则走本机文件锁；
    3. 生产环境（``LAKEHOUSE_ENV=prod``）禁止本机文件租约（多 Pod 同 worker_id 碰撞），
       必须显式 worker_id 或 Redis 租约（fail-closed）。
    """
    e = os.environ if env is None else env
    explicit = _env_text(e, WORKER_ID_ENV)
    directory = lease_dir or default_lease_dir(e)
    if explicit:
        try:
            worker_id = int(explicit)
        except ValueError as error:
            raise WorkerIdError(
                "%s=%r 不是 0..%d 的整数" % (WORKER_ID_ENV, explicit, SNOWFLAKE_MAX_WORKER)
            ) from error
        try:
            _validate_worker_id(worker_id)
        except ValueError as error:
            raise WorkerIdError(str(error)) from error
        return StaticWorkerLease.acquire(
            worker_id, state_dir=directory, sync_interval_ms=sync_interval_ms
        )

    backend = (_env_text(e, LEASE_BACKEND_ENV, "auto") or "auto").lower()
    if backend not in {"auto", "file", "redis"}:
        raise WorkerIdError("%s=%r 不支持（可选 auto/file/redis）" % (LEASE_BACKEND_ENV, backend))
    redis_url = _env_text(e, REDIS_URL_ENV)
    if backend == "auto":
        backend = "redis" if (redis_url or redis_client is not None) else "file"
    runtime = _env_text(e, RUNTIME_ENV).lower()
    if runtime in {"prod", "production", "strict"} and backend == "file":
        raise WorkerIdError(
            "生产环境禁止本机文件租约（多副本 Pod 会拿到相同 worker_id 导致同毫秒碰撞）："
            "请设置 %s（如 StatefulSet 序号）或配置 %s 使用 Redis 租约" % (WORKER_ID_ENV, REDIS_URL_ENV)
        )
    if backend == "redis":
        if redis_client is None and not redis_url:
            raise WorkerIdError("Redis 租约需要 %s" % REDIS_URL_ENV)
        client = redis_client if redis_client is not None else _redis_client(redis_url)
        ttl_ms = _env_int(e, LEASE_TTL_MS_ENV, DEFAULT_LEASE_TTL_MS)
        return RedisWorkerLease.acquire(
            client, start=start, ttl_ms=ttl_ms, sync_interval_ms=sync_interval_ms
        )
    return FileWorkerLease.acquire(
        directory, env=e, start=start, sync_interval_ms=sync_interval_ms
    )


# ---------------------------------------------------------------------------
# 进程级单例（与 car-monit-api-python 的 init_snowflake/next_id 语义一致）
# ---------------------------------------------------------------------------

_default_factory: Optional[SnowflakeIdFactory] = None
_default_lock = threading.RLock()


def init_snowflake(
    env: Optional[Mapping[str, str]] = None,
    *,
    redis_client: Any = None,
    clock: Optional[Callable[[], int]] = None,
    lease_dir: Optional[str] = None,
    force: bool = False,
) -> SnowflakeIdFactory:
    """初始化湖仓进程级雪花工厂（首次调用/显式调用；启动期做时钟回拨检测）。"""
    global _default_factory
    with _default_lock:
        if _default_factory is not None:
            if not force:
                return _default_factory
            shutdown_snowflake()
        factory = SnowflakeIdFactory.from_env(
            env, redis_client=redis_client, clock=clock, lease_dir=lease_dir
        )
        _default_factory = factory
        return factory


def shutdown_snowflake() -> None:
    """释放进程级雪花工厂及其 worker 租约（可重复调用）。"""
    global _default_factory
    with _default_lock:
        factory, _default_factory = _default_factory, None
    if factory is not None:
        factory.close()


def next_snowflake_id() -> int:
    """生成下一个全局雪花 ID（首次调用懒初始化 worker 租约）。"""
    factory = _default_factory
    if factory is None:
        factory = init_snowflake()
    lease = factory._lease
    if lease is not None and not lease.alive:
        raise WorkerLeaseLostError(
            "worker_id=%s 的雪花租约已失效（backend=%s）；拒绝继续发号以避免与其他进程碰撞"
            % (lease.worker_id, lease.backend)
        )
    return factory.new()


def snowflake_status() -> dict[str, Any]:
    """雪花工厂状态（未初始化返回 ``{"initialized": False}``）。"""
    factory = _default_factory
    if factory is None:
        return {"initialized": False}
    status = factory.statistics()
    status["initialized"] = True
    return status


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
