"""内容寻址存储的最小实现（内存版）+ 删除审计。

为什么先做内存实现
------------------
对象存储（OBS/MinIO）在本仓没有可用的联调环境，但**幂等语义、键布局、删除审计**
这三件事与后端无关，可以先用内存实现钉死。等 OBS 客户端接入时，只要满足同一组测试
（`test_media_store.py`），就说明语义没走样——这是"接口先行"而不是"占位实现"。

幂等的判定标准是**内容哈希**，不是 mediaId 字符串：mediaId 由哈希推导，
如果有人传了一个"看起来合法"的 id 但内容不同，必须拒绝（否则等于允许覆盖证据）。
"""
from __future__ import annotations

from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Callable

from .keys import ObjectRef, image_id, object_key, sha256_of
from .policy import DeletionCertificate, DeletionRequest, build_certificate


@dataclass
class StoredObject:
    media_id: str
    key: str
    payload: bytes
    sha256: str
    stored_at: datetime


@dataclass
class InMemoryMediaStore:
    """内容寻址存储。``audit`` 是审计出口（生产接 `ctl.image_deletion_audit`）。"""

    audit: Callable[[DeletionCertificate], None] = lambda cert: None
    clock: Callable[[], datetime] = lambda: datetime.now(timezone.utc)
    _objects: dict[str, StoredObject] = field(default_factory=dict)
    _by_sha: dict[str, str] = field(default_factory=dict)

    def put(self, payload: bytes, captured_at: datetime, kind: str = "capture",
            ext: str = "jpg") -> ObjectRef:
        if not payload:
            raise ValueError("空对象不允许入库")
        digest = sha256_of(payload)
        media_id = image_id(digest)
        existing = self._objects.get(media_id)
        if existing is not None:
            if existing.sha256 != digest:
                # 同一个 id 不同内容 = 哈希碰撞或有人伪造 id，两种情况都必须停
                raise ValueError(f"mediaId {media_id} 已存在但内容不同（哈希碰撞或伪造）")
            return ObjectRef(key=existing.key, media_id=media_id, deduplicated=True)

        key = object_key(media_id, captured_at, kind, ext)
        self._objects[media_id] = StoredObject(
            media_id=media_id, key=key, payload=payload, sha256=digest, stored_at=self.clock())
        self._by_sha[digest] = media_id
        return ObjectRef(key=key, media_id=media_id, deduplicated=False)

    def get(self, media_id: str) -> StoredObject | None:
        return self._objects.get(media_id)

    def find_by_sha(self, digest: str) -> StoredObject | None:
        media_id = self._by_sha.get(digest)
        return self._objects.get(media_id) if media_id else None

    def delete(self, request: DeletionRequest) -> DeletionCertificate:
        request.validate()
        stored = self._objects.get(request.media_id)
        if stored is None:
            raise KeyError(f"对象不存在：{request.media_id}")
        if stored.sha256 != request.sha256:
            # 证书里的 sha256 与对象不符 → 删除的不是"那一张"，拒绝
            raise ValueError("删除请求的 sha256 与对象不符，拒绝删除")
        certificate = build_certificate(request, stored.key, self.clock())
        del self._objects[request.media_id]
        self._by_sha.pop(stored.sha256, None)
        self.audit(certificate)
        return certificate

    def count(self) -> int:
        return len(self._objects)
