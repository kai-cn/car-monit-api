# car-monit-lakehouse

湖仓基座服务：把 Kafka 原始事件经过**契约校验 → 去重 → PII 保护 → Bronze Iceberg 写入**，做成可运行、可测试、可部署的单一进程。定位是 [统一平台架构](../../docs/unified-platform/README.md) 中 **Archive Consumer** 职责的可执行基线（ADR-006）。

## 1. 服务边界

| 做 | 不做 |
|---|---|
| Kafka 消费、位点恢复（位点存在 Iceberg 快照里） | 在线 OLTP、点查 |
| 契约校验（JSON Schema，fail-closed） | 直连门户/Backend |
| `eventId` 去重、DQ 规则、DLQ | 业务聚合、指标计算 |
| 车牌 HMAC 派生、payload AES-GCM 加密 | 保存车牌明文到湖仓 |
| Bronze append-only 写入、快照审计、对账 | 替代生产 Flink 归档作业（峰值 5 万条/s） |
| 运维 API、Prometheus 指标、健康检查 | 图片/视频二进制入湖（只存 `imageId` + 元数据） |

**默认决策**（不等待签字）：未注册来源一律拒收进 DLQ；车牌只存 `plateToken`；payload 默认加密；Bronze 是 `bronze_start_at` 起的唯一历史权威；`ods_raw_event_archive` 永不作为回填源。

## 2. 快速开始

```bash
# 依赖：Python 3.11+；pyiceberg 0.12（含 Rust core）、pyarrow、fastjsonschema
pip install -e .

# 一键跑完全部验证（约 30 秒，纯离线）
./scripts/verify_all.sh

# 或只看端到端链路
./scripts/run_local_e2e.sh
```

`run_local_e2e.sh` 用本地 SQLite Catalog + 文件仓库 + JSONL 回放，依次跑通：建表 → 生成 12 来源样本 → 首次摄取 → 同位点重放（全部标重复）→ Bronze 对账 → 维护计划 → API 探活。不需要 Kafka / MinIO / Spark。

## 3. 配置

配置全部通过 `LAKEHOUSE_*` 环境变量注入，样例见 [.env.example](.env.example)，`lakehouse config` 可打印脱敏后的有效配置。关键项：

| 变量 | 用途 | 本地默认 / 生产建议 |
|---|---|---|
| `LAKEHOUSE_CATALOG_TYPE` | Catalog 类型 | `sql` / 生产用 `rest` |
| `LAKEHOUSE_CATALOG_URI` | Catalog 地址 | `sqlite:///...` / 生产 REST + PostgreSQL 元数据 |
| `LAKEHOUSE_WAREHOUSE` | 表数据根路径 | `file://...` / 生产 `s3://<bucket>/warehouse`（本地可用 RustFS） |
| `LAKEHOUSE_S3_ENDPOINT` / `REGION` / `PATH_STYLE` | S3 兼容对象存储端点 | 使用 `s3://` warehouse 时必填 endpoint |
| `LAKEHOUSE_S3_ACCESS_KEY` / `SECRET_KEY` | S3 凭据 | 生产由 K8s Secret / KMS 注入 |
| `LAKEHOUSE_S3_CLIENT` | S3 客户端实现 | 默认 `boto3`；可切 `minio` 或注册自定义实现 |
| `LAKEHOUSE_MEDIA_*` | 媒体对象存储（endpoint/bucket/凭据） | 底层复用同一 `S3Client` 抽象 |
| `LAKEHOUSE_KAFKA_BOOTSTRAP` / `TOPIC` / `GROUP` | Kafka 接入 | 生产按实际注入 |
| `LAKEHOUSE_PLATE_HMAC_KEYS` / `ACTIVE_KEY` | 车牌派生密钥 | 支持 key version 与 `hex:`/`base64:`/`raw:` 前缀 |
| `LAKEHOUSE_AES_KEYS` / `ACTIVE_KEY` | payload 加密密钥 | 生产走 K8s Secret / KMS |
| `LAKEHOUSE_PAYLOAD_MODE` | payload 处理 | `gzip`（默认加密） |
| `LAKEHOUSE_FLUSH_ROWS` / `FLUSH_INTERVAL_S` | 批提交阈值 | 单次 poll 超阈值立即提交 |
| `LAKEHOUSE_DLQ_PATH` / `DLQ_TOPIC` | 死信落点 | JSONL 文件 / Kafka topic |
| `LAKEHOUSE_API_TOKEN` | 管理端点令牌 | `X-Internal-Token` 头 |
| `LAKEHOUSE_CONTROL_DSN` | Gold leader fencing 控制库 | 生产必填；连接 `ctl.leader_epoch`，由 Secret 注入 |

### 3.1 对象存储抽象（S3 兼容，可切换客户端）

S3 访问不直接散落在业务代码里，而是收敛到 `lakehouse.storage.s3`：

- `S3Client` 协议：`ensure_bucket` / `put_object(if_none_match)` / `head_object` / `get_object` / `delete_object` / `list_objects` / `presign_get`；
  `head_object` 未命中统一返回 `None`、条件写入冲突统一返回 `False`，把 boto3、minio-py 与 RustFS/OBS/AWS 的错误码/元数据大小写差异挡在实现内部。
- `S3Settings`：与 SDK 无关的连接配置；`catalog_properties()` 生成 PyIceberg 的 `s3.*` 属性（显式 `LAKEHOUSE_CATALOG_PROPERTIES` 可覆盖）。
- `register_s3_client` / `create_s3_client`：按 `LAKEHOUSE_S3_CLIENT` 选择实现；内置 `boto3`（默认，`.[s3]` extra）与 `minio`（可选，`.[s3-minio]` extra）。
  迁移到新对象存储/新 SDK 时，只需实现 `S3Client` 并注册/切换配置，媒体存储、初始化与测试不用改。

当前 WSL/kind 联调使用 **RustFS**（`rustfs/rustfs:latest`，S3 兼容，端点 `http://rustfs:9000`）作为 warehouse 与媒体对象存储；
`lakehouse s3-init` 会幂等创建 `s3://<bucket>/...` 中的 warehouse bucket 与 `LAKEHOUSE_MEDIA_BUCKET`，`bootstrap` 启动时也会自动 ensure，
避免 Iceberg 建表时才因 bucket 不存在失败。

## 4. CLI

```bash
python3 -m lakehouse.cli doctor                    # 启动前自检
python3 -m lakehouse.cli config                    # 打印脱敏配置
python3 -m lakehouse.cli bootstrap                 # 建表或校验表结构（S3 warehouse 会自动 ensure bucket）
python3 -m lakehouse.cli s3-init                   # 幂等创建 warehouse/media bucket（等待对象存储就绪时使用）
python3 -m lakehouse.cli sample --out s.jsonl --per-source 3
python3 -m lakehouse.cli ingest --replay s.jsonl   # 本地回放；生产走 Kafka
python3 -m lakehouse.cli ingest                    # Kafka → Bronze
python3 -m lakehouse.cli reconcile --start ... --end ...
python3 -m lakehouse.cli maintain --plan-compaction
python3 -m lakehouse.cli serve                     # 只跑运维 API
```

`--seek-earliest` 用于演练/补数时忽略快照位点；生产默认**不**使用，否则会重灌历史。

## 5. API

| 方法 | 路径 | 鉴权 | 说明 |
|---|---|---|---|
| GET | `/healthz` | 无 | 进程存活 |
| GET | `/readyz` | 无 | Catalog/表/提交新鲜度 |
| GET | `/metrics` | 无 | Prometheus 指标（41 条） |
| GET | `/v1/status` | 令牌 | 表与快照概览 |
| GET | `/v1/schema` | 令牌 | 当前表结构 |
| GET | `/v1/offsets` | 令牌 | 快照中恢复的位点 |
| GET | `/v1/maintenance/plan` | 令牌 | compaction / expire 计划 |
| POST | `/v1/reconcile` | 令牌 | 触发位点与行数对账 |

管理端点要求 `X-Internal-Token`，缺失返回 401。

## 6. 核心机制

**位点恢复（为什么快照是唯一真相源）**：Kafka `__consumer_offsets` 只能证明"消费到哪"，不能证明"数据进了湖"。服务把 **next offset** 写进 Iceberg 快照的 `snapshot_properties`（键 `lakehouse.kafka.offsets`），与数据一次提交。重启后从表当前快照恢复位点，即使 consumer group 被重置、换组或灾备重建，也不会重灌历史。Bronze compaction 创建维护快照时会继承最近的 Kafka checkpoint 与 batch_id；快照过期只清理旧锚点，当前快照始终保留恢复位点。

**契约校验**：从 `contracts/unified-platform/json-schema/` 加载 12 来源 schema；`sourceSystem`/`sourceEventType` 未注册时 fail-closed 进 DLQ。DLQ 的原始 payload 与 Kafka key 使用同一 PayloadProtector 保护，不记录明文 preview/key；生产环境为 AES-GCM 密文。默认 `fastjsonschema`（约 14µs/条，jsonschema 约 208µs/条），方言不兼容时自动回退；[parity 测试](tests/test_contract_engine_parity.py) 保证两种引擎对同一批事件的 accept/reject 与错误码完全一致。

**JCS / payloadHash**：`jcs.py` 与工具链实现保持一致，[差分测试](tests/test_jcs_parity.py) 覆盖 RFC 8785 向量与随机双精度/嵌套结构。

**PII 默认保护**：`plateRaw` 不落湖仓明文，`plateToken` 由 HMAC-SHA256 派生；payload 用 AES-GCM 加密并带 key version。密钥解析 hex 优先于 base64（64 位 hex 字符串同时是合法 base64，早期实现会误判为 48 字节，已修正并测试覆盖）。

**表名统一**：PyIceberg 的 `table.name()` 可能返回 tuple，`catalog.table_name()` 统一输出 `bronze.bronze_raw_event`。

## 7. 验证与证据

`evidence/` 是 [一键复现脚本](scripts/verify_all.sh) 的实际输出，提交前已全部通过：

| 文件 | 内容 | 结果 |
|---|---|---|
| `pytest.txt` | 服务全量测试 | **156 passed** |
| `gates.txt` | spec_lint + 工具链 58 用例 + 契约漂移检查 | 全 0 错，29 产物一致 |
| `bench.txt` | 2 万条端到端吞吐 | 约 7,000 条/s（本地 SQLite + 磁盘） |
| `e2e.txt` | 本地端到端 + API 探活 | 通过，41 条指标 |

吞吐基线是数量级参考，不是生产压测结论。生产需按架构文档 07 容量模型做 T12 矩阵（对象存储、256MB 文件、每日 compaction）。

## 8. 生产部署注意

- Catalog：本地 `SqlCatalog(SQLite)` 仅用于开发；生产必须 REST Catalog + PostgreSQL 元数据以满足 HA。
- 存储：warehouse 指向 S3 兼容对象存储（本地/演练用 RustFS；生产可换 OBS/S3，仅改 `LAKEHOUSE_S3_*` 与 `LAKEHOUSE_S3_CLIENT`），配置凭据与网络策略。
- `s3://` warehouse 下多实例 ingest 的快照位点会与上一快照取并集合并，避免多副本各写各分区导致位点汇总偏小/重启重放。
- 密钥：AES/HMAC 从 K8s Secret 或 KMS 注入，支持轮转（key version）。
- 归档作业：本服务是基座基线；峰值 5 万条/s 的生产归档仍由 Flink 作业承担，两者写同一张 Iceberg 表、同一套快照位点语义，切换不需改表或下游。
- 保留期、compaction、expire snapshots 周期属于部署输入，按 [PII 矩阵](../../docs/unified-platform/appendix/G-数据保留与PII矩阵.csv) 配置。

部署物见 [deploy/k8s](deploy/k8s)、[Dockerfile](Dockerfile)、[docker-compose.yml](docker-compose.yml)、[deploy/prometheus](deploy/prometheus)。
