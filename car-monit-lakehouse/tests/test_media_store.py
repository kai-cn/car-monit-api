"""媒体键、TTL、分层与删除审计（T-10 / MVE-9）。

四条验收对应四类事故：
- 同内容不同键 → 存储翻倍、对账对不上；
- 64 位 id → 261 亿对象下碰撞，证据串号；
- TTL 写错 → 页面图片 403 或永久链接泄露；
- 删除无证书 → 事后无法证明"删的是哪一张"。
"""

from __future__ import annotations

from datetime import datetime, timedelta, timezone

import pytest

from lakehouse.media.keys import image_id, is_sha256_hex, object_key, sha256_of
from lakehouse.media.policy import (
    TTL_SECONDS,
    DeletionRequest,
    build_certificate,
    expires_at,
    tier_for,
    ttl_for,
)
from lakehouse.media.store import InMemoryMediaStore

FIXED = datetime(2026, 12, 12, 3, 4, 5, tzinfo=timezone.utc)


def test_image_id_is_130_bits_base32() -> None:
    digest = sha256_of(b"plate-jiangxi-0001")
    mid = image_id(digest)
    assert mid.startswith("img_")
    assert len(mid) == 30
    # Crockford 字母表不含 I/L/O/U
    assert not set(mid[4:]) & set("ILOU")


def test_image_id_rejects_short_or_non_hex() -> None:
    with pytest.raises(ValueError):
        image_id("abc123")
    with pytest.raises(ValueError):
        image_id("z" * 64)


def test_same_content_same_id() -> None:
    a = image_id(sha256_of(b"same-bytes"))
    b = image_id(sha256_of(b"same-bytes"))
    assert a == b
    assert a != image_id(sha256_of(b"other-bytes"))


def test_object_key_layout_uses_capture_time() -> None:
    mid = image_id(sha256_of(b"x"))
    key = object_key(mid, FIXED)
    assert key.startswith("capture/2026/12/12/03/")
    assert key.endswith(f"{mid}.jpg")
    assert f"/{mid[4:8]}/" in key, "必须有 id 前缀分桶，避免单前缀热点"


def test_object_key_rejects_naive_datetime() -> None:
    mid = image_id(sha256_of(b"x"))
    with pytest.raises(ValueError):
        object_key(mid, datetime(2026, 12, 12, 3, 4, 5))


def test_object_key_rejects_bad_media_id_and_ext() -> None:
    with pytest.raises(ValueError):
        object_key("img_short", FIXED)
    mid = image_id(sha256_of(b"x"))
    with pytest.raises(ValueError):
        object_key(mid, FIXED, ext="exe")


def test_ttl_policy() -> None:
    assert TTL_SECONDS == {"detail": 300, "export": 600, "thumbnail": 3600}
    assert ttl_for("detail") == 300
    with pytest.raises(ValueError):
        ttl_for("forever")
    exp = expires_at("export", FIXED)
    assert exp - FIXED == timedelta(seconds=600)


def test_tier_boundaries() -> None:
    assert tier_for(0) == "STANDARD"
    assert tier_for(29) == "STANDARD"
    assert tier_for(30) == "IA"
    assert tier_for(89) == "IA"
    assert tier_for(90) == "ARCHIVE"
    assert tier_for(364) == "ARCHIVE"
    assert tier_for(365) is None
    assert tier_for(6, "temp") == "STANDARD"
    assert tier_for(7, "temp") is None
    assert tier_for(1094, "evidence") == "ARCHIVE"
    with pytest.raises(ValueError):
        tier_for(-1)


def test_store_is_idempotent_by_content() -> None:
    store = InMemoryMediaStore(clock=lambda: FIXED)
    first = store.put(b"frame-1", FIXED)
    second = store.put(b"frame-1", FIXED)
    assert first.deduplicated is False
    assert second.deduplicated is True
    assert first.key == second.key
    assert store.count() == 1


def test_store_rejects_empty_payload() -> None:
    store = InMemoryMediaStore()
    with pytest.raises(ValueError):
        store.put(b"", FIXED)


def test_delete_requires_certificate_fields() -> None:
    store = InMemoryMediaStore(clock=lambda: FIXED)
    ref = store.put(b"frame-2", FIXED)
    digest = sha256_of(b"frame-2")

    with pytest.raises(ValueError):
        DeletionRequest(ref.media_id, "", "误传", "ops", "lead").validate()
    with pytest.raises(ValueError):
        DeletionRequest(ref.media_id, digest, " ", "ops", "lead").validate()
    with pytest.raises(ValueError):
        DeletionRequest(ref.media_id, digest, "误传", "ops", "ops").validate()
    with pytest.raises(ValueError):
        DeletionRequest(ref.media_id, digest, "误传", "ops", "lead", kind="evidence").validate()


def test_delete_writes_certificate_and_audit() -> None:
    certs = []
    store = InMemoryMediaStore(audit=certs.append, clock=lambda: FIXED)
    ref = store.put(b"frame-3", FIXED)
    digest = sha256_of(b"frame-3")

    cert = store.delete(DeletionRequest(ref.media_id, digest, "重复抓拍", "ops-zhang", "lead-li"))

    assert cert.media_id == ref.media_id
    assert cert.sha256 == digest
    assert cert.object_key == ref.key
    assert cert.deleted_at == FIXED
    assert certs == [cert]
    assert store.count() == 0
    assert store.get(ref.media_id) is None


def test_delete_with_wrong_sha_is_rejected() -> None:
    store = InMemoryMediaStore(clock=lambda: FIXED)
    ref = store.put(b"frame-4", FIXED)
    with pytest.raises(ValueError):
        store.delete(DeletionRequest(ref.media_id, "0" * 64, "误删", "ops", "lead"))
    assert store.count() == 1, "拒绝删除时对象必须还在"


def test_delete_missing_object() -> None:
    store = InMemoryMediaStore()
    with pytest.raises(KeyError):
        store.delete(DeletionRequest("img_" + "A" * 26, "0" * 64, "误删", "ops", "lead"))


def test_certificate_is_serialisable() -> None:
    mid = "img_" + "A" * 26
    cert = build_certificate(
        DeletionRequest(mid, "a" * 64, "重复", "ops", "lead"), "capture/2026/12/12/03/AAAA/x.jpg", FIXED)
    payload = cert.as_dict()
    assert payload["certificateVersion"] == "v1"
    assert payload["sha256"] == "a" * 64
    assert payload["deletedAt"] == FIXED.isoformat()


def test_is_sha256_hex() -> None:
    assert is_sha256_hex("a" * 64)
    assert not is_sha256_hex("a" * 63)
    assert not is_sha256_hex("z" * 64)
