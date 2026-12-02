# Flink 外部变量与 staging 环境配置清单

本文件是代码实际读取的外部变量目录。配套模板：`car-monit-flink/deploy/env/flink-job.staging.example.env`。模板中的域名为示例占位符，必须替换为真实 staging 服务地址；账号密码只能放在部署平台 Secret Manager / GitHub Environment Secrets，不得提交仓库或粘贴到聊天。

## 1. Flink JobManager / TaskManager 必需配置

| 变量 | 必需性 | 示例/默认值 | 用途 |
|---|---|---|---|
| `KAFKA_BOOTSTRAP_SERVERS` | 必需 | `broker:9092` | Kafka bootstrap 地址 |
| `KAFKA_RAW_TOPICS` | 推荐 | `device-raw-data` | Flink 消费 topic，逗号分隔；未设置时回退到 KAFKA_RAW_TOPIC |
| `KAFKA_RAW_TOPIC` | 兼容可选 | `device-raw-data` | 单 topic 兼容入口 |
| `KAFKA_GROUP_ID` | 可选 | `car-monit-flink-trail-v1` | consumer group |
| `KAFKA_DLQ_TOPIC` | 可选 | `trail-invalid-dlq` | 解析/聚合异常 DLQ |
| `KAFKA_CORRECTION_DLQ_TOPIC` | 可选 | `trail-correction-dlq` | UPDATE/DELETE correction DLQ |
| `GAUSSDB_JDBC_URL` | 必需 | `jdbc:postgresql://host:5432/db?currentSchema=jl_data01` | openGauss JDBC URL |
| `GAUSSDB_DRIVER` | 可选 | `org.postgresql.Driver` | JDBC driver |
| `GAUSSDB_USERNAME` | 必需 | 无默认值 | 数据库账号 |
| `GAUSSDB_PASSWORD` | 必需 | 无默认值 | 数据库密码 |
| `REDIS_HOST` | 单机模式必需 | `redis-host` | Redis 单机地址 |
| `REDIS_PORT` | 可选 | `6379` | Redis 端口 |
| `REDIS_DATABASE` | 可选 | `0` | Redis DB；Cluster 必须为 0 |
| `REDIS_PASSWORD` | 按环境 | 空 | Redis 密码 |
| `REDIS_CLUSTER_NODES` | Cluster 模式必需 | `host1:6379,host2:6379` | 设置后启用 Redis Cluster；不能同时依赖非 0 DB |
| `FLINK_CHECKPOINT_URI` | 必需 | durable URI | 共享持久化 checkpoint 路径；不能用容器本地临时目录 |
| `JOB_VERSION` | 可选 | `car-monit-flink-1.0.0` | 作业版本标识 |

注意：Kafka SASL/SSL 认证配置当前没有在 FlinkTrailJob 中实现；如果 staging Kafka 需要 SASL/SSL，不能仅设置常见的 `KAFKA_SECURITY_PROTOCOL` 等变量就认为代码支持。必须先实现并测试对应 Kafka client properties，再部署。

## 2. staging-only 七张业务来源表写入开关

仅用于隔离 staging 数据库，生产环境必须关闭：

| 变量 | 值 |
|---|---|
| `SIMULATOR_SOURCE_TABLE_SINK_ENABLED` | `true` |
| `SIMULATOR_SOURCE_TABLE_SINK_MODE` | `STAGING` |
| `SIMULATOR_SOURCE_TABLE_SINK_ACK` | `I_UNDERSTAND_STAGING_ONLY` |

启用前先执行 `car-monit-flink/deploy/sql/004_iot_simulator_source_write_ledger.sql`，并重启 Flink 作业使 JobManager/TaskManager 读取新环境变量。该 sink 只接收 `sourceSystem=IOTDA_SIMULATOR` 的 INSERT，ServiceAreaCapture 不写入候选表。不得用于生产 IoTDA 数据写入。

## 3. 模拟器进程变量

| 变量 | 必需性 | 默认值 | 说明 |
|---|---|---|---|
| `SIM_VEHICLES` | 可选 | `1000` | 模拟车辆数 |
| `SIM_LOOPS` | 可选 | `1` | 循环次数 |
| `SIM_RUN_ID` | 可选 | 随机 UUID | 本批唯一标识；E2E 建议使用 GitHub run_id |
| `SIM_BASE_TIME` | 可选 | 当前 Instant | 可重放基准时间，必须是 ISO-8601 Instant |
| `SIM_PLATE_PREFIX` | 可选 | `赣K` | 测试车牌前缀；每批应唯一 |
| `KAFKA_BOOTSTRAP_SERVERS` | 必需 | 无 | Kafka broker |
| `KAFKA_RAW_TOPIC` | 可选 | `device-raw-data` | producer 目标 topic |

## 4. GitHub Actions Environment: `flink-staging`

在 GitHub 仓库 Settings → Environments → `flink-staging` 配置。工作流目前实际引用：

**必需 Secrets（默认完整 E2E）**

- `KAFKA_BOOTSTRAP_SERVERS`
- `FLINK_REST_URL`（例如 `http(s)://flink-rest-host:8081`）
- `FLINK_JOB_ID`（已部署且 RUNNING 的 trail job ID）
- `GAUSSDB_HOST`
- `GAUSSDB_DATABASE`
- `GAUSSDB_USERNAME`
- `GAUSSDB_PASSWORD`
- `API_SNAPSHOTFLOW_URL`（完整 snapshotflow 查询 endpoint URL，包含必需查询参数）
- `API_FEERECORDS_URL`（完整 fee records 查询 endpoint URL）
- `API_CAR_TRACK_URL`（完整 car track 查询 endpoint URL）

**可选 Secrets**

- `GAUSSDB_PORT`（默认 `5432`）
- `GAUSSDB_SSLMODE`（默认 `prefer`）
- `KAFKA_RAW_TOPIC`（默认 `device-raw-data`）
- `API_SNAPSHOTFLOW_METHOD`、`API_SNAPSHOTFLOW_BODY`
- `API_FEERECORDS_METHOD`、`API_FEERECORDS_BODY`
- `API_CAR_TRACK_METHOD`、`API_CAR_TRACK_BODY`
- `API_AUTHORIZATION`（例如完整 Authorization header value；按 API 实际认证方式填写）
- `API_LOAD_RATE`（默认每个 endpoint 10 iterations/s）
- `API_LOAD_DURATION`（默认 `2m`）
- `API_QUERY_URL`、`API_QUERY_METHOD`、`API_QUERY_BODY`（旧版单接口兼容模式；不能代替默认要求的三个 endpoint）

工作流将 GitHub secrets 注入 runner，但不会自动配置已运行 Flink JobManager/TaskManager 的 Kafka、Redis、GaussDB 环境。Flink 侧必须单独配置第 1、2 节变量并重启作业。

## 5. 部署与运行顺序

1. 创建隔离 staging Kafka topic：`device-raw-data`、`trail-invalid-dlq`、`trail-correction-dlq`；确保 producer、Flink consumer 有相应 ACL。
2. 在 openGauss 6.0 staging DB 按顺序执行 SQL 001、002、003；如启用七张 staging 来源表写入，再执行 SQL 004。先用实际 DDL 做兼容性验证。
3. 配置 Flink JobManager/TaskManager 第 1 节环境变量，确认 checkpoint URI 对所有节点可写且持久化；按第 2 节仅在隔离 staging 环境开启 sink，然后提交/重启作业。
4. 确认 Flink REST API 返回 Job state `RUNNING`，Kafka lag 持续下降，DLQ 无异常增长，Redis 字典 key 可读取。
5. GitHub Environment 配置上述 secrets，先执行 100～1,000 车辆 canary，再 10,000；只有资源、行数、时延和恢复能力有证据后才逐级放大。
6. 三个 API URL 必须来自实际 API controller 路由和认证契约；当前 workflow/k6 不会自动猜测分页 DTO 或鉴权方式。
7. 分区脚本仅生成 SQL；在 openGauss 6.0 staging 实测后再做生产分区维护。不可直接对生产 p_default 执行 SPLIT。

## 6. 密钥生成（本地执行，输出仅保存到 Secret Manager）

Linux/macOS:
```bash
openssl rand -base64 48
```

PowerShell:
```powershell
$bytes = New-Object byte[] 48
[Security.Cryptography.RandomNumberGenerator]::Fill($bytes)
[Convert]::ToBase64String($bytes)
```

该命令只生成应用自有随机密钥，不会生成 Kafka/DB/API 的有效账号密码，也不能代替云服务端创建用户。不要把生成值提交 Git。

## 7. 当前代码边界

- `CHECKPOINT_INTERVAL_MS`、`FLINK_PARALLELISM` 在文档中曾作为运维建议出现，但当前 FlinkTrailJob 没有读取它们；checkpoint 参数目前是代码常量。不要配置这些变量并误认为已生效。
- 当前代码未读取 Redis TLS、Kafka SASL/SSL、GaussDB SSL client certificate 等额外配置。目标环境需要这些能力时，应先实现并测试。
- Flink job 的 redis、Kafka、GaussDB 连接在 TaskManager 侧建立；仅在 GitHub Environment 添加同名 secrets 不会使它们自动生效。
- 本清单不包含未知生产域名、真实凭据、API controller 认证 token 或外部 IoTDA rule 配置；这些必须由实际环境管理员提供。


## 8. 应用 JAR 运行时依赖

当前 Maven 打包策略将 Flink 核心 API/runtime 作为 `provided`，由 Flink 集群提供；Kafka Connector、RocksDB State Backend、Jedis 与 PostgreSQL JDBC driver 必须随 shaded application JAR 发布。CI 对最终 JAR 检查 `FlinkKafkaConsumer`、`RocksDBStateBackend`、Jedis、PostgreSQL Driver 类存在，并确认 Flink 核心 `ExecutionConfig` 不被重复打包。集群 Flink 版本必须与项目基线 1.13.2 匹配。
