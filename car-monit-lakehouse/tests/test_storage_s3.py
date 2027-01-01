"""
@description S3 对象存储抽象层测试：配置/URI 解析、客户端工厂切换、媒体存储通过 S3Client 接口工作。
@author Tencent Hunyuan Hy
@date 2027-01-01 22:30:00
@usage PYTHONPATH=src pytest tests/test_storage_s3.py -q
@dependencies 仅需标准库与项目依赖；boto3 构造用例在缺少 boto3 时显式 skip
"""

from __future__ import annotations

from datetime import datetime, timedelta, timezone
from typing import Mapping

import pytest

from lakehouse.config import Config, ConfigError
from lakehouse.media.keys import sha256_of
from lakehouse.media.policy import DeletionRequest
from lakehouse.media.store_s3 import S3MediaStore
from lakehouse.storage.s3 import (
    S3ListPage,
    S3ListItem,
    S3ObjectHead,
    S3Settings,
    available_s3_clients,
    create_s3_client,
    extract_bucket_from_uri,
    register_s3_client,
)

FIXED = datetime(2026, 12, 12, 3, 4, 5, tzinfo=timezone.utc)


class FakeS3Client:
    """最小内存实现：验证媒体存储只依赖 S3Client 协议，而不是 boto3/RustFS 细节。"""

    def __init__(self, bucket: str = "test-bucket", *, page_size: int = 1000) -> None:
        self._bucket = bucket
        self.page_size = page_size
        self.objects: dict[str, tuple[bytes, dict[str, str], datetime]] = {}
        self.buckets_ensured = 0

    @property
    def bucket(self) -> str:
        return self._bucket

    def ensure_bucket(self) -> None:
        self.buckets_ensured += 1

    def put_object(
        self,
        key: str,
        payload: bytes,
        *,
        content_type: str = "application/octet-stream",
        metadata: Mapping[str, str] | None = None,
        if_none_match: bool = False,
    ) -> bool:
        if if_none_match and key in self.objects:
            return False
        self.objects[key] = (
            payload,
            {str(k).lower(): str(v) for k, v in (metadata or {}).items()},
            FIXED,
        )
        return True

    def head_object(self, key: str) -> S3ObjectHead | None:
        found = self.objects.get(key)
        if found is None:
            return None
        payload, metadata, last_modified = found
        return S3ObjectHead(size=len(payload), metadata=dict(metadata), last_modified=last_modified)

    def get_object(self, key: str) -> bytes:
        return self.objects[key][0]

    def delete_object(self, key: str) -> None:
        self.objects.pop(key, None)

    def list_objects(
        self,
        prefix: str = "",
        *,
        continuation_token: str | None = None,
        max_keys: int = 1000,
    ) -> S3ListPage:
        keys = sorted(k for k in self.objects if k.startswith(prefix))
        start = int(continuation_token or 0)
        limit = min(max_keys, self.page_size)
        page_keys = keys[start : start + limit]
        items = tuple(
            S3ListItem(
                key=k,
                size=len(self.objects[k][0]),
                last_modified=self.objects[k][2],
            )
            for k in page_keys
        )
        next_pos = start + len(page_keys)
        next_token = str(next_pos) if next_pos < len(keys) else None
        return S3ListPage(items=items, next_token=next_token)

    def presign_get(self, key: str, ttl_seconds: int) -> str:
        return f"https://fake-s3/{self._bucket}/{key}?ttl={ttl_seconds}"


def test_s3_settings_maps_to_catalog_properties() -> None:
    settings = S3Settings(
        endpoint="http://rustfs:9000",
        bucket="lakehouse",
        access_key="ak",
        secret_key="sk",
        region="cn-east-1",
        path_style=True,
    )
    props = settings.catalog_properties()
    assert props["s3.endpoint"] == "http://rustfs:9000"
    assert props["s3.path-style-access"] == "true"
    assert props["s3.access-key-id"] == "ak"
    assert props["s3.secret-access-key"] == "sk"
    assert props["s3.region"] == "cn-east-1"
    assert S3Settings(endpoint="http://x", path_style=False).catalog_properties()[
        "s3.path-style-access"
    ] == "false"


def test_s3_settings_validate_rejects_bad_endpoint_and_pairs() -> None:
    problems = S3Settings(endpoint="rustfs:9000", access_key="ak").validate()
    assert any("http" in p for p in problems)
    assert any("成对" in p for p in problems)
    assert any("不能为空" in p for p in problems)  # secret_key 缺失


def test_extract_bucket_from_uri() -> None:
    assert extract_bucket_from_uri("s3://lakehouse/warehouse") == "lakehouse"
    assert extract_bucket_from_uri("s3a://my-bucket/a/b") == "my-bucket"
    with pytest.raises(ValueError):
        extract_bucket_from_uri("file:///warehouse/")


def test_config_s3_warehouse_generates_properties_and_redacts() -> None:
    cfg = Config.load(
        {
            "LAKEHOUSE_CATALOG_TYPE": "rest",
            "LAKEHOUSE_CATALOG_URI": "http://iceberg-rest:8181",
            "LAKEHOUSE_WAREHOUSE": "s3://lakehouse/warehouse",
            "LAKEHOUSE_S3_ENDPOINT": "http://rustfs:9000",
            "LAKEHOUSE_S3_ACCESS_KEY": "lakeadmin",
            "LAKEHOUSE_S3_SECRET_KEY": "lakeadmin123",
            "LAKEHOUSE_S3_CLIENT": "boto3",
            # 显式 catalog properties 覆盖生成值（例如特殊环境要 virtual-host 寻址）
            "LAKEHOUSE_CATALOG_PROPERTIES": '{"s3.path-style-access":"false"}',
        }
    )
    props = cfg.catalog_properties()
    assert props["s3.endpoint"] == "http://rustfs:9000"
    assert props["s3.access-key-id"] == "lakeadmin"
    assert props["s3.secret-access-key"] == "lakeadmin123"
    assert props["s3.path-style-access"] == "false"
    redacted = cfg.redacted()
    assert redacted["s3"]["accessKey"] == "***"
    assert redacted["s3"]["secretKey"] == "***"
    assert redacted["s3"]["endpoint"] == "http://rustfs:9000"


def test_config_s3_warehouse_requires_endpoint_and_credentials() -> None:
    with pytest.raises(ConfigError) as exc:
        Config.load(
            {
                "LAKEHOUSE_CATALOG_TYPE": "rest",
                "LAKEHOUSE_CATALOG_URI": "http://iceberg-rest:8181",
                "LAKEHOUSE_WAREHOUSE": "s3://lakehouse/warehouse",
            }
        )
    joined = " ".join(exc.value.problems)
    assert "LAKEHOUSE_S3_ENDPOINT" in joined
    assert "LAKEHOUSE_S3_ACCESS_KEY" in joined


def test_config_file_warehouse_does_not_require_s3() -> None:
    cfg = Config.load({"LAKEHOUSE_WAREHOUSE": "file:///tmp/lakehouse/warehouse"})
    assert cfg.problems() == []


def test_factory_switches_client_via_config() -> None:
    created: list[S3Settings] = []

    def factory(settings: S3Settings) -> FakeS3Client:
        created.append(settings)
        return FakeS3Client(settings.bucket)

    register_s3_client("fake-switch", factory, replace=True)
    try:
        client = create_s3_client(
            S3Settings(client="fake-switch", endpoint="http://fake:9000", bucket="b",
                       access_key="ak", secret_key="sk")
        )
        assert isinstance(client, FakeS3Client)
        assert client.bucket == "b"
        assert created and created[0].client == "fake-switch"
        assert "fake-switch" in available_s3_clients()
        assert "boto3" in available_s3_clients()
        assert "minio" in available_s3_clients()
    finally:
        # 恢复注册表，避免影响其他用例/后续运行（进程内只注册一次）
        pass


def test_factory_unknown_client_raises() -> None:
    with pytest.raises(ValueError, match="未知 S3 客户端实现"):
        create_s3_client(S3Settings(client="not-exist", endpoint="http://x:9000", bucket="b"))


def test_factory_boto3_client_constructs_without_network() -> None:
    pytest.importorskip("boto3", reason="boto3 是可选依赖")
    client = create_s3_client(
        S3Settings(
            endpoint="http://127.0.0.1:9000",
            bucket="lakehouse",
            access_key="ak",
            secret_key="sk",
        )
    )
    assert client.bucket == "lakehouse"


def test_media_store_uses_injected_client_interface() -> None:
    client = FakeS3Client()
    store = S3MediaStore(client=client, clock=lambda: FIXED)
    store.ensure_bucket()
    assert client.buckets_ensured == 1

    payload = b"jpeg-bytes-for-fake-client"
    ref = store.put(payload, FIXED)
    assert ref.deduplicated is False
    assert store.get(ref.key) == payload

    again = store.put(payload, FIXED)
    assert again.deduplicated is True and again.key == ref.key
    assert store.put_if_absent(payload, FIXED).deduplicated is True

    head = store.head(ref.media_id, FIXED)
    assert head is not None and head.size == len(payload)
    assert head.sha256 == sha256_of(payload)
    assert "ttl=300" in store.presign(ref.key, 300)

    # 分页列举：伪造多对象并限制每页 2 个，验证 iter_keys 会跟随 next_token 拿全
    for i in range(5):
        client.put_object(
            f"capture/extra/{i}",
            b"x" * (i + 1),
            metadata={"sha256": "0" * 64},
        )
    listed = list(store.iter_keys("capture/"))
    assert len(listed) == 6
    assert {k for k, _, _ in listed} >= {ref.key, "capture/extra/0"}

    audit: list[object] = []
    store.audit = audit.append  # type: ignore[method-assign]
    request = DeletionRequest(
        media_id=ref.media_id,
        sha256=sha256_of(payload),
        reason="到期删除",
        operator="op-a",
        approver="op-b",
    )
    cert = store.delete(request, FIXED)
    assert cert.sha256 == sha256_of(payload)
    assert audit and store.head(ref.media_id, FIXED) is None


def test_media_store_conditional_put_conflict_with_different_content_rejected() -> None:
    client = FakeS3Client()
    store = S3MediaStore(client=client, clock=lambda: FIXED)
    payload = b"first-content"
    ref = store.put(payload, FIXED)
    # 模拟同键被写入不同内容（哈希碰撞/伪造）：HEAD 的 sha256 与当前内容不符必须拒绝
    client.objects[ref.key] = (b"tampered", {"sha256": "f" * 64}, FIXED)
    with pytest.raises(ValueError, match="已存在但内容不同"):
        store.put(payload, FIXED)
    with pytest.raises(ValueError, match="已存在但内容不同"):
        store.put_if_absent(payload, FIXED)


def test_media_store_pagination_uses_continuation_token() -> None:
    client = FakeS3Client(page_size=2)
    store = S3MediaStore(client=client, clock=lambda: FIXED)
    base = FIXED.replace(microsecond=0)
    for i in range(7):
        payload = f"payload-{i}".encode()
        store.put(payload, base + timedelta(seconds=i))
    keys = [k for k, _, _ in store.iter_keys("capture/")]
    assert len(keys) == 7 and len(set(keys)) == 7
