"""配置：全部来自环境变量，启动时一次性校验，不合格直接拒绝启动。

设计取舍：
- 不用 pydantic-settings，避免为一个配置类引入额外运行时依赖；
- 校验分环境：`prod` 下加密、令牌、TLS 缺一不可（fail-closed），
  `dev` 下允许缺省但会在日志里持续告警，避免"本地能跑、生产裸奔"。
"""

from __future__ import annotations

import json
import os
from dataclasses import dataclass, field, replace
from typing import Any, Mapping

from .storage.s3 import S3Settings


class ConfigError(RuntimeError):
    """配置不合法。消息里带上全部问题，避免改一个重启一次。"""

    def __init__(self, problems: list[str]) -> None:
        self.problems = problems
        super().__init__("配置不合法：\n  - " + "\n  - ".join(problems))


def _str(env: Mapping[str, str], key: str, default: str = "") -> str:
    return (env.get(key) or default).strip()


def _int(env: Mapping[str, str], key: str, default: int) -> int:
    raw = _str(env, key)
    if not raw:
        return default
    try:
        return int(raw)
    except ValueError as exc:
        raise ConfigError([f"{key}={raw!r} 不是整数"]) from exc


def _float(env: Mapping[str, str], key: str, default: float) -> float:
    raw = _str(env, key)
    if not raw:
        return default
    try:
        return float(raw)
    except ValueError as exc:
        raise ConfigError([f"{key}={raw!r} 不是数字"]) from exc


def _bool(env: Mapping[str, str], key: str, default: bool) -> bool:
    raw = _str(env, key).lower()
    if not raw:
        return default
    if raw in {"1", "true", "yes", "on"}:
        return True
    if raw in {"0", "false", "no", "off"}:
        return False
    raise ConfigError([f"{key}={raw!r} 不是布尔值"])


def _json(env: Mapping[str, str], key: str, default: Any) -> Any:
    raw = _str(env, key)
    if not raw:
        return default
    try:
        return json.loads(raw)
    except json.JSONDecodeError as exc:
        raise ConfigError([f"{key} 不是合法 JSON：{exc}"]) from exc


@dataclass(frozen=True)
class CatalogConfig:
    """Iceberg Catalog。

    `name` 只用于显示（文档里写作 `lake.bronze.bronze_raw_event` 的第一段），
    真正的 identifier 是 `{namespace}.{table}`。
    """

    type: str = "sql"
    name: str = "lake"
    uri: str = "sqlite:////tmp/lakehouse/catalog.db"
    warehouse: str = "file:///tmp/lakehouse/warehouse"
    properties: Mapping[str, str] = field(default_factory=dict)

    @property
    def kind(self) -> str:
        return self.type.lower()


@dataclass(frozen=True)
class KafkaConfig:
    bootstrap: str = "localhost:9092"
    topic: str = "traffic.raw.v1"
    group_id: str = "lakehouse-archive-v1"
    auto_offset_reset: str = "earliest"
    batch_messages: int = 20000
    poll_timeout_s: float = 1.0
    security_protocol: str = "PLAINTEXT"
    sasl_mechanism: str = ""
    sasl_username: str = ""
    sasl_password: str = ""
    extra: Mapping[str, str] = field(default_factory=dict)

    def consumer_options(self) -> dict[str, Any]:
        opts: dict[str, Any] = {
            "bootstrap.servers": self.bootstrap,
            "group.id": self.group_id,
            "enable.auto.commit": False,
            "enable.auto.offset.store": False,
            "auto.offset.reset": self.auto_offset_reset,
            "security.protocol": self.security_protocol,
            "partition.assignment.strategy": "cooperative-sticky",
            "session.timeout.ms": 45000,
            "max.poll.interval.ms": 900000,
            "fetch.max.bytes": 52428800,
            "queued.max.messages.kbytes": 262144,
        }
        if self.sasl_mechanism:
            opts["sasl.mechanism"] = self.sasl_mechanism
        if self.sasl_username:
            opts["sasl.username"] = self.sasl_username
        if self.sasl_password:
            opts["sasl.password"] = self.sasl_password
        opts.update({k: v for k, v in self.extra.items()})
        return opts


@dataclass(frozen=True)
class WriterConfig:
    flush_rows: int = 20000
    flush_interval_s: float = 30.0
    max_retries: int = 5
    retry_backoff_s: float = 1.5
    target_file_size_bytes: int = 268435456


@dataclass(frozen=True)
class DedupeConfig:
    """重复标记窗口。

    Bronze 是 append-only：重复投递照样落一行，只是标 `is_duplicate`。
    判定靠内存缓存（dedupe_key → 首个 ingest_id），启动时从最近 N 天分区回填。
    窗口外的重复不会被标记，但 Silver 仍按 eventId 去重，所以只影响统计口径。
    """

    seed_days: int = 2
    max_entries: int = 2_000_000
    ttl_s: float = 3 * 24 * 3600


@dataclass(frozen=True)
class CryptoConfig:
    """载荷与车牌的落盘保护。

    payload_mode:
      none   明文 JSON（仅 dev/test）
      gzip   gzip 压缩（仅 dev/test，压缩不是加密）
      aesgcm AES-256-GCM，密钥按版本管理，密文自带 key version
    """

    payload_mode: str = "gzip"
    aes_keys: Mapping[str, str] = field(default_factory=dict)
    active_key: str = ""
    plate_keys: Mapping[str, str] = field(default_factory=dict)
    active_plate_key: str = ""

    @property
    def plate_enabled(self) -> bool:
        return bool(self.active_plate_key and self.plate_keys)


@dataclass(frozen=True)
class LimitsConfig:
    max_event_age_days: int = 90
    max_future_skew_s: int = 300


@dataclass(frozen=True)
class ApiConfig:
    host: str = "0.0.0.0"
    port: int = 8080
    token: str = ""
    ready_max_commit_age_s: int = 900


@dataclass(frozen=True)
class ExportConfig:
    """T-17 冷查询导出。默认关闭（enabled=False 时不挂路由）。"""

    enabled: bool = False
    #: OBS 桶名与签名密钥。空密钥时 dev 用内置默认值并告警。
    bucket: str = "lakehouse-exports"
    signing_secret: str = ""
    #: 审批令牌白名单（逗号分隔加载）。非空则所有导出必须带 approvalToken。
    approval_tokens: tuple[str, ...] = ()
    trino_available: bool = True
    #: 任务状态文件（相对 state_dir）。
    state_file: str = "export-tasks.json"
    retention_days: int = 7

    @property
    def approval_set(self) -> frozenset[str]:
        return frozenset(t for t in self.approval_tokens if t)


@dataclass(frozen=True)
class Config:
    env: str = "dev"
    catalog: CatalogConfig = field(default_factory=CatalogConfig)
    kafka: KafkaConfig = field(default_factory=KafkaConfig)
    writer: WriterConfig = field(default_factory=WriterConfig)
    dedupe: DedupeConfig = field(default_factory=DedupeConfig)
    crypto: CryptoConfig = field(default_factory=CryptoConfig)
    limits: LimitsConfig = field(default_factory=LimitsConfig)
    api: ApiConfig = field(default_factory=ApiConfig)
    export: ExportConfig = field(default_factory=ExportConfig)
    #: S3 兼容对象存储（RustFS/MinIO/OBS/S3）；warehouse 为 s3:// 或媒体存储启用时使用。
    #: 通过 LAKEHOUSE_S3_* 配置，并由客户端工厂按 LAKEHOUSE_S3_CLIENT 选择实现。
    s3: S3Settings = field(default_factory=S3Settings)

    namespace: str = "bronze"
    table_name: str = "bronze_raw_event"
    registry_path: str = ""
    contracts_dir: str = ""
    dlq_path: str = ""
    dlq_topic: str = ""
    log_level: str = "INFO"
    log_format: str = "json"
    state_dir: str = "/tmp/lakehouse"

    @property
    def identifier(self) -> str:
        return f"{self.namespace}.{self.table_name}"

    @property
    def fqn(self) -> str:
        return f"{self.catalog.name}.{self.identifier}"

    @property
    def is_prod(self) -> bool:
        return self.env.lower() in {"prod", "production"}

    def catalog_properties(self) -> dict[str, str]:
        """Iceberg FileIO 属性：由 ``LAKEHOUSE_S3_*`` 生成的 s3.* 为默认值，
        显式 ``LAKEHOUSE_CATALOG_PROPERTIES`` 中的同名键优先（允许特殊环境覆盖）。
        """

        props: dict[str, str] = {}
        for key, value in self.s3.catalog_properties().items():
            props[key] = value
        for key, value in self.catalog.properties.items():
            props[str(key)] = str(value)
        return props

    # ------------------------------------------------------------------
    # 加载
    # ------------------------------------------------------------------
    @classmethod
    def load(cls, env: Mapping[str, str] | None = None) -> "Config":
        e = os.environ if env is None else env
        cfg = cls(
            env=_str(e, "LAKEHOUSE_ENV", "dev").lower(),
            catalog=CatalogConfig(
                type=_str(e, "LAKEHOUSE_CATALOG_TYPE", "sql"),
                name=_str(e, "LAKEHOUSE_CATALOG_NAME", "lake"),
                uri=_str(e, "LAKEHOUSE_CATALOG_URI", "sqlite:////tmp/lakehouse/catalog.db"),
                warehouse=_str(e, "LAKEHOUSE_WAREHOUSE", "file:///tmp/lakehouse/warehouse"),
                properties=_json(e, "LAKEHOUSE_CATALOG_PROPERTIES", {}),
            ),
            kafka=KafkaConfig(
                bootstrap=_str(e, "LAKEHOUSE_KAFKA_BOOTSTRAP", "localhost:9092"),
                topic=_str(e, "LAKEHOUSE_KAFKA_TOPIC", "traffic.raw.v1"),
                group_id=_str(e, "LAKEHOUSE_KAFKA_GROUP", "lakehouse-archive-v1"),
                auto_offset_reset=_str(e, "LAKEHOUSE_KAFKA_AUTO_OFFSET_RESET", "earliest"),
                batch_messages=_int(e, "LAKEHOUSE_KAFKA_BATCH", 20000),
                poll_timeout_s=_float(e, "LAKEHOUSE_KAFKA_POLL_TIMEOUT_S", 1.0),
                security_protocol=_str(e, "LAKEHOUSE_KAFKA_SECURITY_PROTOCOL", "PLAINTEXT"),
                sasl_mechanism=_str(e, "LAKEHOUSE_KAFKA_SASL_MECHANISM"),
                sasl_username=_str(e, "LAKEHOUSE_KAFKA_SASL_USERNAME"),
                sasl_password=_str(e, "LAKEHOUSE_KAFKA_SASL_PASSWORD"),
                extra=_json(e, "LAKEHOUSE_KAFKA_EXTRA", {}),
            ),
            writer=WriterConfig(
                flush_rows=_int(e, "LAKEHOUSE_FLUSH_ROWS", 20000),
                flush_interval_s=_float(e, "LAKEHOUSE_FLUSH_INTERVAL_S", 30.0),
                max_retries=_int(e, "LAKEHOUSE_COMMIT_MAX_RETRIES", 5),
                retry_backoff_s=_float(e, "LAKEHOUSE_COMMIT_RETRY_BACKOFF_S", 1.5),
                target_file_size_bytes=_int(
                    e, "LAKEHOUSE_TARGET_FILE_SIZE_BYTES", 268435456
                ),
            ),
            dedupe=DedupeConfig(
                seed_days=_int(e, "LAKEHOUSE_DEDUPE_SEED_DAYS", 2),
                max_entries=_int(e, "LAKEHOUSE_DEDUPE_MAX_ENTRIES", 2_000_000),
                ttl_s=_float(e, "LAKEHOUSE_DEDUPE_TTL_S", 3 * 24 * 3600),
            ),
            crypto=CryptoConfig(
                payload_mode=_str(e, "LAKEHOUSE_PAYLOAD_MODE", "gzip").lower(),
                aes_keys=_json(e, "LAKEHOUSE_AES_KEYS", {}),
                active_key=_str(e, "LAKEHOUSE_AES_ACTIVE_KEY"),
                plate_keys=_json(e, "LAKEHOUSE_PLATE_HMAC_KEYS", {}),
                active_plate_key=_str(e, "LAKEHOUSE_PLATE_HMAC_ACTIVE_KEY"),
            ),
            limits=LimitsConfig(
                max_event_age_days=_int(e, "LAKEHOUSE_MAX_EVENT_AGE_DAYS", 90),
                max_future_skew_s=_int(e, "LAKEHOUSE_MAX_FUTURE_SKEW_S", 300),
            ),
            api=ApiConfig(
                host=_str(e, "LAKEHOUSE_API_HOST", "0.0.0.0"),
                port=_int(e, "LAKEHOUSE_API_PORT", 8080),
                token=_str(e, "LAKEHOUSE_API_TOKEN"),
                ready_max_commit_age_s=_int(e, "LAKEHOUSE_READY_MAX_COMMIT_AGE_S", 900),
            ),
            export=ExportConfig(
                enabled=_bool(e, "LAKEHOUSE_EXPORT_ENABLED", False),
                bucket=_str(e, "LAKEHOUSE_EXPORT_BUCKET", "lakehouse-exports"),
                signing_secret=_str(e, "LAKEHOUSE_EXPORT_SIGNING_SECRET"),
                approval_tokens=tuple(
                    t.strip()
                    for t in _str(e, "LAKEHOUSE_EXPORT_APPROVAL_TOKENS").split(",")
                    if t.strip()
                ),
                trino_available=_bool(e, "LAKEHOUSE_TRINO_AVAILABLE", True),
                state_file=_str(e, "LAKEHOUSE_EXPORT_STATE_FILE", "export-tasks.json"),
                retention_days=_int(e, "LAKEHOUSE_EXPORT_RETENTION_DAYS", 7),
            ),
            s3=S3Settings(
                client=_str(e, "LAKEHOUSE_S3_CLIENT", "boto3").lower(),
                endpoint=_str(e, "LAKEHOUSE_S3_ENDPOINT"),
                access_key=_str(e, "LAKEHOUSE_S3_ACCESS_KEY"),
                secret_key=_str(e, "LAKEHOUSE_S3_SECRET_KEY"),
                region=_str(e, "LAKEHOUSE_S3_REGION", "us-east-1"),
                path_style=_bool(e, "LAKEHOUSE_S3_PATH_STYLE", True),
                connect_timeout_s=_float(e, "LAKEHOUSE_S3_CONNECT_TIMEOUT_S", 3.0),
                read_timeout_s=_float(e, "LAKEHOUSE_S3_READ_TIMEOUT_S", 30.0),
                max_pool_connections=_int(e, "LAKEHOUSE_S3_MAX_POOL_CONNECTIONS", 64),
                max_attempts=_int(e, "LAKEHOUSE_S3_MAX_ATTEMPTS", 3),
            ),
            namespace=_str(e, "LAKEHOUSE_NAMESPACE", "bronze"),
            table_name=_str(e, "LAKEHOUSE_TABLE", "bronze_raw_event"),
            registry_path=_str(e, "LAKEHOUSE_REGISTRY_PATH"),
            contracts_dir=_str(e, "LAKEHOUSE_CONTRACTS_DIR"),
            dlq_path=_str(e, "LAKEHOUSE_DLQ_PATH"),
            dlq_topic=_str(e, "LAKEHOUSE_DLQ_TOPIC"),
            log_level=_str(e, "LAKEHOUSE_LOG_LEVEL", "INFO").upper(),
            log_format=_str(e, "LAKEHOUSE_LOG_FORMAT", "json").lower(),
            state_dir=_str(e, "LAKEHOUSE_STATE_DIR", "/tmp/lakehouse"),
        )
        problems = cfg.problems()
        if problems:
            raise ConfigError(problems)
        return cfg

    # ------------------------------------------------------------------
    # 校验
    # ------------------------------------------------------------------
    def problems(self) -> list[str]:
        p: list[str] = []
        if self.catalog.kind not in {"sql", "rest", "hive", "glue", "in-memory"}:
            p.append(f"LAKEHOUSE_CATALOG_TYPE={self.catalog.type!r} 不支持")
        if self.catalog.kind != "in-memory" and not self.catalog.uri:
            p.append("LAKEHOUSE_CATALOG_URI 不能为空")
        if self.catalog.kind != "in-memory" and not self.catalog.warehouse:
            p.append("LAKEHOUSE_WAREHOUSE 不能为空")

        if self.catalog.warehouse.startswith(("s3://", "s3a://", "s3n://")):
            # S3 warehouse 必须能组装出可用的 S3 客户端；否则启动成功但建表/写入时才失败。
            if not self.s3.endpoint:
                p.append("LAKEHOUSE_WAREHOUSE 使用 S3 时必须配置 LAKEHOUSE_S3_ENDPOINT")
            if not self.s3.access_key or not self.s3.secret_key:
                p.append(
                    "LAKEHOUSE_WAREHOUSE 使用 S3 时必须配置 LAKEHOUSE_S3_ACCESS_KEY 与 "
                    "LAKEHOUSE_S3_SECRET_KEY"
                )
        elif bool(self.s3.access_key) != bool(self.s3.secret_key):
            p.append("LAKEHOUSE_S3_ACCESS_KEY 与 LAKEHOUSE_S3_SECRET_KEY 必须成对配置")
        if self.s3.endpoint and not self.s3.endpoint.startswith(("http://", "https://")):
            p.append("LAKEHOUSE_S3_ENDPOINT 必须以 http:// 或 https:// 开头")
        if not self.s3.client:
            p.append("LAKEHOUSE_S3_CLIENT 不能为空")

        if self.kafka.auto_offset_reset not in {"earliest", "latest", "error"}:
            p.append("LAKEHOUSE_KAFKA_AUTO_OFFSET_RESET 只能是 earliest/latest/error")
        if self.kafka.batch_messages <= 0:
            p.append("LAKEHOUSE_KAFKA_BATCH 必须 > 0")
        if self.writer.flush_rows <= 0:
            p.append("LAKEHOUSE_FLUSH_ROWS 必须 > 0")
        if self.writer.flush_interval_s <= 0:
            p.append("LAKEHOUSE_FLUSH_INTERVAL_S 必须 > 0")
        if self.dedupe.seed_days < 0:
            p.append("LAKEHOUSE_DEDUPE_SEED_DAYS 不能为负")

        mode = self.crypto.payload_mode
        if mode not in {"none", "gzip", "aesgcm"}:
            p.append("LAKEHOUSE_PAYLOAD_MODE 只能是 none/gzip/aesgcm")
        if mode == "aesgcm":
            if not self.crypto.aes_keys:
                p.append("payload_mode=aesgcm 时必须提供 LAKEHOUSE_AES_KEYS")
            if not self.crypto.active_key:
                p.append("payload_mode=aesgcm 时必须提供 LAKEHOUSE_AES_ACTIVE_KEY")
            elif self.crypto.aes_keys and self.crypto.active_key not in self.crypto.aes_keys:
                p.append(
                    f"LAKEHOUSE_AES_ACTIVE_KEY={self.crypto.active_key!r} 不在 LAKEHOUSE_AES_KEYS 里"
                )
        if self.crypto.active_plate_key and self.crypto.plate_keys:
            if self.crypto.active_plate_key not in self.crypto.plate_keys:
                p.append(
                    f"LAKEHOUSE_PLATE_HMAC_ACTIVE_KEY={self.crypto.active_plate_key!r} 不在密钥表里"
                )
        if bool(self.crypto.plate_keys) != bool(self.crypto.active_plate_key):
            p.append("LAKEHOUSE_PLATE_HMAC_KEYS 与 LAKEHOUSE_PLATE_HMAC_ACTIVE_KEY 必须同时提供")

        if self.limits.max_event_age_days <= 0:
            p.append("LAKEHOUSE_MAX_EVENT_AGE_DAYS 必须 > 0")
        if self.limits.max_future_skew_s < 0:
            p.append("LAKEHOUSE_MAX_FUTURE_SKEW_S 不能为负")

        if self.export.enabled:
            if not self.export.bucket:
                p.append("导出启用时 LAKEHOUSE_EXPORT_BUCKET 不能为空")
            if self.export.retention_days <= 0:
                p.append("LAKEHOUSE_EXPORT_RETENTION_DAYS 必须 > 0")
            if self.is_prod and not self.export.signing_secret:
                p.append("生产环境启用导出必须配置 LAKEHOUSE_EXPORT_SIGNING_SECRET")
            if self.is_prod and not self.export.approval_tokens:
                p.append("生产环境启用导出必须配置 LAKEHOUSE_EXPORT_APPROVAL_TOKENS")

        if self.is_prod:
            if not self.dlq_topic:
                p.append("生产环境必须配置 LAKEHOUSE_DLQ_TOPIC；本地文件/仅日志不能作为生产死信权威存储")
            if self.crypto.payload_mode != "aesgcm":
                p.append("生产环境 LAKEHOUSE_PAYLOAD_MODE 必须为 aesgcm")
            if not self.crypto.plate_enabled:
                p.append("生产环境必须配置车牌 HMAC 密钥（plate token 是湖仓唯一车牌标识）")
            if len(self.api.token) < 32:
                p.append("生产环境 LAKEHOUSE_API_TOKEN 至少 32 字符")
            if self.kafka.security_protocol.upper() == "PLAINTEXT":
                p.append("生产环境 Kafka 不允许 PLAINTEXT，需 SSL 或 SASL_SSL")
            if self.catalog.kind == "sql" and self.catalog.uri.startswith("sqlite"):
                p.append("生产环境不能用 sqlite 作为 Iceberg Catalog")
        return p

    def with_overrides(self, **kwargs: Any) -> "Config":
        return replace(self, **kwargs)

    def redacted(self) -> dict[str, Any]:
        """可安全打印的配置快照。"""

        def mask(v: str) -> str:
            return "***" if v else ""

        return {
            "env": self.env,
            "catalog": {
                "type": self.catalog.kind,
                "name": self.catalog.name,
                "uri": self.catalog.uri,
                "warehouse": self.catalog.warehouse,
                "properties": sorted(self.catalog.properties),
            },
            "s3": {
                "client": self.s3.client,
                "endpoint": self.s3.endpoint,
                "region": self.s3.region,
                "pathStyle": self.s3.path_style,
                "accessKey": mask(self.s3.access_key),
                "secretKey": mask(self.s3.secret_key),
            },
            "kafka": {
                "bootstrap": self.kafka.bootstrap,
                "topic": self.kafka.topic,
                "group_id": self.kafka.group_id,
                "auto_offset_reset": self.kafka.auto_offset_reset,
                "batch_messages": self.kafka.batch_messages,
                "security_protocol": self.kafka.security_protocol,
                "sasl_username": self.kafka.sasl_username,
                "sasl_password": mask(self.kafka.sasl_password),
            },
            "writer": {
                "flush_rows": self.writer.flush_rows,
                "flush_interval_s": self.writer.flush_interval_s,
                "max_retries": self.writer.max_retries,
            },
            "crypto": {
                "payload_mode": self.crypto.payload_mode,
                "aes_key_versions": sorted(self.crypto.aes_keys),
                "active_key": self.crypto.active_key,
                "plate_key_versions": sorted(self.crypto.plate_keys),
                "active_plate_key": self.crypto.active_plate_key,
            },
            "limits": {
                "max_event_age_days": self.limits.max_event_age_days,
                "max_future_skew_s": self.limits.max_future_skew_s,
            },
            "api": {"host": self.api.host, "port": self.api.port, "token": mask(self.api.token)},
            "export": {
                "enabled": self.export.enabled,
                "bucket": self.export.bucket,
                "signingSecret": mask(self.export.signing_secret),
                "approvalTokenCount": len(self.export.approval_tokens),
                "trinoAvailable": self.export.trino_available,
                "retentionDays": self.export.retention_days,
            },
            "table": self.fqn,
            "dlq": self.dlq_path or self.dlq_topic or "(未配置)",
            "state_dir": self.state_dir,
        }
