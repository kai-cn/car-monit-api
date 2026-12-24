# -*- coding: utf-8 -*-
"""
@description Leaf-snowflake 生产化雪花 ID 生成器：采用 docs/unified-platform/v1.0/
             18-主键与分布式ID设计.md §4.1 口径（41 位毫秒时间戳，epoch=2024-01-01T00:00:00Z
             + 10 位 worker_id + 12 位序列），提供 worker_id 租约分配（文件锁 / Redis / 静态配置）、
             时钟回拨保护（容忍窗口 + 启动期持久化时间戳比对）、运行指标与健康探针。
@author Tencent Hunyuan Hy
@date 2026-12-24 10:57:49
@usage
    from app.db.snowflake import next_id, assign_uuid, init_snowflake, shutdown_snowflake

    value = next_id()          # 首次调用按环境变量自动获取 worker_id 租约
    # 生产环境（CAR_MONIT_RUNTIME=prod）必须二选一，否则启动/首次发号 fail-fast：
    #   1) CAR_MONIT_SNOWFLAKE_WORKER_ID=<0..1023>   StatefulSet 序号等部署注入；
    #   2) CAR_MONIT_REDIS_URL=redis://... + CAR_MONIT_SNOWFLAKE_LEASE_BACKEND=redis
    #      多副本自动抢租约、心跳续约、进程退出即释放。
@dependencies 仅标准库；Redis 租约依赖 requirements.txt 中的 redis-py（仅启用 Redis 租约时导入）。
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

__all__ = [
    "EPOCH_MS",
    "WORKER_ID_BITS",
    "SEQUENCE_BITS",
    "MAX_WORKER_ID",
    "MAX_SEQUENCE",
    "DEFAULT_MAX_BACKWARDS_MS",
    "Sequence",
    "next_id",
    "assign_uuid",
    "decode_snowflake",
    "SnowflakeError",
    "ClockBackwardsError",
    "WorkerIdError",
    "WorkerLease",
    "StaticWorkerLease",
    "FileWorkerLease",
    "RedisWorkerLease",
    "acquire_worker_lease",
    "init_snowflake",
    "shutdown_snowflake",
    "snowflake_status",
    "snowflake_probe",
    "snowflake_metrics",
]

# ---------------------------------------------------------------------------
# 布局与常量（18 号文档 §4.1）
#   1 bit 符号(0) | 41 bit 毫秒时间 | 10 bit worker_id | 12 bit 序列
# ---------------------------------------------------------------------------

#: 2024-01-01T00:00:00Z；41 位毫秒可用约 69 年（到 2093 年）
EPOCH_MS = 1_704_067_200_000
WORKER_ID_BITS = 10
SEQUENCE_BITS = 12
MAX_WORKER_ID = (1 << WORKER_ID_BITS) - 1          # 1023
MAX_SEQUENCE = (1 << SEQUENCE_BITS) - 1            # 4095
WORKER_ID_SHIFT = SEQUENCE_BITS                    # 12
TIMESTAMP_SHIFT = WORKER_ID_BITS + SEQUENCE_BITS   # 22
MAX_TIME_DELTA = (1 << 41) - 1

#: 运行期时钟回拨容忍阈值（毫秒）：≤ 阈值时沿用逻辑时间并自增序列；> 阈值时拒绝发号
DEFAULT_MAX_BACKWARDS_MS = 5
#: worker_id 租约默认有效期与续约周期（毫秒）
DEFAULT_LEASE_TTL_MS = 30_000
#: 持久化 last_timestamp 的最小间隔（毫秒）；防止每个 ID 都写一次存储
DEFAULT_STATE_SYNC_INTERVAL_MS = 1_000
#: Redis 租约键前缀
DEFAULT_REDIS_KEY_PREFIX = "car-monit:snowflake"

# 环境变量：宿主层生产化配置（与 CAR_MONIT_* 系列同族，见 README_PY §4.3）
WORKER_ID_ENV = "CAR_MONIT_SNOWFLAKE_WORKER_ID"
LEASE_BACKEND_ENV = "CAR_MONIT_SNOWFLAKE_LEASE_BACKEND"
LEASE_DIR_ENV = "CAR_MONIT_SNOWFLAKE_LEASE_DIR"
LEASE_TTL_MS_ENV = "CAR_MONIT_SNOWFLAKE_LEASE_TTL_MS"
MAX_BACKWARDS_MS_ENV = "CAR_MONIT_SNOWFLAKE_MAX_BACKWARDS_MS"
REDIS_URL_ENV = "CAR_MONIT_REDIS_URL"
RUNTIME_ENV = "CAR_MONIT_RUNTIME"

# Redis 租约原子续约 / 释放：仅当值仍是本进程 token 才生效，
# 避免进程停顿超过 TTL 后租约被他人抢走、自己恢复后误续期导致两个进程共用 worker_id。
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


def default_lease_dir(env: Optional[Mapping[str, str]] = None) -> str:
    """单机文件租约 / 状态持久化的默认目录（优先 LAKEHOUSE 式 env 覆盖）。"""
    e = os.environ if env is None else env
    configured = _env_text(e, LEASE_DIR_ENV)
    if configured:
        return configured
    return os.path.join(tempfile.gettempdir(), "car-monit-snowflake-leases")


def _validate_worker_id(worker_id: Any) -> int:
    if isinstance(worker_id, bool) or not isinstance(worker_id, int):
        raise ValueError("worker_id 必须是 0..%d 的整数，实际 %r" % (MAX_WORKER_ID, worker_id))
    if not 0 <= worker_id <= MAX_WORKER_ID:
        raise ValueError("worker_id 必须在 0..%d 之间，实际 %r" % (MAX_WORKER_ID, worker_id))
    return worker_id


# ---------------------------------------------------------------------------
# 雪花生成器：Leaf-snowflake 语义
# ---------------------------------------------------------------------------

class Sequence:
    """线程安全、同毫秒单调的 Leaf-snowflake 生成器。

    与 18 号文档 §4.1 的差异只在"时钟回拨"的生产化策略上做了补齐：
    * 同毫秒：序列自增；4096 个用尽后逻辑时间 +1 ms（宁可短暂超前也不发更小值）；
    * 回拨 ≤ ``max_backwards_ms``：沿用上次逻辑时间并自增序列，保持严格单调（不倒退）；
    * 回拨 > ``max_backwards_ms``：抛 :class:`ClockBackwardsError`（Leaf 的 fail-closed 语义），
      并累计 ``clock_backwards_rejected_total`` 指标供告警；
    * 重启后若传入上次持久化的 ``last_timestamp_ms``，首个 ID 严格大于该时间戳（见 `nextId`）。
    """

    def __init__(
        self,
        worker_id: int,
        *,
        epoch_ms: int = EPOCH_MS,
        max_backwards_ms: int = DEFAULT_MAX_BACKWARDS_MS,
        clock: Optional[Callable[[], int]] = None,
        last_timestamp_ms: int = 0,
        on_generate: Optional[Callable[[int], None]] = None,
    ) -> None:
        """
        :param worker_id: 0..1023，由部署配置/租约分配，禁止硬编码（18 号文档 §4.1）
        :param epoch_ms: 起始纪元（毫秒），默认 2024-01-01T00:00:00Z
        :param max_backwards_ms: 运行期时钟回拨容忍阈值（毫秒）
        :param clock: 可注入时钟（测试用），默认系统毫秒时间
        :param last_timestamp_ms: 上次持久化的逻辑时间戳；用于重启后防止回拨/同毫秒复用
        :param on_generate: 每次发号后的回调（用于把 last_timestamp 节流落盘）
        :raises ValueError: worker_id/epoch/回拨阈值不合法
        """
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
        # 有历史时间戳时把序列置为最大值：即使重启后仍在同一毫秒/回拨窗口内，
        # 首个 ID 也会推进到下一毫秒，避免与重启前已发出的同毫秒 ID 重复（Leaf 重启保护）。
        self._sequence = MAX_SEQUENCE if self._last_ms > 0 else 0
        self.generated_total = 0
        self.clock_backwards_total = 0
        self.clock_backwards_rejected_total = 0

    @property
    def last_timestamp_ms(self) -> int:
        """最近一次生成使用的逻辑时间戳（毫秒）。"""
        with self._lock:
            return self._last_ms

    def nextId(self) -> int:  # noqa: N802 - Java 方法名保留以便对照
        """生成下一个 64 位雪花 ID。

        :raises ClockBackwardsError: 时钟回拨超过容忍阈值
        :raises ValueError: 时钟早于 epoch 或超出 41 位范围
        """
        timestamp = 0
        persisted_ms = 0
        with self._lock:
            now = int(self._clock())
            if now < self._last_ms:
                diff = self._last_ms - now
                self.clock_backwards_total += 1
                if diff > self.max_backwards_ms:
                    self.clock_backwards_rejected_total += 1
                    raise ClockBackwardsError(
                        "时钟回拨 %d ms 超过容忍阈值 %d ms（worker_id=%s）；拒绝发号以避免重复/乱序 ID"
                        % (diff, self.max_backwards_ms, self.worker_id)
                    )
                # 容忍窗口内：不倒退，沿用上次逻辑时间并自增序列（18 号文档 §4.1）
                log.debug(
                    "snowflake clock backwards %d ms within tolerance=%d ms, keep logical clock",
                    diff, self.max_backwards_ms,
                )
                timestamp = self._last_ms
            else:
                timestamp = now

            if timestamp == self._last_ms:
                self._sequence += 1
                if self._sequence > MAX_SEQUENCE:
                    # 同毫秒 4096 个用尽（或重启/回拨推进）：逻辑时间 +1 ms
                    self._last_ms += 1
                    timestamp = self._last_ms
                    self._sequence = 0
            else:
                self._last_ms = timestamp
                self._sequence = 0

            elapsed = timestamp - self.epoch_ms
            if elapsed < 0:
                raise ValueError(
                    "当前时间早于 epoch（%d ms）：无法生成 41 位时间戳" % self.epoch_ms
                )
            if elapsed > MAX_TIME_DELTA:
                raise ValueError("时间戳超出 41 位范围（2093 年），无法生成雪花 ID")
            value = (
                (elapsed << TIMESTAMP_SHIFT)
                | (self.worker_id << WORKER_ID_SHIFT)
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
        """解析雪花 ID，返回 ``(timestamp_ms, worker_id, sequence)``。

        :raises ValueError: 非 63 位正整数
        """
        return decode_snowflake(value, self.epoch_ms)

    def statistics(self) -> dict[str, int]:
        """生成器状态快照（指标/健康检查用，不包含敏感信息）。"""
        with self._lock:
            return {
                "worker_id": self.worker_id,
                "epoch_ms": self.epoch_ms,
                "max_backwards_ms": self.max_backwards_ms,
                "last_timestamp_ms": self._last_ms,
                "generated_total": self.generated_total,
                "clock_backwards_total": self.clock_backwards_total,
                "clock_backwards_rejected_total": self.clock_backwards_rejected_total,
            }


def decode_snowflake(value: int, epoch_ms: int = EPOCH_MS) -> tuple[int, int, int]:
    """按 18 号文档 §4.1 布局解析雪花 ID，返回 ``(timestamp_ms, worker_id, sequence)``。"""
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValueError("雪花 ID 必须是整数")
    if not 0 <= value < (1 << 63):
        raise ValueError("雪花 ID 必须是 63 位正整数")
    sequence = value & MAX_SEQUENCE
    worker_id = (value >> WORKER_ID_SHIFT) & MAX_WORKER_ID
    elapsed = value >> TIMESTAMP_SHIFT
    return elapsed + int(epoch_ms), worker_id, sequence


def assign_uuid() -> str:
    """``IdType.ASSIGN_UUID`` -> ``UUID.randomUUID().toString().replace("-", "")``。"""
    return uuid.uuid4().hex


# ---------------------------------------------------------------------------
# worker_id 租约（Leaf-snowflake 的 worker 分配生产化）
# ---------------------------------------------------------------------------

class WorkerLease:
    """worker_id 租约基类：负责持久化 last_timestamp 与生命周期管理。

    子类实现 ``_write_last_timestamp`` 与租约的获取/续约/释放细节。
    """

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
        """租约是否仍归本进程所有（心跳丢失/租约过期后为 False）。"""
        return not self._released and not self._lost

    def save_last_timestamp(self, timestamp_ms: int) -> None:
        """节流持久化逻辑时间戳（在发号回调中调用）。"""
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
        except Exception as error:  # noqa: BLE001 - 状态写入失败只告警，不阻断业务
            log.warning(
                "snowflake lease state write failed (worker_id=%s backend=%s): %s",
                self.worker_id, self.backend, error,
            )

    def flush_last_timestamp(self) -> None:
        """立即把当前逻辑时间戳写入租约存储（释放/关闭时调用）。"""
        value = self.last_timestamp_ms
        self._write_last_timestamp(value)

    def _write_last_timestamp(self, value: int) -> None:
        raise NotImplementedError

    def renew(self) -> bool:
        """续约；静态/文件租约是本地锁，恒为 True（除非已释放）。"""
        return self.alive

    def release(self) -> None:
        """释放租约：先落盘 last_timestamp，再标记已释放。"""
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
    except Exception as error:  # noqa: BLE001 - 状态文件损坏按无历史处理并告警
        log.warning("snowflake state file %s unreadable: %s", path, error)
        return 0


def _try_lock_file(fd: int) -> bool:
    """对租约文件尝试非阻塞独占锁；失败（已被其他进程持有）返回 False。

    POSIX 用 ``flock``（进程崩溃由内核自动释放）；Windows 用 ``msvcrt.locking``
    （同样随句柄关闭/进程退出释放），保证单机多进程不会拿到同一 worker_id。
    """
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


def _write_state_file(path: str, payload: dict[str, Any]) -> None:
    """原子写状态文件（先写临时文件再 replace），避免崩溃留下半截 JSON。"""
    tmp = "%s.%s.tmp" % (path, os.getpid())
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(payload, fh, ensure_ascii=False)
    os.replace(tmp, path)


class StaticWorkerLease(WorkerLease):
    """显式配置的 worker_id（如 StatefulSet 序号 / 部署脚本注入）。

    仍会尽量把 last_timestamp 落盘到 ``lease_dir``（只读文件系统下失效只告警），
    用于重启时的时钟回拨检测；worker_id 唯一性由部署编排保证。
    """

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
            worker_id,
            backend="static",
            last_timestamp_ms=last_timestamp_ms,
            sync_interval_ms=sync_interval_ms,
        )
        self._state_path = (
            os.path.join(state_dir, "worker-%04d.json" % worker_id)
            if state_dir
            else None
        )
        self._io_lock = threading.Lock()
        self._persistence_enabled = bool(state_dir)
        if self._persistence_enabled and self._state_path:
            try:
                os.makedirs(state_dir, mode=0o700, exist_ok=True)
            except OSError as error:
                self._persistence_enabled = False
                log.warning("snowflake static lease state dir unusable (%s): %s", state_dir, error)

    @classmethod
    def acquire(
        cls,
        worker_id: int,
        *,
        state_dir: Optional[str] = None,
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
    """单机多进程文件锁租约：扫描 0..1023，对 ``worker-XXXX.lock`` 拿非阻塞独占锁。

    OS 级文件锁随进程退出自动释放，不存在"僵尸租约"；因此不需要心跳线程。
    仅覆盖同一宿主机的进程，多副本 Pod 请用 Redis 租约或显式 worker_id。
    """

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
            worker_id,
            backend="file",
            last_timestamp_ms=last_timestamp_ms,
            sync_interval_ms=sync_interval_ms,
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
        start = start % (MAX_WORKER_ID + 1)
        order = list(range(start, MAX_WORKER_ID + 1)) + list(range(0, start))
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
                worker_id,
                lock_path=lock_path,
                state_path=state_path,
                fd=fd,
                last_timestamp_ms=last_ts,
                sync_interval_ms=sync_interval_ms,
            )
            log.info("snowflake file lease acquired: worker_id=%s dir=%s", worker_id, directory)
            return lease
        raise WorkerIdError(
            "没有可用 worker_id：%s 下 0..%d 全部被占用，请扩缩容或改用 Redis 租约"
            % (directory, MAX_WORKER_ID)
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
    except ImportError as error:  # pragma: no cover - requirements 已声明 redis-py
        raise WorkerIdError("Redis 租约需要 redis-py（requirements.txt 已声明）") from error
    return redis.Redis.from_url(
        url,
        decode_responses=True,
        socket_connect_timeout=2,
        socket_timeout=5,
        health_check_interval=30,
    )


class RedisWorkerLease(WorkerLease):
    """多副本 Redis 租约（Leaf-snowflake 用 ZK 分配 workerId 的等价实现）。

    * 获取：``SET snowflake:worker:<id> <token> NX PX <ttl>`` 扫描 0..1023；
    * 续约：后台 daemon 线程按 ttl/3 周期执行 Lua「值匹配才 PEXPIRE」，租约被抢走则标记失效；
    * 释放：Lua「值匹配才 DEL」+ 停止心跳；进程崩溃时由 TTL 自动回收；
    * last_timestamp：独立 key 不设 TTL，重启时读取用于启动期时钟回拨检测。
    """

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
            worker_id,
            backend="redis",
            last_timestamp_ms=last_timestamp_ms,
            sync_interval_ms=sync_interval_ms,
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
        start = start % (MAX_WORKER_ID + 1)
        order = list(range(start, MAX_WORKER_ID + 1)) + list(range(0, start))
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
                worker_id,
                client=client,
                token=token,
                lease_key=lease_key,
                state_key=state_key,
                ttl_ms=ttl_ms,
                last_timestamp_ms=last_ts,
                sync_interval_ms=sync_interval_ms,
            )
            lease.start_heartbeat()
            log.info("snowflake redis lease acquired: worker_id=%s ttl_ms=%s", worker_id, ttl_ms)
            return lease
        raise WorkerIdError(
            "没有可用 worker_id：Redis 中 0..%d 全部被占用，请检查是否有僵尸租约或扩容上限"
            % MAX_WORKER_ID
        )

    def start_heartbeat(self) -> None:
        """启动后台续约线程（daemon，避免阻塞解释器退出）。"""
        if self._heartbeat_thread is not None:
            return
        interval = max(0.2, self._ttl_ms / 3000.0)
        self._heartbeat_thread = threading.Thread(
            target=self._heartbeat_loop,
            args=(interval,),
            name="snowflake-lease-heartbeat",
            daemon=True,
        )
        self._heartbeat_thread.start()

    def _heartbeat_loop(self, interval: float) -> None:
        while not self._heartbeat_stop.wait(interval):
            if not self.renew():
                break

    def renew(self) -> bool:
        """原子续约；返回租约是否仍归本进程（弱依赖：短暂网络错误不立即失效）。"""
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
        except Exception as error:  # noqa: BLE001 - 释放失败由 TTL 兜底回收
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
    """按环境变量分配 worker_id 租约（Leaf-snowflake 的 worker 注册）。

    优先级与规则：
    1. ``CAR_MONIT_SNOWFLAKE_WORKER_ID`` 显式指定（0..1023，StatefulSet 序号等）→ 静态租约；
    2. ``CAR_MONIT_SNOWFLAKE_LEASE_BACKEND`` = ``auto``（默认）/``redis``/``file``；
       ``auto`` 时有 ``CAR_MONIT_REDIS_URL`` 走 Redis，否则走本机文件锁；
    3. 生产模式（``CAR_MONIT_RUNTIME=prod``）禁止本机文件租约（多 Pod 各自拿到同一
       worker_id 会在同毫秒碰撞），必须显式 worker_id 或 Redis 租约（fail-closed）。

    :raises WorkerIdError: 配置非法、租约获取失败或生产环境缺租约配置
    """
    e = os.environ if env is None else env
    explicit = _env_text(e, WORKER_ID_ENV)
    directory = lease_dir or default_lease_dir(e)
    if explicit:
        try:
            worker_id = int(explicit)
        except ValueError as error:
            raise WorkerIdError("%s=%r 不是 0..%d 的整数" % (WORKER_ID_ENV, explicit, MAX_WORKER_ID)) from error
        try:
            _validate_worker_id(worker_id)
        except ValueError as error:
            raise WorkerIdError(str(error)) from error
        return StaticWorkerLease.acquire(
            worker_id, state_dir=directory, sync_interval_ms=sync_interval_ms
        )

    backend = (_env_text(e, LEASE_BACKEND_ENV, "auto") or "auto").lower()
    if backend not in {"auto", "file", "redis"}:
        raise WorkerIdError(
            "%s=%r 不支持（可选 auto/file/redis）" % (LEASE_BACKEND_ENV, backend)
        )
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
# 进程级单例（与 base_mapper 的 _assign_id 对接）
# ---------------------------------------------------------------------------

_state_lock = threading.RLock()
_default_sequence: Optional[Sequence] = None
_default_lease: Optional[WorkerLease] = None


def init_snowflake(
    *,
    env: Optional[Mapping[str, str]] = None,
    lease: Optional[WorkerLease] = None,
    clock: Optional[Callable[[], int]] = None,
    redis_client: Any = None,
    force: bool = False,
) -> Sequence:
    """初始化进程级雪花生成器（启动期调用，懒初始化时也会调用）。

    启动期时钟回拨检测（Leaf 重启保护）：把租约存储里上次的 ``last_timestamp_ms``
    与当前时间比较；落后超过容忍阈值时拒绝启动（fail-closed），避免重启后发出
    比历史更小的 ID 或复用崩溃前同毫秒的 ID。

    :raises ClockBackwardsError: 启动期时钟回拨超过容忍阈值
    :raises WorkerIdError: worker_id 配置/租约获取失败
    """
    global _default_sequence, _default_lease
    e = os.environ if env is None else env
    with _state_lock:
        if _default_sequence is not None:
            if not force:
                return _default_sequence
            shutdown_snowflake()
        if lease is None:
            lease = acquire_worker_lease(e, redis_client=redis_client)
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
        sequence = Sequence(
            lease.worker_id,
            max_backwards_ms=max_backwards,
            clock=clock,
            last_timestamp_ms=last_ts,
            on_generate=lease.save_last_timestamp,
        )
        _default_sequence = sequence
        _default_lease = lease
        log.info(
            "snowflake ready: worker_id=%s backend=%s epoch_ms=%s max_backwards_ms=%s",
            lease.worker_id, lease.backend, EPOCH_MS, max_backwards,
        )
        return sequence


def shutdown_snowflake() -> None:
    """释放进程级生成器的 worker 租约（应用优雅停机时调用，可重复调用）。"""
    global _default_sequence, _default_lease
    with _state_lock:
        lease = _default_lease
        _default_sequence = None
        _default_lease = None
    if lease is not None:
        try:
            lease.release()
        except Exception as error:  # noqa: BLE001 - 停机尽力释放
            log.warning("snowflake lease release failed on shutdown: %s", error)


def next_id() -> int:
    """``IdType.ASSIGN_ID`` -> 64 位雪花 ID（首次调用自动获取 worker 租约）。"""
    sequence = _default_sequence
    if sequence is None:
        sequence = init_snowflake()
    lease = _default_lease
    if lease is not None and not lease.alive:
        raise WorkerLeaseLostError(
            "worker_id=%s 的雪花租约已失效（backend=%s）；拒绝继续发号以避免与其他进程碰撞"
            % (lease.worker_id, lease.backend)
        )
    return sequence.nextId()


def snowflake_status() -> dict[str, Any]:
    """雪花生成器状态（/health 与 /metrics 使用）。"""
    with _state_lock:
        sequence = _default_sequence
        lease = _default_lease
    if sequence is None:
        return {"initialized": False}
    status: dict[str, Any] = sequence.statistics()
    status["initialized"] = True
    status["leaseBackend"] = lease.backend if lease is not None else ""
    status["leaseAlive"] = bool(lease is not None and lease.alive)
    return status


def snowflake_probe() -> dict[str, Any]:
    """``/health/ready`` 探针：租约失效时抛错让 readiness 变 DOWN（摘流）。"""
    status = snowflake_status()
    if not status.get("initialized"):
        return {"mode": "lazy"}
    if not status.get("leaseAlive"):
        raise RuntimeError(
            "snowflake worker 租约已失效（worker_id=%s backend=%s）"
            % (status.get("worker_id"), status.get("leaseBackend"))
        )
    return {
        "mode": status.get("leaseBackend"),
        "workerId": status.get("worker_id"),
    }


def snowflake_metrics() -> list[str]:
    """Prometheus 文本格式指标行（未初始化时返回空列表）。"""
    status = snowflake_status()
    if not status.get("initialized"):
        return []
    return [
        "# TYPE snowflake_ids_generated_total counter",
        "snowflake_ids_generated_total %d" % status["generated_total"],
        "# TYPE snowflake_clock_backwards_total counter",
        "snowflake_clock_backwards_total %d" % status["clock_backwards_total"],
        "# TYPE snowflake_clock_backwards_rejected_total counter",
        "snowflake_clock_backwards_rejected_total %d" % status["clock_backwards_rejected_total"],
        "# TYPE snowflake_worker_id gauge",
        "snowflake_worker_id %d" % status["worker_id"],
        "# TYPE snowflake_last_timestamp_ms gauge",
        "snowflake_last_timestamp_ms %d" % status["last_timestamp_ms"],
    ]
