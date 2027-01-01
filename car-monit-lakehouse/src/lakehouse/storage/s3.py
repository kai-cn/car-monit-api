"""
@description S3 兼容对象存储的抽象接口、配置模型、可切换客户端注册表与内置实现（boto3 / minio-py）。
@author Tencent Hunyuan Hy
@date 2027-01-01 22:20:00
@usage S3Settings.from_config / create_s3_client(settings)；业务代码仅依赖 S3Client 协议
@dependencies boto3（默认实现，可选依赖）；minio（minio 实现，可选依赖，仅选中时导入）

为什么要这一层抽象
------------------
当前部署用 RustFS 作为 S3 兼容对象存储，但后续可能迁到华为 OBS、MinIO 或云上 S3：
- 若业务层直接 `import boto3` 并拼参数，换存储/换 SDK 时要改遍媒体存储、初始化脚本与测试；
- 不同 S3 兼容实现的细节并不一致（例如 If-None-Match 冲突的错误码、分页 token、元数据键大小写），
  这些差异必须收敛在客户端实现内部，向上暴露同一套语义。

因此本模块定义：
1. ``S3Client`` 协议：业务需要的 8 个原子操作；未命中返回 ``None``/``False`` 而不是抛 SDK 异常；
2. ``S3Settings``：与 SDK 无关的连接配置，并能生成 Iceberg FileIO 需要的属性；
3. ``register_s3_client`` / ``create_s3_client``：按 ``LAKEHOUSE_S3_CLIENT`` 切换实现，迁移时只改配置或注册新实现。
"""

from __future__ import annotations

import threading
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from typing import Any, Callable, Mapping, Protocol, runtime_checkable
from urllib.parse import urlparse

_S3_URI_SCHEMES = ("s3", "s3a", "s3n")


@dataclass(frozen=True)
class S3ObjectHead:
    """HEAD 结果：不下载对象内容，避免把大对象读进内存。"""

    size: int
    metadata: Mapping[str, str] = field(default_factory=dict)
    last_modified: datetime | None = None


@dataclass(frozen=True)
class S3ListItem:
    key: str
    size: int
    last_modified: datetime | None = None


@dataclass(frozen=True)
class S3ListPage:
    """一页列举结果；``next_token`` 为空表示已到末尾。"""

    items: tuple[S3ListItem, ...]
    next_token: str | None = None


@dataclass(frozen=True)
class S3Settings:
    """与具体客户端 SDK 无关的 S3 连接配置。

    endpoint 必须显式配置（RustFS/MinIO/OBS 都是自建端点；云上 S3 也建议显式填区域端点，
    避免依赖不同 SDK 对默认端点的隐式推断）。bucket 对媒体存储必填，对 Iceberg warehouse
    可从 ``s3://<bucket>/...`` URI 中解析。
    """

    endpoint: str = ""
    bucket: str = ""
    access_key: str = ""
    secret_key: str = ""
    region: str = "us-east-1"
    path_style: bool = True
    client: str = "boto3"
    connect_timeout_s: float = 3.0
    read_timeout_s: float = 30.0
    max_pool_connections: int = 64
    max_attempts: int = 3
    signature_version: str = "s3v4"

    def catalog_properties(self) -> dict[str, str]:
        """生成 PyIceberg FileIO 的 S3 属性（``s3.*``）。

        显式 ``LAKEHOUSE_CATALOG_PROPERTIES`` 中的同名键优先级更高（由 Config 合并时保证），
        这样特殊环境仍可按需覆盖，而不必改代码。
        """

        props: dict[str, str] = {}
        if self.endpoint:
            props["s3.endpoint"] = self.endpoint
        if self.region:
            props["s3.region"] = self.region
        if self.access_key:
            props["s3.access-key-id"] = self.access_key
        if self.secret_key:
            props["s3.secret-access-key"] = self.secret_key
        # 自建 S3（RustFS/MinIO/OBS 私有化）通常不支持 virtual-host 风格，默认 path-style。
        props["s3.path-style-access"] = "true" if self.path_style else "false"
        return props

    def validate(self, *, require_credentials: bool = True) -> list[str]:
        """返回配置问题列表；调用方用惰性/启动校验统一报错。"""

        problems: list[str] = []
        if not self.endpoint:
            problems.append("S3 endpoint 不能为空")
        elif not self.endpoint.startswith(("http://", "https://")):
            problems.append("S3 endpoint 必须以 http:// 或 https:// 开头")
        if not self.client:
            problems.append("S3 client 不能为空")
        if require_credentials and (not self.access_key or not self.secret_key):
            problems.append("S3 access_key / secret_key 不能为空")
        if bool(self.access_key) != bool(self.secret_key):
            problems.append("S3 access_key 与 secret_key 必须成对提供")
        return problems


@runtime_checkable
class S3Client(Protocol):
    """业务层依赖的最小 S3 操作集合。

    实现必须保证：
    - ``head_object`` 未命中返回 ``None``（不抛 SDK 异常）；
    - ``put_object(if_none_match=True)`` 在目标键已存在时返回 ``False``（而不是抛异常）；
    - ``head_object`` 返回的 metadata 键统一小写（S3 兼容实现行为不一致，由客户端抹平）；
    - ``list_objects`` 单页最多 ``max_keys`` 个对象，通过 ``next_token`` 翻页。
    """

    @property
    def bucket(self) -> str: ...

    def ensure_bucket(self) -> None: ...

    def put_object(
        self,
        key: str,
        payload: bytes,
        *,
        content_type: str = "application/octet-stream",
        metadata: Mapping[str, str] | None = None,
        if_none_match: bool = False,
    ) -> bool: ...

    def head_object(self, key: str) -> S3ObjectHead | None: ...

    def get_object(self, key: str) -> bytes: ...

    def delete_object(self, key: str) -> None: ...

    def list_objects(
        self,
        prefix: str = "",
        *,
        continuation_token: str | None = None,
        max_keys: int = 1000,
    ) -> S3ListPage: ...

    def presign_get(self, key: str, ttl_seconds: int) -> str: ...


def _normalize_metadata(raw: Mapping[str, Any] | None) -> dict[str, str]:
    """S3 兼容实现的元数据键大小写不一致（RustFS/MinIO 小写，部分 SDK 保留原样），统一小写。"""

    if not raw:
        return {}
    return {str(k).lower(): str(v) for k, v in raw.items()}


def _is_not_found_code(code: str) -> bool:
    return code in {"404", "NoSuchKey", "NoSuchObject", "NotFound", "NoSuchBucket"}


class Boto3S3Client:
    """基于 boto3 的默认实现。

    为什么用线程本地 client：boto3 的 client/连接池不是为跨线程共享设计的；媒体批量上传常开多线程，
    共享一个 client 会在连接池上争用。boto3 的导入放在构造阶段而非模块顶层，保证未安装 boto3 的
    归档-only 部署可以正常导入 lakehouse 包，只在真正启用 S3 功能时报错并降级（/media/* 返回 503）。
    """

    def __init__(self, settings: S3Settings) -> None:
        problems = settings.validate(require_credentials=False)
        if not settings.bucket:
            problems.append("S3 bucket 不能为空")
        if problems:
            raise ValueError("S3 配置不合法：" + "；".join(problems))
        try:
            import boto3
            from botocore.config import Config as BotoConfig
        except ImportError as exc:  # pragma: no cover - 环境相关
            raise ImportError("未安装 boto3，无法使用 boto3 S3 客户端（pip install 'car-monit-lakehouse[s3]'）") from exc
        self.settings = settings
        self._bucket = settings.bucket
        self._boto3 = boto3
        self._config = BotoConfig(
            signature_version=settings.signature_version,
            s3={"addressing_style": "path" if settings.path_style else "virtual"},
            max_pool_connections=settings.max_pool_connections,
            retries={"max_attempts": settings.max_attempts, "mode": "standard"},
            connect_timeout=settings.connect_timeout_s,
            read_timeout=settings.read_timeout_s,
        )
        self._local = threading.local()

    @property
    def bucket(self) -> str:
        return self._bucket

    def _client(self) -> Any:
        client = getattr(self._local, "client", None)
        if client is None:
            kwargs: dict[str, Any] = {
                "endpoint_url": self.settings.endpoint,
                "region_name": self.settings.region,
                "config": self._config,
            }
            # 显式提供凭据时传参；留空时交给 boto3 默认凭据链（兼容云上 IAM Role）。
            if self.settings.access_key:
                kwargs["aws_access_key_id"] = self.settings.access_key
            if self.settings.secret_key:
                kwargs["aws_secret_access_key"] = self.settings.secret_key
            client = self._boto3.client("s3", **kwargs)
            self._local.client = client
        return client

    @staticmethod
    def _error_code(exc: Exception) -> str:
        response = getattr(exc, "response", None) or {}
        return str((response.get("Error") or {}).get("Code", ""))

    def ensure_bucket(self) -> None:
        from botocore.exceptions import ClientError

        client = self._client()
        try:
            client.head_bucket(Bucket=self._bucket)
        except ClientError as exc:
            if self._error_code(exc) not in {"404", "NoSuchBucket", "NotFound"}:
                raise
            client.create_bucket(Bucket=self._bucket)

    def put_object(
        self,
        key: str,
        payload: bytes,
        *,
        content_type: str = "application/octet-stream",
        metadata: Mapping[str, str] | None = None,
        if_none_match: bool = False,
    ) -> bool:
        from botocore.exceptions import ClientError

        kwargs: dict[str, Any] = {
            "Bucket": self._bucket,
            "Key": key,
            "Body": payload,
            "ContentType": content_type,
            "Metadata": dict(metadata or {}),
        }
        if if_none_match:
            kwargs["IfNoneMatch"] = "*"
        try:
            self._client().put_object(**kwargs)
            return True
        except ClientError as exc:
            # 各 S3 兼容实现条件写入冲突的错误码不同（AWS PreconditionFailed、S3 412、
            # RustFS/MinIO 也可能返回 409），统一翻译成 False 由上层按内容哈希判定幂等。
            if if_none_match and self._error_code(exc) in {
                "PreconditionFailed",
                "412",
                "409",
                "ConditionalRequestConflict",
            }:
                return False
            raise

    def head_object(self, key: str) -> S3ObjectHead | None:
        from botocore.exceptions import ClientError

        try:
            meta = self._client().head_object(Bucket=self._bucket, Key=key)
        except ClientError as exc:
            if _is_not_found_code(self._error_code(exc)):
                return None
            raise
        return S3ObjectHead(
            size=int(meta.get("ContentLength", 0)),
            metadata=_normalize_metadata(meta.get("Metadata")),
            last_modified=meta.get("LastModified"),
        )

    def get_object(self, key: str) -> bytes:
        body = self._client().get_object(Bucket=self._bucket, Key=key)["Body"]
        try:
            return body.read()
        finally:
            body.close()

    def delete_object(self, key: str) -> None:
        self._client().delete_object(Bucket=self._bucket, Key=key)

    def list_objects(
        self,
        prefix: str = "",
        *,
        continuation_token: str | None = None,
        max_keys: int = 1000,
    ) -> S3ListPage:
        kwargs: dict[str, Any] = {
            "Bucket": self._bucket,
            "Prefix": prefix,
            "MaxKeys": max(1, int(max_keys)),
        }
        if continuation_token:
            kwargs["ContinuationToken"] = continuation_token
        resp = self._client().list_objects_v2(**kwargs)
        items = tuple(
            S3ListItem(
                key=item["Key"],
                size=int(item.get("Size", 0)),
                last_modified=item.get("LastModified"),
            )
            for item in resp.get("Contents", [])
        )
        next_token = resp.get("NextContinuationToken") if resp.get("IsTruncated") else None
        return S3ListPage(items=items, next_token=next_token)

    def presign_get(self, key: str, ttl_seconds: int) -> str:
        return self._client().generate_presigned_url(
            "get_object",
            Params={"Bucket": self._bucket, "Key": key},
            ExpiresIn=int(ttl_seconds),
        )


class MinioS3Client:
    """基于 minio-py 的可切换实现（迁移出口示例；未安装 minio 时仅在选中该实现时报错）。

    已知差异：minio-py 的 ``put_object`` 不暴露 If-None-Match 头，这里用 HEAD 预检降级实现；
    并发窗口内依赖调用方唯一索引兜底（与 ``store_s3`` 文档中的边界一致）。默认仍推荐 boto3。
    """

    def __init__(self, settings: S3Settings, *, client: Any | None = None) -> None:
        problems = settings.validate(require_credentials=False)
        if not settings.bucket:
            problems.append("S3 bucket 不能为空")
        if problems:
            raise ValueError("S3 配置不合法：" + "；".join(problems))
        self.settings = settings
        self._bucket = settings.bucket
        if client is not None:
            self._minio = client
            return
        try:
            from minio import Minio
        except ImportError as exc:  # pragma: no cover - 环境相关
            raise ImportError("未安装 minio，无法使用 minio S3 客户端（pip install minio）") from exc
        parsed = urlparse(settings.endpoint)
        endpoint = parsed.netloc or settings.endpoint
        secure = parsed.scheme.lower() == "https"
        self._minio = Minio(
            endpoint,
            access_key=settings.access_key or None,
            secret_key=settings.secret_key or None,
            secure=secure,
            region=settings.region or None,
        )

    @property
    def bucket(self) -> str:
        return self._bucket

    def ensure_bucket(self) -> None:
        if not self._minio.bucket_exists(self._bucket):
            self._minio.make_bucket(self._bucket)

    def put_object(
        self,
        key: str,
        payload: bytes,
        *,
        content_type: str = "application/octet-stream",
        metadata: Mapping[str, str] | None = None,
        if_none_match: bool = False,
    ) -> bool:
        import io

        if if_none_match and self.head_object(key) is not None:
            return False
        self._minio.put_object(
            self._bucket,
            key,
            io.BytesIO(payload),
            length=len(payload),
            content_type=content_type,
            metadata=dict(metadata or {}),
        )
        return True

    def head_object(self, key: str) -> S3ObjectHead | None:
        from minio.error import S3Error

        try:
            stat = self._minio.stat_object(self._bucket, key)
        except S3Error as exc:
            if _is_not_found_code(str(getattr(exc, "code", ""))):
                return None
            raise
        return S3ObjectHead(
            size=int(getattr(stat, "size", 0) or 0),
            metadata=_normalize_metadata(getattr(stat, "metadata", None)),
            last_modified=getattr(stat, "last_modified", None),
        )

    def get_object(self, key: str) -> bytes:
        resp = self._minio.get_object(self._bucket, key)
        try:
            return resp.read()
        finally:
            resp.close()
            release = getattr(resp, "release_conn", None)
            if callable(release):
                release()

    def delete_object(self, key: str) -> None:
        self._minio.remove_object(self._bucket, key)

    def list_objects(
        self,
        prefix: str = "",
        *,
        continuation_token: str | None = None,
        max_keys: int = 1000,
    ) -> S3ListPage:
        iterator = self._minio.list_objects(
            self._bucket,
            prefix=prefix,
            recursive=True,
            start_after=continuation_token or None,
        )
        items: list[S3ListItem] = []
        next_token: str | None = None
        limit = max(1, int(max_keys))
        for obj in iterator:
            if len(items) >= limit:
                # peek 到一个多余对象说明后面还有页；下一页用 start_after=本页最后一个键继续。
                next_token = items[-1].key
                break
            items.append(
                S3ListItem(
                    key=getattr(obj, "object_name", ""),
                    size=int(getattr(obj, "size", 0) or 0),
                    last_modified=getattr(obj, "last_modified", None),
                )
            )
        return S3ListPage(items=tuple(items), next_token=next_token)

    def presign_get(self, key: str, ttl_seconds: int) -> str:
        return self._minio.presigned_get_object(
            self._bucket, key, expires=timedelta(seconds=int(ttl_seconds))
        )


def extract_bucket_from_uri(uri: str) -> str:
    """从 ``s3://bucket/prefix``（兼容 s3a/s3n）提取 bucket；不合法直接报错，避免把 URI 当键写错位置。"""

    parsed = urlparse((uri or "").strip())
    if parsed.scheme not in _S3_URI_SCHEMES or not parsed.netloc:
        raise ValueError(f"不是合法的 S3 URI：{uri!r}（需要 s3://<bucket>/<prefix>）")
    return parsed.netloc


S3ClientFactory = Callable[[S3Settings], S3Client]
_FACTORIES: dict[str, S3ClientFactory] = {}


def register_s3_client(name: str, factory: S3ClientFactory, *, replace: bool = False) -> None:
    """注册一个新的 S3 客户端实现；迁移到新 SDK 时只需注册并在配置里切换 ``LAKEHOUSE_S3_CLIENT``。

    默认禁止覆盖内置实现，避免无意中把 boto3 替换掉；显式 ``replace=True`` 才允许。
    """

    key = (name or "").strip().lower()
    if not key:
        raise ValueError("S3 客户端名称不能为空")
    if not callable(factory):
        raise TypeError("S3 客户端工厂必须可调用")
    if key in _FACTORIES and not replace:
        raise ValueError(f"S3 客户端 {key!r} 已注册；如需替换请传 replace=True")
    _FACTORIES[key] = factory


def available_s3_clients() -> tuple[str, ...]:
    return tuple(sorted(_FACTORIES))


def create_s3_client(settings: S3Settings) -> S3Client:
    """按 settings.client 选择实现并创建客户端。配置名不区分大小写。"""

    name = (settings.client or "boto3").strip().lower()
    try:
        factory = _FACTORIES[name]
    except KeyError as exc:
        raise ValueError(
            f"未知 S3 客户端实现 {name!r}，可选：{', '.join(available_s3_clients())}"
        ) from exc
    return factory(settings)


register_s3_client("boto3", Boto3S3Client)
register_s3_client("minio", MinioS3Client)
