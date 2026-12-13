"""S3/MinIO 版媒体存储的语义测试（与内存版同一组断言）。

为什么这组测试要能跳过
----------------------
CI 上没有 MinIO。跳过不是"不测"：本地/联调环境把 ``MEDIA_S3_ENDPOINT`` 设上就跑，
和内存版共用同一批语义断言——这正是拆成两个类而不是加分支的理由。
`pytest.mark.skipif` 会让"没跑"显式出现在报告里，不会伪装成"通过"。
"""
from __future__ import annotations

import os
import socket
import uuid
from datetime import datetime, timezone
from urllib.parse import urlparse

import pytest

# boto3 是可选依赖（pyproject 的 [s3]/[dev] extra）。顶层直接 import 会让
# "没装 boto3" 的干净环境在 **collection 阶段** 就中断整个 pytest 会话——
# 连不相关的测试都跑不了。importorskip 让这一文件整体 skip，与本文件
# docstring 里"没跑要显式出现在报告里"的约定一致。
pytest.importorskip("boto3", reason="boto3 是可选依赖，未安装时跳过 S3 语义测试")

from lakehouse.media.keys import image_id, object_key, sha256_of
from lakehouse.media.policy import DeletionRequest
from lakehouse.media.store_s3 import S3MediaStore

ENDPOINT = os.environ.get("MEDIA_S3_ENDPOINT", "http://127.0.0.1:9000")
BUCKET = os.environ.get("MEDIA_S3_BUCKET", "lake")
ACCESS = os.environ.get("MEDIA_S3_ACCESS_KEY", "lakeadmin")
SECRET = os.environ.get("MEDIA_S3_SECRET_KEY", "lakeadmin123")


def _reachable() -> bool:
    parsed = urlparse(ENDPOINT)
    host = parsed.hostname or "127.0.0.1"
    port = parsed.port or (443 if parsed.scheme == "https" else 80)
    try:
        with socket.create_connection((host, port), timeout=1.0):
            return True
    except OSError:
        return False


pytestmark = pytest.mark.skipif(not _reachable(), reason=f"MinIO 不可达：{ENDPOINT}")


@pytest.fixture()
def store() -> S3MediaStore:
    s = S3MediaStore(ENDPOINT, BUCKET, ACCESS, SECRET)
    s.ensure_bucket()
    return s


@pytest.fixture()
def payload() -> bytes:
    # 每次跑用不同内容，避免与上一轮的残留对象撞键
    return b"jpeg-bytes-" + uuid.uuid4().bytes * 8


def test_put_then_get_roundtrip(store, payload):
    captured = datetime.now(timezone.utc)
    ref = store.put(payload, captured)
    assert ref.deduplicated is False
    assert store.get(ref.key) == payload


def test_second_put_is_idempotent(store, payload):
    captured = datetime.now(timezone.utc)
    first = store.put(payload, captured)
    second = store.put(payload, captured)
    assert second.deduplicated is True
    assert second.key == first.key
    assert second.media_id == first.media_id


def test_media_id_is_derived_from_content(store, payload):
    captured = datetime.now(timezone.utc)
    ref = store.put(payload, captured)
    assert ref.media_id == image_id(sha256_of(payload))
    assert ref.key == object_key(ref.media_id, captured)


def test_head_reports_size_and_hash(store, payload):
    captured = datetime.now(timezone.utc)
    ref = store.put(payload, captured)
    head = store.head(ref.media_id, captured)
    assert head is not None
    assert head.size == len(payload)
    assert head.sha256 == sha256_of(payload)


def test_delete_requires_matching_sha(store, payload):
    captured = datetime.now(timezone.utc)
    ref = store.put(payload, captured)
    bad = DeletionRequest(
        media_id=ref.media_id, sha256="0" * 64, reason="错哈希",
        operator="op-a", approver="op-b",
    )
    with pytest.raises(ValueError):
        store.delete(bad, captured)
    # 拒绝之后对象必须还在
    assert store.get(ref.key) == payload


def test_delete_emits_certificate(store, payload):
    captured = datetime.now(timezone.utc)
    ref = store.put(payload, captured)
    certificates = []
    store.audit = certificates.append
    request = DeletionRequest(
        media_id=ref.media_id, sha256=sha256_of(payload), reason="到期删除",
        operator="op-a", approver="op-b",
    )
    cert = store.delete(request, captured)
    assert cert.sha256 == sha256_of(payload)
    assert cert.object_key == ref.key
    assert certificates and certificates[0].media_id == ref.media_id
    assert store.head(ref.media_id, captured) is None


def test_delete_evidence_is_forbidden(store, payload):
    captured = datetime.now(timezone.utc)
    request = DeletionRequest(
        media_id="img_" + "A" * 26, sha256="0" * 64, reason="x",
        operator="op-a", approver="op-b", kind="evidence",
    )
    with pytest.raises(ValueError):
        request.validate()


def test_same_person_cannot_delete(store, payload):
    request = DeletionRequest(
        media_id="img_" + "A" * 26, sha256="0" * 64, reason="x",
        operator="same", approver="same",
    )
    with pytest.raises(ValueError):
        request.validate()


def test_presign_has_signature(store, payload):
    captured = datetime.now(timezone.utc)
    ref = store.put(payload, captured)
    url = store.presign(ref.key, 300)
    assert "X-Amz-Signature" in url
    assert ref.key in url


def test_iter_keys_paginates(store, payload):
    """50 个对象分页列举必须全部拿到（每页 1000，这里只验证不漏）。"""
    captured = datetime.now(timezone.utc)
    day = captured.strftime("%Y/%m/%d/%H")
    created = []
    for i in range(50):
        p = payload + i.to_bytes(2, "big")
        created.append(store.put(p, captured).key)
    listed = {k for k, _, _ in store.iter_keys(f"capture/{day}/")}
    assert set(created).issubset(listed)
