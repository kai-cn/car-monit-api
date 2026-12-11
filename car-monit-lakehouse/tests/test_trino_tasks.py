"""导出任务状态机：幂等、续跑、签名下载、过期回收、崩溃恢复。

这些用例都在回答"出事的时候会怎样"：
- 提交方重试 → 不能变成两个任务（幂等）；
- worker 被杀 → 不能从第 1 个分片重来（断点）；
- 签名 URL 被改过期时间 → 必须验不过（签名覆盖 expires）；
- 导出物一直没人删 → 必须自动过期（回收）；
- 任务卡在 RUNNING → 必须能自动退回队列（恢复）。
"""

from __future__ import annotations

from datetime import datetime, timedelta

import pytest

from lakehouse.trino import tasks as T

NOW = datetime(2026, 12, 11, 2, 0, 0)


def service(tmp_path=None, **kwargs) -> T.TaskService:
    kwargs.setdefault("clock", lambda: NOW)
    kwargs.setdefault("id_factory", iter([f"t{i}" for i in range(1, 100)]).__next__)
    store = T.TaskStore(tmp_path / "tasks.json") if tmp_path else None
    return T.TaskService(store, **kwargs)


def queued(svc: T.TaskService, **kwargs) -> T.ExportTask:
    return svc.submit(dataset="CAPTURE", **kwargs)


class TestSubmit:
    def test_submit_creates_queued_task(self) -> None:
        svc = service()
        task = queued(svc)
        assert task.status is T.TaskStatus.QUEUED
        assert task.created_at == NOW

    def test_approval_flow(self) -> None:
        svc = service()
        task = svc.submit(dataset="TOLL", requires_approval=True)
        assert task.status is T.TaskStatus.PENDING_APPROVAL
        svc.approve(task.task_id)
        assert task.status is T.TaskStatus.QUEUED

    def test_idempotency_key_returns_same_task(self) -> None:
        """网络超时后重试不能产生第二个任务和第二份文件。"""

        svc = service()
        first = queued(svc, idempotency_key="req-1")
        second = queued(svc, idempotency_key="req-1")
        assert first.task_id == second.task_id
        assert len(svc.all()) == 1

    def test_different_keys_create_different_tasks(self) -> None:
        svc = service()
        assert queued(svc, idempotency_key="a").task_id != queued(svc, idempotency_key="b").task_id

    def test_missing_task_raises(self) -> None:
        with pytest.raises(T.TaskNotFound):
            service().get("nope")


class TestStateMachine:
    def test_happy_path(self) -> None:
        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        assert task.status is T.TaskStatus.RUNNING
        svc.succeed(task.task_id, rows=100)
        assert task.status is T.TaskStatus.SUCCEEDED
        assert task.expire_at == NOW + timedelta(days=T.DEFAULT_RETENTION_DAYS)

    def test_cannot_succeed_without_running(self) -> None:
        svc = service()
        task = queued(svc)
        with pytest.raises(T.TaskStateError):
            svc.succeed(task.task_id)

    def test_cannot_run_a_canceled_task(self) -> None:
        """取消失效是最难查的一类事故：任务被取消后又被跑起来。"""

        svc = service()
        task = queued(svc)
        svc.cancel(task.task_id)
        with pytest.raises(T.TaskStateError):
            svc.start(task.task_id)

    def test_cancel_is_terminal(self) -> None:
        svc = service()
        task = queued(svc)
        svc.cancel(task.task_id)
        with pytest.raises(T.TaskStateError):
            svc.cancel(task.task_id)

    def test_failed_task_can_retry(self) -> None:
        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        svc.fail(task.task_id, "trino timeout")
        assert task.error == "trino timeout"
        svc.resume(task.task_id)
        assert task.status is T.TaskStatus.QUEUED
        assert task.error is None

    def test_running_task_cannot_be_resumed(self) -> None:
        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        with pytest.raises(T.TaskStateError):
            svc.resume(task.task_id)


class TestCheckpoint:
    def test_checkpoint_advances(self) -> None:
        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        svc.checkpoint(task.task_id, last_part=3, rows=3000, cursor="c3")
        assert task.last_part == 3
        assert task.row_count == 3000
        assert task.checkpoint["cursor"] == "c3"

    def test_checkpoint_cannot_go_backwards(self) -> None:
        """断点回退会重复写同一分片，OBS 上还会留下同名前缀的孤儿。"""

        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        svc.checkpoint(task.task_id, last_part=3, rows=3000)
        with pytest.raises(T.TaskStateError):
            svc.checkpoint(task.task_id, last_part=2, rows=2000)

    def test_checkpoint_requires_running(self) -> None:
        svc = service()
        task = queued(svc)
        with pytest.raises(T.TaskStateError):
            svc.checkpoint(task.task_id, last_part=1, rows=10)

    def test_resume_keeps_checkpoint(self) -> None:
        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        svc.checkpoint(task.task_id, last_part=7, rows=7000)
        svc.fail(task.task_id, "worker killed")
        svc.resume(task.task_id)
        assert task.last_part == 7
        assert task.checkpoint["rows"] == 7000

    def test_files_accumulate_and_total_bytes(self) -> None:
        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        svc.add_file(task.task_id, 1, "part-00001.csv", size_bytes=100, row_count=10)
        svc.add_file(task.task_id, 2, "part-00002.csv", size_bytes=150, row_count=15)
        assert task.file_count == 2
        assert task.total_bytes == 250


class TestStaleRecovery:
    def test_stale_running_goes_back_to_queue(self) -> None:
        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        task.updated_at = NOW - timedelta(minutes=T.STALE_RUNNING_MINUTES + 1)
        recovered = svc.recover_stale(now=NOW)
        assert recovered == [task.task_id]
        assert task.status is T.TaskStatus.QUEUED

    def test_fresh_running_is_left_alone(self) -> None:
        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        assert svc.recover_stale(now=NOW) == []
        assert task.status is T.TaskStatus.RUNNING

    def test_recovery_keeps_checkpoint(self) -> None:
        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        svc.checkpoint(task.task_id, last_part=4, rows=400)
        task.updated_at = NOW - timedelta(hours=1)
        svc.recover_stale(now=NOW)
        assert task.last_part == 4


class TestDownload:
    def test_signed_url_verifies(self) -> None:
        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        svc.add_file(task.task_id, 1, "part-00001.csv", size_bytes=10, row_count=1)
        svc.succeed(task.task_id)

        url = svc.download_url(task.task_id, part_no=1, now=NOW)
        assert "X-Expires=" in url and "X-Signature=" in url
        assert svc.verify_url(url, now=NOW) is True

    def test_expired_url_fails_verification(self) -> None:
        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        svc.add_file(task.task_id, 1, "p.csv", size_bytes=1, row_count=1)
        svc.succeed(task.task_id)
        url = svc.download_url(task.task_id, ttl_s=300, now=NOW)
        assert svc.verify_url(url, now=NOW + timedelta(seconds=301)) is False

    def test_tampered_expiry_fails_verification(self) -> None:
        """签名覆盖 expires：只签 key 的话，改过期时间就能续命。"""

        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        svc.add_file(task.task_id, 1, "p.csv", size_bytes=1, row_count=1)
        svc.succeed(task.task_id)
        url = svc.download_url(task.task_id, ttl_s=300, now=NOW)
        tampered = url.replace("X-Expires=", "X-Expires=9")
        assert svc.verify_url(tampered, now=NOW) is False

    def test_download_before_success_is_rejected(self) -> None:
        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        with pytest.raises(T.TaskStateError):
            svc.download_url(task.task_id)

    def test_download_after_expiry_is_gone(self) -> None:
        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        svc.add_file(task.task_id, 1, "p.csv", size_bytes=1, row_count=1)
        svc.succeed(task.task_id)
        svc.expire_due(now=NOW + timedelta(days=T.DEFAULT_RETENTION_DAYS + 1))
        with pytest.raises(T.TaskExpired):
            svc.download_url(task.task_id)

    def test_only_whitelisted_ttl(self) -> None:
        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        svc.add_file(task.task_id, 1, "p.csv", size_bytes=1, row_count=1)
        svc.succeed(task.task_id)
        with pytest.raises(T.TaskStateError):
            svc.download_url(task.task_id, ttl_s=86400)

    def test_unknown_part_is_rejected(self) -> None:
        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        svc.add_file(task.task_id, 1, "p.csv", size_bytes=1, row_count=1)
        svc.succeed(task.task_id)
        with pytest.raises(T.TaskStateError):
            svc.download_url(task.task_id, part_no=2)


class TestExpiry:
    def test_expire_due_marks_only_finished(self) -> None:
        svc = service()
        done = queued(svc)
        svc.start(done.task_id)
        svc.succeed(done.task_id)
        running = queued(svc)
        svc.start(running.task_id)

        expired = svc.expire_due(now=NOW + timedelta(days=T.DEFAULT_RETENTION_DAYS + 1))
        assert expired == [done.task_id]
        assert done.status is T.TaskStatus.EXPIRED
        assert running.status is T.TaskStatus.RUNNING

    def test_not_yet_due_is_untouched(self) -> None:
        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        svc.succeed(task.task_id)
        assert svc.expire_due(now=NOW + timedelta(days=1)) == []


class TestPersistence:
    def test_tasks_survive_restart(self, tmp_path) -> None:
        store = T.TaskStore(tmp_path / "tasks.json")
        svc = T.TaskService(store, clock=lambda: NOW, id_factory=lambda: "t1")
        task = svc.submit(dataset="CAPTURE")
        svc.start(task.task_id)
        svc.checkpoint(task.task_id, last_part=2, rows=20)

        reloaded = T.TaskService(T.TaskStore(tmp_path / "tasks.json"), clock=lambda: NOW)
        again = reloaded.get("t1")
        assert again.status is T.TaskStatus.RUNNING
        assert again.last_part == 2
        assert again.created_at == NOW

    def test_store_write_is_atomic(self, tmp_path) -> None:
        store = T.TaskStore(tmp_path / "tasks.json")
        svc = T.TaskService(store, clock=lambda: NOW, id_factory=lambda: "t1")
        svc.submit(dataset="CAPTURE")
        assert store.path.exists()
        assert not store.path.with_suffix(".json.tmp").exists()


class TestApiShape:
    def test_api_payload_matches_openapi_fields(self) -> None:
        svc = service()
        task = queued(svc, row_estimate=500)
        payload = task.as_api()
        assert payload["taskId"] == task.task_id
        assert payload["status"] == "QUEUED"
        assert payload["rowEstimate"] == 500
        assert "files" not in payload  # 空文件列表不出现，避免前端渲染空表格

    def test_files_are_rendered(self) -> None:
        svc = service()
        task = queued(svc)
        svc.start(task.task_id)
        svc.add_file(task.task_id, 1, "p.csv", size_bytes=9, row_count=3)
        svc.succeed(task.task_id)
        assert task.as_api()["files"][0]["partNo"] == 1

    def test_task_table_renders(self) -> None:
        svc = service()
        queued(svc)
        assert "| taskId |" in T.render_task_table(svc.all())
