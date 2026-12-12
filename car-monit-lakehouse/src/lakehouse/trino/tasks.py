"""导出/冷查询任务：状态机、断点续跑、结果签名 URL、过期回收。

为什么任务模型要单独一个模块
--------------------------
冷查询是**非交互**的（02 §10.2：Trino 10–30 s，超时转异步）。一旦异步，就必须
回答四个工程问题，而它们和"查什么"无关：

1. **能不能重入**：提交方重试（网络超时）不能变成两个任务、两份文件。
   → `Idempotency-Key` 幂等：同 key 返回既有任务，不新建。
2. **中断了怎么办**：导出跑到第 7 个分片时 worker 被杀，不能从第 1 个重来。
   → `checkpoint`（`lastPart` / `rows` / `cursor`）+ `resume()` 保留断点。
3. **文件怎么给**：不能把 OBS 永久 URL 写进响应（桶名一换全失效，且等于发凭证）。
   → 短期签名 URL，`expires` 与签名一起算，过期即 410。
4. **文件留多久**：导出物是**数据副本**，必须自动过期，不能靠人清理。
   → `expire_at` + `expire_due()` 定时回收。

状态机（与 `openapi/lakehouse-api.yaml` 的 `ExportTask.status` 逐字一致）
-----------------------------------------------------------------------
```
CREATED → PENDING_APPROVAL → APPROVED → QUEUED → RUNNING → SUCCEEDED → EXPIRED
   │            │               │         │         │
   └────────────┴───────────────┴─────────┴─────────┴──→ CANCELED
                                     RUNNING → FAILED → QUEUED（重试/续跑）
```
非法迁移一律抛 `TaskStateError`：状态机允许"任意跳"的代价是
"已取消的任务又被跑起来"，这类事故排查成本极高。
"""

from __future__ import annotations

import hashlib
import hmac
import json
import os
import time
import uuid
from dataclasses import asdict, dataclass, field
from datetime import datetime, timedelta, timezone
from enum import Enum
from pathlib import Path
from typing import Any, Callable, Iterable, Mapping


class TaskStatus(str, Enum):
    CREATED = "CREATED"
    PENDING_APPROVAL = "PENDING_APPROVAL"
    APPROVED = "APPROVED"
    QUEUED = "QUEUED"
    RUNNING = "RUNNING"
    SUCCEEDED = "SUCCEEDED"
    FAILED = "FAILED"
    CANCELED = "CANCELED"
    EXPIRED = "EXPIRED"


TERMINAL: frozenset[TaskStatus] = frozenset(
    {TaskStatus.SUCCEEDED, TaskStatus.CANCELED, TaskStatus.EXPIRED}
)

#: 允许的迁移。加一条边要问自己："这条边会不会让取消失效？"
ALLOWED: dict[TaskStatus, frozenset[TaskStatus]] = {
    TaskStatus.CREATED: frozenset(
        {TaskStatus.PENDING_APPROVAL, TaskStatus.QUEUED, TaskStatus.CANCELED}
    ),
    TaskStatus.PENDING_APPROVAL: frozenset({TaskStatus.APPROVED, TaskStatus.CANCELED}),
    TaskStatus.APPROVED: frozenset({TaskStatus.QUEUED, TaskStatus.CANCELED}),
    TaskStatus.QUEUED: frozenset({TaskStatus.RUNNING, TaskStatus.CANCELED}),
    TaskStatus.RUNNING: frozenset(
        {TaskStatus.SUCCEEDED, TaskStatus.FAILED, TaskStatus.CANCELED}
    ),
    # FAILED → QUEUED 是重试/续跑的唯一入口；FAILED 不能直接跳 SUCCEEDED
    TaskStatus.FAILED: frozenset({TaskStatus.QUEUED, TaskStatus.CANCELED}),
    TaskStatus.SUCCEEDED: frozenset({TaskStatus.EXPIRED}),
    TaskStatus.CANCELED: frozenset(),
    TaskStatus.EXPIRED: frozenset(),
}

#: 下载签名 URL 的有效期（秒）。只允许这三档，避免有人签一个"一年有效"的链接。
DOWNLOAD_TTL_CHOICES: tuple[int, ...] = (300, 600, 3600)
DEFAULT_DOWNLOAD_TTL = 300

#: 导出物保留天数（过期由 `expire_due` 回收）。
DEFAULT_RETENTION_DAYS = 7

#: RUNNING 超过这么久没有心跳，视为 worker 已死（`recover_stale` 回收）。
STALE_RUNNING_MINUTES = 15


class TaskStateError(RuntimeError):
    """非法状态迁移或非法操作。"""


class TaskNotFound(KeyError):
    pass


class TaskExpired(TaskStateError):
    """下载已过期（对应 410 Gone）。"""


@dataclass
class ExportFile:
    part_no: int
    name: str
    size_bytes: int = 0
    row_count: int = 0

    def as_api(self) -> dict[str, Any]:
        return {
            "partNo": self.part_no,
            "name": self.name,
            "sizeBytes": self.size_bytes,
            "rowCount": self.row_count,
        }


@dataclass
class ExportTask:
    task_id: str
    dataset: str
    status: TaskStatus = TaskStatus.CREATED
    created_at: datetime | None = None
    updated_at: datetime | None = None
    started_at: datetime | None = None
    finished_at: datetime | None = None
    expire_at: datetime | None = None
    row_estimate: int = 0
    row_count: int = 0
    total_bytes: int = 0
    files: list[ExportFile] = field(default_factory=list)
    checkpoint: dict[str, Any] = field(default_factory=dict)
    attempts: int = 0
    error: str | None = None
    idempotency_key: str | None = None
    object_prefix: str | None = None
    #: 提交时的路由决策（tier/engine/degraded/timeout/reason）。
    #: 存下来是为了幂等重放与状态查询返回**同一份** meta——重算会因默认
    #: 查询窗口不同而变，让同一个任务在两个接口里显示不同引擎。
    route: dict[str, Any] = field(default_factory=dict)

    @property
    def file_count(self) -> int:
        return len(self.files)

    @property
    def last_part(self) -> int:
        return int(self.checkpoint.get("lastPart") or 0)

    def as_api(self) -> dict[str, Any]:
        """OpenAPI `ExportTask` 形状（时间用 ISO8601，空值省略）。"""

        payload: dict[str, Any] = {
            "taskId": self.task_id,
            "status": self.status.value,
            "rowEstimate": self.row_estimate,
            "rowCount": self.row_count,
            "fileCount": self.file_count,
            "totalBytes": self.total_bytes,
        }
        for name, value in (
            ("startedAt", self.started_at),
            ("finishedAt", self.finished_at),
            ("expireAt", self.expire_at),
        ):
            if value is not None:
                payload[name] = value.isoformat()
        if self.files:
            payload["files"] = [f.as_api() for f in self.files]
        if self.error:
            payload["error"] = self.error
        return payload


def _utcnow() -> datetime:
    return datetime.now(timezone.utc).replace(tzinfo=None)


class TaskStore:
    """任务持久化：单个 JSON 文件 + 原子替换。

    为什么不引数据库：导出任务是"每万次查询几个"的低频对象，文件足够；
    用数据库会把湖仓服务绑到一条额外的有状态依赖上。原子替换保证
    "写一半崩了"不会留下半个任务文件（读到的要么是旧的完整版，要么是新的）。
    """

    def __init__(self, path: str | Path) -> None:
        self.path = Path(path)

    def load(self) -> dict[str, ExportTask]:
        if not self.path.exists():
            return {}
        raw = json.loads(self.path.read_text(encoding="utf-8"))
        return {key: _task_from_dict(value) for key, value in raw.items()}

    def save(self, tasks: Mapping[str, ExportTask]) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        payload = {key: _task_to_dict(task) for key, task in tasks.items()}
        tmp = self.path.with_suffix(self.path.suffix + ".tmp")
        tmp.write_text(
            json.dumps(payload, ensure_ascii=False, indent=2, sort_keys=True),
            encoding="utf-8",
        )
        os.replace(tmp, self.path)


def _task_to_dict(task: ExportTask) -> dict[str, Any]:
    data = asdict(task)
    data["status"] = task.status.value
    for key in ("created_at", "updated_at", "started_at", "finished_at", "expire_at"):
        value = data.get(key)
        data[key] = value.isoformat() if isinstance(value, datetime) else value
    return data


def _task_from_dict(data: Mapping[str, Any]) -> ExportTask:
    payload = dict(data)
    payload["status"] = TaskStatus(payload["status"])
    for key in ("created_at", "updated_at", "started_at", "finished_at", "expire_at"):
        value = payload.get(key)
        payload[key] = datetime.fromisoformat(value) if value else None
    payload["files"] = [ExportFile(**f) for f in payload.get("files") or ()]
    return ExportTask(**payload)


class TaskService:
    """任务服务：幂等提交、状态机迁移、断点续跑、签名下载、过期回收。"""

    def __init__(
        self,
        store: TaskStore | None = None,
        *,
        clock: Callable[[], datetime] = _utcnow,
        id_factory: Callable[[], str] | None = None,
        signing_secret: str = "dev-only-signing-secret",
        bucket: str = "lakehouse-exports",
        retention_days: int = DEFAULT_RETENTION_DAYS,
    ) -> None:
        self.store = store
        self._clock = clock
        self._id_factory = id_factory or (lambda: uuid.uuid4().hex[:26])
        self._secret = signing_secret.encode("utf-8")
        self.bucket = bucket
        self.retention_days = retention_days
        self._tasks: dict[str, ExportTask] = store.load() if store else {}

    # -- 读写 ---------------------------------------------------------
    def get(self, task_id: str) -> ExportTask:
        try:
            return self._tasks[task_id]
        except KeyError as exc:
            raise TaskNotFound(task_id) from exc

    def all(self) -> list[ExportTask]:
        return sorted(self._tasks.values(), key=lambda t: t.created_at or datetime.min)

    def _persist(self) -> None:
        if self.store:
            self.store.save(self._tasks)

    def _transition(self, task: ExportTask, target: TaskStatus) -> None:
        if target not in ALLOWED[task.status]:
            raise TaskStateError(
                f"任务 {task.task_id} 不允许从 {task.status.value} 迁移到 {target.value}"
            )
        task.status = target
        task.updated_at = self._clock()

    # -- 提交 ---------------------------------------------------------
    def submit(
        self,
        *,
        dataset: str,
        idempotency_key: str | None = None,
        requires_approval: bool = False,
        row_estimate: int = 0,
        route: dict[str, Any] | None = None,
    ) -> ExportTask:
        """提交任务；同一 `Idempotency-Key` 重复提交返回既有任务（不新建）。"""

        if idempotency_key:
            existing = next(
                (t for t in self._tasks.values() if t.idempotency_key == idempotency_key),
                None,
            )
            if existing is not None:
                return existing

        now = self._clock()
        task = ExportTask(
            task_id=self._id_factory(),
            dataset=dataset,
            status=TaskStatus.CREATED,
            created_at=now,
            updated_at=now,
            row_estimate=row_estimate,
            idempotency_key=idempotency_key,
            object_prefix=f"exports/{now.date().isoformat()}",
            route=dict(route or {}),
        )
        self._tasks[task.task_id] = task
        self._transition(
            task,
            TaskStatus.PENDING_APPROVAL if requires_approval else TaskStatus.QUEUED,
        )
        self._persist()
        return task

    # -- 审批 ---------------------------------------------------------
    def approve(self, task_id: str) -> ExportTask:
        task = self.get(task_id)
        self._transition(task, TaskStatus.APPROVED)
        self._transition(task, TaskStatus.QUEUED)
        self._persist()
        return task

    # -- 执行 ---------------------------------------------------------
    def start(self, task_id: str) -> ExportTask:
        task = self.get(task_id)
        self._transition(task, TaskStatus.RUNNING)
        task.started_at = task.started_at or self._clock()
        task.attempts += 1
        self._persist()
        return task

    def checkpoint(
        self,
        task_id: str,
        *,
        last_part: int,
        rows: int,
        cursor: str | None = None,
        total_bytes: int = 0,
    ) -> ExportTask:
        """记录进度。**只能前进**：回退意味着重复写同一分片。"""

        task = self.get(task_id)
        if task.status is not TaskStatus.RUNNING:
            raise TaskStateError(
                f"任务 {task_id} 状态 {task.status.value}，只有 RUNNING 能记录断点"
            )
        if last_part < task.last_part:
            raise TaskStateError(
                f"断点不能回退：当前 lastPart={task.last_part}，收到 {last_part}"
            )
        task.checkpoint = {
            "lastPart": last_part,
            "rows": rows,
            "cursor": cursor,
            "at": self._clock().isoformat(),
        }
        task.row_count = rows
        task.total_bytes = max(total_bytes, 0)
        task.updated_at = self._clock()
        self._persist()
        return task

    def add_file(self, task_id: str, part_no: int, name: str, *, size_bytes: int, row_count: int) -> None:
        task = self.get(task_id)
        if task.status is not TaskStatus.RUNNING:
            raise TaskStateError(f"任务 {task_id} 不在 RUNNING，不能追加分片")
        task.files.append(
            ExportFile(part_no=part_no, name=name, size_bytes=size_bytes, row_count=row_count)
        )
        task.total_bytes = sum(f.size_bytes for f in task.files)
        task.updated_at = self._clock()
        self._persist()

    def succeed(self, task_id: str, *, rows: int | None = None) -> ExportTask:
        task = self.get(task_id)
        self._transition(task, TaskStatus.SUCCEEDED)
        now = self._clock()
        task.finished_at = now
        task.expire_at = now + timedelta(days=self.retention_days)
        if rows is not None:
            task.row_count = rows
        task.error = None
        self._persist()
        return task

    def fail(self, task_id: str, error: str) -> ExportTask:
        task = self.get(task_id)
        self._transition(task, TaskStatus.FAILED)
        task.error = error
        task.finished_at = self._clock()
        self._persist()
        return task

    def cancel(self, task_id: str) -> ExportTask:
        task = self.get(task_id)
        if task.status in TERMINAL:
            raise TaskStateError(f"任务 {task_id} 已终结（{task.status.value}），不能取消")
        self._transition(task, TaskStatus.CANCELED)
        task.finished_at = self._clock()
        self._persist()
        return task

    # -- 续跑 ---------------------------------------------------------
    def resume(self, task_id: str) -> ExportTask:
        """失败/中断的任务重新排队，**保留断点**。

        断点丢了就等于从第 1 个分片重来：一个 200 分片的导出会重复上传
        199 个文件，OBS 上还会留下同名前缀的孤儿。
        """

        task = self.get(task_id)
        if task.status is TaskStatus.RUNNING:
            raise TaskStateError(f"任务 {task_id} 仍在运行，不能重复启动")
        if task.status is not TaskStatus.FAILED:
            raise TaskStateError(
                f"只有 FAILED 任务能续跑，当前 {task.status.value}"
            )
        self._transition(task, TaskStatus.QUEUED)
        task.error = None
        self._persist()
        return task

    def recover_stale(
        self, *, now: datetime | None = None, stale_minutes: int = STALE_RUNNING_MINUTES
    ) -> list[str]:
        """把"心跳停了"的 RUNNING 任务退回 QUEUED（保留断点）。

        为什么必须做：worker 被 kill 后任务会永远停在 RUNNING，队列里再也不会
        有人捡它，而看板只显示"运行中"，看起来一切正常。
        """

        moment = now or self._clock()
        threshold = moment - timedelta(minutes=stale_minutes)
        recovered: list[str] = []
        for task in self._tasks.values():
            if task.status is not TaskStatus.RUNNING:
                continue
            if (task.updated_at or task.created_at or moment) > threshold:
                continue
            task.status = TaskStatus.QUEUED
            task.updated_at = moment
            recovered.append(task.task_id)
        if recovered:
            self._persist()
        return recovered

    # -- 过期 ---------------------------------------------------------
    def expire_due(self, *, now: datetime | None = None) -> list[str]:
        """回收已到期的导出物（SUCCEEDED → EXPIRED）。"""

        moment = now or self._clock()
        expired: list[str] = []
        for task in self._tasks.values():
            if task.status is not TaskStatus.SUCCEEDED:
                continue
            if task.expire_at is None or task.expire_at > moment:
                continue
            task.status = TaskStatus.EXPIRED
            task.updated_at = moment
            expired.append(task.task_id)
        if expired:
            self._persist()
        return expired

    # -- 下载 ---------------------------------------------------------
    def object_key(self, task: ExportTask, part_no: int) -> str:
        prefix = task.object_prefix or "exports"
        return f"{prefix}/{task.task_id}/part-{part_no:05d}.csv"

    def download_url(
        self,
        task_id: str,
        *,
        part_no: int = 1,
        ttl_s: int = DEFAULT_DOWNLOAD_TTL,
        now: datetime | None = None,
    ) -> str:
        """生成短期签名 URL（302 的 Location）。

        签名覆盖 `key + 过期时刻`：只签 key 的话，改 `expires` 就能续命。
        """

        if ttl_s not in DOWNLOAD_TTL_CHOICES:
            raise TaskStateError(f"ttl 只能是 {DOWNLOAD_TTL_CHOICES} 之一，收到 {ttl_s}")
        task = self.get(task_id)
        if task.status is TaskStatus.EXPIRED:
            raise TaskExpired(f"任务 {task_id} 的导出物已过期")
        if task.status is not TaskStatus.SUCCEEDED:
            raise TaskStateError(
                f"任务 {task_id} 状态 {task.status.value}，未成功不能下载"
            )
        if part_no < 1 or (task.files and part_no > task.file_count):
            raise TaskStateError(f"分片 {part_no} 不存在（共 {task.file_count} 个）")

        moment = now or self._clock()
        expires = int(moment.replace(tzinfo=timezone.utc).timestamp()) + ttl_s
        key = self.object_key(task, part_no)
        signature = self._sign(key, expires)
        return (
            f"https://{self.bucket}.obs.example.com/{key}"
            f"?X-Expires={expires}&X-Signature={signature}"
        )

    def _sign(self, key: str, expires: int) -> str:
        message = f"{key}\n{expires}".encode("utf-8")
        return hmac.new(self._secret, message, hashlib.sha256).hexdigest()

    def verify_url(self, url: str, *, now: datetime | None = None) -> bool:
        """校验签名与有效期（OBS 侧行为的最小可测替身）。"""

        from urllib.parse import parse_qs, urlparse

        parsed = urlparse(url)
        query = parse_qs(parsed.query)
        expires_raw = (query.get("X-Expires") or [""])[0]
        signature = (query.get("X-Signature") or [""])[0]
        if not expires_raw.isdigit() or not signature:
            return False
        expires = int(expires_raw)
        moment = now or self._clock()
        if moment.replace(tzinfo=timezone.utc).timestamp() > expires:
            return False
        key = parsed.path.lstrip("/")
        return hmac.compare_digest(self._sign(key, expires), signature)


def render_task_table(tasks: Iterable[ExportTask]) -> str:
    """运维看板用的一行一任务表格（`lakehouse export list` 用）。"""

    lines = [
        "| taskId | dataset | status | rows | files | expireAt |",
        "|---|---|---|---:|---:|---|",
    ]
    for task in tasks:
        lines.append(
            f"| {task.task_id} | {task.dataset} | {task.status.value} | {task.row_count} | "
            f"{task.file_count} | {task.expire_at.isoformat() if task.expire_at else '-'} |"
        )
    return "\n".join(lines) + "\n"


__all__ = [
    "ALLOWED",
    "DEFAULT_DOWNLOAD_TTL",
    "DEFAULT_RETENTION_DAYS",
    "DOWNLOAD_TTL_CHOICES",
    "ExportFile",
    "ExportTask",
    "STALE_RUNNING_MINUTES",
    "TERMINAL",
    "TaskExpired",
    "TaskNotFound",
    "TaskService",
    "TaskStateError",
    "TaskStatus",
    "TaskStore",
    "render_task_table",
]
