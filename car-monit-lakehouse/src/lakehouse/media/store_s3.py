"""
@description S3 兼容对象存储版内容寻址媒体存储：与内存实现同一套语义，S3 访问经 lakehouse.storage.s3 抽象接口
             注入（默认 boto3，可切换 minio 等实现），不绑定具体 SDK/厂商（RustFS/MinIO/OBS/S3 通用）。
@author Tencent Hunyuan Hy
@date 2027-01-01 22:25:00
@usage S3MediaStore(endpoint, bucket, access_key, secret_key) 或 S3MediaStore(client=自定义 S3Client)
@dependencies 具体 SDK 由 lakehouse.storage.s3.create_s3_client 按 LAKEHOUSE_S3_CLIENT/LAKEHOUSE_MEDIA_CLIENT 选择

为什么单独一个类而不是给 InMemoryMediaStore 加开关
------------------------------------------------
内存实现是**语义基准**（`test_media_store.py` 钉死的那 16 个用例）。如果给它加
`if backend == "s3"`，测试跑的就是"带分支的假存储"，S3 分支永远覆盖不到；
分成两个类、共用 `keys.py` / `policy.py`，同一个测试套件跑两遍，语义才真的对齐。

S3 与内存的三个真实差异，这里必须显式处理
------------------------------------------
1. **幂等不能只看"键存在"**：键由内容哈希推导，键存在只说明"某个同哈希对象在"。
   S3 上必须回读对象元数据里的 sha256 再比一次——否则一个被篡改/被复用的键
   会被当成"幂等命中"直接返回。
2. **删除要证明删的是哪一个**：`delete_object` 只吃键。删之前先 HEAD 拿 sha256，
   与删除请求里的 sha256 比对，不一致就拒绝——这是删除证书能成立的前提。
3. **列举是分页的**：分层/巡检必须走 list 的 ContinuationToken，
   一次 list 最多 1000 个，写 `while True` 而不是"一次拿完"。

并发说明
--------
客户端连接池/线程本地策略收在 S3Client 实现内部（Boto3S3Client 使用线程本地 client）。
50 万对象上传时线程数建议 32：再高收益递减，单节点对象存储会先打满 CPU。

已知边界：同一内容、不同抓拍时间会落成两个对象
----------------------------------------------
键布局里带 ``yyyy/MM/dd/HH``（生命周期要按日期前缀生效），而幂等判定是"HEAD 推导出的键"。
所以同一张图如果带着两个不同的 ``captured_at`` 上传，会得到两个键、两个对象——
内存实现按 mediaId 索引，不会出现这种情况，**两者在这一点上语义不同**。

真实链路里 ``captured_at`` 是图片自身属性（事件时间），同内容必然同时间，不会触发；
但如果上游"补传时用了上传时间"，就会悄悄产生重复对象、成本翻倍。生产兜底是
``ctl.media_object`` 上对 ``image_id`` 建唯一索引，落库失败即回滚对象。
这里显式记下来，而不是假装内容寻址自动解决了它。
"""
from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Callable, Iterator

from ..storage.s3 import S3Client, S3Settings, create_s3_client
from .keys import ObjectRef, image_id, object_key, sha256_of
from .policy import DeletionCertificate, DeletionRequest, build_certificate

#: 元数据键：S3 会把 x-amz-meta-* 统一小写返回
_META_SHA = "sha256"


@dataclass
class S3StoredObject:
    """HEAD 的结果。不下载内容——详情页要的是签名 URL，不是把 100KB 读进内存。"""

    media_id: str
    key: str
    size: int
    sha256: str
    stored_at: datetime


class S3MediaStore:
    """内容寻址对象存储（RustFS / MinIO / OBS / S3 通用）。

    两种装配方式：
    - ``S3MediaStore(client=...)``：直接注入满足 ``S3Client`` 协议的实现（测试、迁移期自定义客户端）；
    - ``S3MediaStore(endpoint, bucket, access_key, secret_key, ...)``：兼容既有调用方，
      内部通过 ``create_s3_client`` 按 ``client_name`` 从注册表创建客户端。
    """

    def __init__(
        self,
        endpoint: str = "",
        bucket: str = "",
        access_key: str = "",
        secret_key: str = "",
        region: str = "us-east-1",
        audit: Callable[[DeletionCertificate], None] | None = None,
        clock: Callable[[], datetime] | None = None,
        max_pool_connections: int = 64,
        *,
        client: S3Client | None = None,
        client_name: str = "boto3",
        path_style: bool = True,
    ) -> None:
        self.endpoint = endpoint
        self.region = region
        self.audit = audit or (lambda cert: None)
        self.clock = clock or (lambda: datetime.now(timezone.utc))
        if client is not None:
            self._client = client
            self.bucket = client.bucket
        else:
            settings = S3Settings(
                endpoint=endpoint,
                bucket=bucket,
                access_key=access_key,
                secret_key=secret_key,
                region=region,
                path_style=path_style,
                client=client_name,
                max_pool_connections=max_pool_connections,
            )
            self._client = create_s3_client(settings)
            self.bucket = bucket

    @property
    def client(self) -> S3Client:
        """底层 S3 客户端（只读暴露，便于运维探针/测试替换）。"""

        return self._client

    def ensure_bucket(self) -> None:
        self._client.ensure_bucket()

    # ---- 写入 -----------------------------------------------------------

    def put(
        self,
        payload: bytes,
        captured_at: datetime,
        kind: str = "capture",
        ext: str = "jpg",
    ) -> ObjectRef:
        """上传一个对象；同内容重复上传返回 ``deduplicated=True``。

        幂等判定：先 HEAD 推导出的键，比对元数据 sha256。命中且一致 → 直接返回；
        命中但不一致 → 抛错（键被占用，说明哈希碰撞或有人伪造 id）。
        """
        if not payload:
            raise ValueError("空对象不允许入库")
        digest = sha256_of(payload)
        media_id = image_id(digest)
        key = object_key(media_id, captured_at, kind, ext)

        existing = self._client.head_object(key)
        if existing is not None:
            if existing.metadata.get(_META_SHA) != digest:
                raise ValueError(f"mediaId {media_id} 已存在但内容不同（哈希碰撞或伪造）")
            return ObjectRef(key=key, media_id=media_id, deduplicated=True)

        self._client.put_object(
            key,
            payload,
            content_type="image/jpeg" if ext in ("jpg", "jpeg") else "application/octet-stream",
            metadata={_META_SHA: digest, "captured-at": captured_at.isoformat()},
        )
        return ObjectRef(key=key, media_id=media_id, deduplicated=False)

    def put_if_absent(
        self,
        payload: bytes,
        captured_at: datetime,
        kind: str = "capture",
        ext: str = "jpg",
    ) -> ObjectRef:
        """并发安全的幂等写入：条件 PUT（``If-None-Match: *``）由服务端保证只有一个写成功。

        `put` 的 HEAD-then-PUT 在并发下有两个线程同时"没看到"就都写一次，
        内容一样所以结果正确，但白传一遍。批量导入用这个。
        条件冲突的具体错误码已由 ``S3Client`` 实现抹平为返回 ``False``。
        """
        if not payload:
            raise ValueError("空对象不允许入库")
        digest = sha256_of(payload)
        media_id = image_id(digest)
        key = object_key(media_id, captured_at, kind, ext)
        created = self._client.put_object(
            key,
            payload,
            content_type="image/jpeg" if ext in ("jpg", "jpeg") else "application/octet-stream",
            metadata={_META_SHA: digest, "captured-at": captured_at.isoformat()},
            if_none_match=True,
        )
        if created:
            return ObjectRef(key=key, media_id=media_id, deduplicated=False)
        existing = self._client.head_object(key)
        if existing is None:
            # 服务端说条件冲突却又 HEAD 不到：不能静默当作幂等成功，必须报错暴露后端异常。
            raise RuntimeError(f"条件写入冲突但对象不可读：{key}")
        if existing.metadata.get(_META_SHA) != digest:
            raise ValueError(f"mediaId {media_id} 已存在但内容不同")
        return ObjectRef(key=key, media_id=media_id, deduplicated=True)

    # ---- 读取 -----------------------------------------------------------

    def head(self, media_id: str, captured_at: datetime, kind: str = "capture",
             ext: str = "jpg") -> S3StoredObject | None:
        key = object_key(media_id, captured_at, kind, ext)
        meta = self._client.head_object(key)
        if meta is None:
            return None
        return S3StoredObject(
            media_id=media_id,
            key=key,
            size=meta.size,
            sha256=meta.metadata.get(_META_SHA, ""),
            stored_at=meta.last_modified or self.clock(),
        )

    def get(self, key: str) -> bytes:
        return self._client.get_object(key)

    def presign(self, key: str, ttl_seconds: int) -> str:
        """签名 URL。TTL 由 `policy.ttl_for` 给，不要在这里写死。"""
        return self._client.presign_get(key, ttl_seconds)

    # ---- 列举与巡检 -----------------------------------------------------

    def iter_keys(self, prefix: str = "") -> Iterator[tuple[str, int, datetime]]:
        """按前缀流式列举 ``(key, size, last_modified)``，内部处理分页。"""
        token: str | None = None
        while True:
            page = self._client.list_objects(
                prefix, continuation_token=token, max_keys=1000
            )
            for item in page.items:
                yield item.key, item.size, item.last_modified or self.clock()
            if not page.next_token:
                return
            token = page.next_token

    def count(self, prefix: str = "") -> int:
        return sum(1 for _ in self.iter_keys(prefix))

    def total_bytes(self, prefix: str = "") -> int:
        return sum(size for _, size, _ in self.iter_keys(prefix))

    # ---- 删除 -----------------------------------------------------------

    def delete(self, request: DeletionRequest, captured_at: datetime,
               ext: str = "jpg") -> DeletionCertificate:
        """按删除请求删对象并出证书；sha256 不符一律拒绝。"""
        request.validate()
        key = object_key(request.media_id, captured_at, request.kind, ext)
        meta = self._client.head_object(key)
        if meta is None:
            raise KeyError(f"对象不存在：{request.media_id}")
        stored_sha = meta.metadata.get(_META_SHA, "")
        if stored_sha != request.sha256:
            raise ValueError("删除请求的 sha256 与对象不符，拒绝删除")
        certificate = build_certificate(request, key, self.clock())
        self._client.delete_object(key)
        self.audit(certificate)
        return certificate
