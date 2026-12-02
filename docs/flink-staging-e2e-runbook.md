# Flink Staging E2E Runbook

本手册用于在真实 Kafka / Flink / Redis / openGauss 环境执行 `.github/workflows/flink-e2e.yml`。GitHub Actions 的 `mvn clean verify` 只是构建与单测，不等同于本手册的实机验收。

## 1. 数据库准备

使用 openGauss 6.0 目标实例执行以下 SQL：

1. `car-monit-flink/deploy/sql/001_iot_traffic_raw_event.sql`
2. `car-monit-flink/deploy/sql/002_zdata_trail_fitting_version.sql`
3. `car-monit-flink/deploy/sql/003_iot_traffic_raw_message_quarantine.sql`

当前 raw/version 表的 `p_default` 只是兜底分区。生产环境必须在压测前建立日/月分区滚动维护；不能把数亿/数十亿行长期堆在默认分区。

## 2. Flink 集群进程环境

Flink JobManager/提交端在构建 JobGraph 时需要以下环境变量；Sink open 时也需要可达的 Kafka、Redis 和 GaussDB：

- Kafka：`KAFKA_BOOTSTRAP_SERVERS`、`KAFKA_RAW_TOPICS=device-raw-data`。迁移期可配置 `device-raw-data,ods-rt-szdn-snapshot-flow`；旧 topic 仅是旧门架抓拍通道，不代表八类统一数据流。
- Kafka 可选：`KAFKA_GROUP_ID`、`KAFKA_DLQ_TOPIC`、`KAFKA_CORRECTION_DLQ_TOPIC`。
- GaussDB：`GAUSSDB_JDBC_URL`、`GAUSSDB_USERNAME`、`GAUSSDB_PASSWORD`、`GAUSSDB_DRIVER=org.postgresql.Driver`。URL 示例：`jdbc:postgresql://db-host:5432/database?currentSchema=jl_data01`。
- Redis：`REDIS_HOST`、`REDIS_PORT`、`REDIS_PASSWORD`、`REDIS_DATABASE`；Redis Cluster 使用 `REDIS_CLUSTER_NODES=host1:6379,host2:6379`。
- 作业：`CHECKPOINT_INTERVAL_MS`、`FLINK_PARALLELISM`，并确认 checkpoint storage 对 JobManager/TaskManager 可访问。

不要把真实密码提交到仓库或粘贴到聊天中；在部署平台的环境变量/密钥管理中配置。

## 3. GitHub Environment secrets

为仓库创建/配置 GitHub Environment：`flink-staging`，至少设置：

- `FLINK_REST_URL`
- `FLINK_JOB_ID`（已运行的 Flink trail job）
- `KAFKA_BOOTSTRAP_SERVERS`
- `GAUSSDB_HOST`
- `GAUSSDB_PORT`
- `GAUSSDB_DATABASE`
- `GAUSSDB_USERNAME`
- `GAUSSDB_PASSWORD`
- 可选：`GAUSSDB_SSLMODE`、`KAFKA_RAW_TOPIC`

Flink 作业自身的 Redis/Kafka/GaussDB 环境变量仍须在 Flink 集群侧配置；GitHub Environment secrets 不会自动注入已运行的 TaskManager。

## 4. 运行端到端验收

在 GitHub Actions 手动运行 **Flink end-to-end verification**：

- `vehicles`：先用 100～1,000，确认稳定后再扩大
- `wait_seconds`：默认 180 秒；如果 GaussDB 批量 flush 或 checkpoint 较慢，可适当提高

每辆模拟车会产生 20 条消息：FeeStationEnter 1、FeeStationExit 1、FeeRecord 8、GantryCapture 6，以及 BorderWeighingCapture、ProvCapture、ServiceAreaCapture、StationCapture 各 1 条。

验收脚本检查：

- raw landing 至少 20 条/车；
- 8 类 source_type 全部出现；
- 7 类已确认物理来源表标签全部出现；
- ServiceAreaCapture 被显式标记为 `UNMAPPED_SERVICE_AREA_SOURCE`，不把候选表当成已确认映射；
- latest fitting、immutable version、UUID registry join 至少每车 1 条；
- trailpoints 至少 3 个点、trailtype=1、入口时间不晚于出口时间；
- 本批没有 parse quarantine。

## 5. 可选 API k6 压测

可以配置以下任一模式：

- 单接口：`API_QUERY_URL`，可选 `API_QUERY_METHOD`、`API_QUERY_BODY`；
- 三接口：`API_SNAPSHOTFLOW_URL`、`API_FEERECORDS_URL`、`API_CAR_TRACK_URL`，可分别设置对应的 `*_METHOD` 和 `*_BODY`。

另可配置 `API_AUTHORIZATION`、`API_LOAD_RATE`（默认每接口 10 req/s）、`API_LOAD_DURATION`（默认 2m）。三接口 URL 必须使用真实接口路径和合法查询参数；脚本不会猜测 DTO 或认证方式。默认阈值：失败率低于 1%，p95 小于 1.5 秒。

## 6. 当前验收边界

以下项目**不由当前 E2E 自动证明**：

1. 七张已确认来源业务流水表是否已写入。当前 Flink 只把原始事件写入统一 raw landing；需确认现有 IoTDA consumer/CDC 是否继续写业务表，或另建逐表 JDBC sink。
2. ServiceAreaCapture 与 `ods_cxzt_fwqclls` 的真实 IoTDA payload 映射。原始数据说明和 Flink Spec 将来源表标为 `/`；该表目前只是候选。
3. UPDATE/DELETE 的轨迹 correction/retract。当前会归档并路由 `trail-correction-dlq`，不会误作 INSERT，但尚未自动撤销/重算历史轨迹。
4. ES 索引投影与 GaussDB 的端到端一致性。
5. 千万级数据实际吞吐、延迟、资源占用与故障恢复基线。脚本可生成 1,000 万车/约 2 亿事件，但未执行不代表已通过。

## 7. 常见失败定位

- raw=0：检查 Flink 实际订阅 topic、consumer group、Kafka ACL 和 IoTDA 是否把事件转发到统一 topic。
- source_types 少于 8：检查 simulator 运行参数、topic 路由和 parser DLQ。
- fitting/version 少于 vehicles：检查 FeeStationEnter/Exit 字段、车牌归一化、事件时间、Redis/字典依赖、GaussDB sink 错误日志。
- quarantine > 0：查看 `iot_traffic_raw_message_quarantine` 的 raw_payload，修复真实 payload 字段映射后重放。
- correction DLQ 增长：检查上游是否产生 UPDATE/DELETE；需要运行 correction/replay 流程，不能直接当作新增轨迹点。
