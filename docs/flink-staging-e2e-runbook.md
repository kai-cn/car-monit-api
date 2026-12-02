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


## 8. openGauss 6.0 月分区初始化与滚动维护

当前 `001` raw landing 和 `002` immutable version DDL 均只创建了 `p_default`。持续写入前，应先把默认分区切分为历史兜底分区和按月分区；之后每月把刚结束月份从 `p_default` 切出。分区键分别是 raw 表的 `event_day date` 和版本表的 `extime timestamp(6)`。

仓库提供 SQL 生成器：

```powershell
# 首次初始化：历史数据留在 p_before_YYYYMM，并预建未来 12 个月分区
pwsh -File car-monit-flink/scripts/New-OpenGaussPartitionSql.ps1 -Mode Bootstrap -MonthsAhead 12

# 后续每月执行一次：在预建窗口末端追加一个月（默认窗口 12 个月）
pwsh -File car-monit-flink/scripts/New-OpenGaussPartitionSql.ps1 -Mode Extend -MonthsAhead 12
```

脚本只生成 SQL，不连接数据库、不自动执行。生成后必须人工检查目标分区是否已存在、当前是否仍有 `p_default`、分区边界是否符合数据库本地日期，并在维护窗口通过 openGauss 6.0 的 `gsql/psql` 客户端执行。**Bootstrap 只执行一次**；不要在 Bootstrap 执行的同一个自然月运行 Extend。Extend 从下一个自然月开始每月执行一次，默认在“下一个月初 + MonthsAhead 月”处切分，向预建窗口末端追加一个月。例如 2026-12 执行 Bootstrap 预建 2027-01 至 2027-12 后，第一次 Extend 应在 2027-01 执行，生成 2028-01 分区；2027-02 再执行则生成 2028-02 分区。若错过多个维护周期，应先核对 `p_default` 的当前下界，再调整 `MonthsAhead`，不可盲目重复执行；已存在同名分区或边界不在 `p_default` 范围内时 SQL 会失败。

切分 `p_default` 会重新分布其中的数据，可能产生显著 I/O、锁等待和 WAL；若默认分区已有大量历史行，先评估维护窗口、磁盘/WAL 空间和备份恢复方案。执行后用客户端的 `\\d+ jl_data01.iot_traffic_raw_event` 与 `\\d+ jl_data01.zdata_trail_fitting_version` 检查分区列表，并抽样确认跨月边界数据仍可查询。保留历史 catch-up 分区，不要直接 DROP；历史归档/清理策略需另行审批。

该生成器依据 openGauss 6.0 的 `ALTER TABLE ... SPLIT PARTITION ... AT (...) INTO (...)` 语法生成命令；仍须在目标 6.0.x 小版本、实际表空间/索引配置上先做 staging 演练。参考：[openGauss 6.0 ALTER TABLE PARTITION](https://docs.opengauss.org/en/docs/6.0.0/docs/SQLReference/alter-table-partition.html)。


## 9. Staging-only physical source-table simulator sink

The Kafka simulator publishes canonical envelopes. By default, the Flink job writes only the unified raw landing table and the trajectory outputs; it does **not** populate the seven original business source tables. To test the physical source-table side independently, the repository now includes an explicitly guarded simulator-only JDBC sink.

### Enable only in an isolated staging database

1. Apply `car-monit-flink/deploy/sql/004_iot_simulator_source_write_ledger.sql` to the isolated staging database. The ledger primary key is `(source_system,state_type,event_id)`; it makes replay idempotent for source tables that do not declare unique constraints.
2. Set the following environment variables on the Flink JobManager/TaskManager **before starting or redeploying the job**:

```text
SIMULATOR_SOURCE_TABLE_SINK_ENABLED=true
SIMULATOR_SOURCE_TABLE_SINK_MODE=STAGING
SIMULATOR_SOURCE_TABLE_SINK_ACK=I_UNDERSTAND_STAGING_ONLY
```

3. Keep this disabled in production. The job refuses to start this sink unless both the staging mode and explicit acknowledgement match. It also filters strictly to `sourceSystem=IOTDA_SIMULATOR` and `operationType=INSERT`; production IoTDA events are never written by this sink.
4. The sink maps only the seven confirmed source event families. `ServiceAreaCapture` remains excluded until its actual IoTDA-to-table mapping is verified. The candidate `ods_cxzt_fwqclls` is not silently treated as authoritative.
5. It reads actual table column types from `DatabaseMetaData`, uses a fixed per-event column whitelist, rejects missing required fields, and commits the source-table insert and idempotency ledger in the same transaction. Pending batches are flushed before checkpoint completion. A catalog mismatch fails the job instead of guessing a column mapping.

### Reconcile source-table counts

For a run with `N` vehicles, expected minimum source rows are:

| Physical source table | Expected rows |
|---|---:|
| `ods_rt_szdn_snapshot_flow_addcode` (GantryCapture) | `6 × N` |
| `ods_szdn_province_border_vehicle_weight_newstructure` | `1 × N` |
| `ods_rt_szdn_snapshot_flow_provcapture_addcode` | `1 × N` |
| `ods_rt_szdn_snapshot_flow_stationcapture_addcode` | `1 × N` |
| `ods_lwzxsfsj_fee_records_01` | `8 × N` |
| `ods_lwzxsfsj_fee_station_enter_01` | `1 × N` |
| `ods_lwzxsfsj_fee_station_exit_01` | `1 × N` |

The optional workflow input `verify_source_tables=true` enables the physical table reconciliation step. This is separate from the unified raw-event count; passing one does not imply the other passed. The sink is intended for isolated staging data only, not as a replacement for the upstream IoTDA/business ingestion owner.


## 10. JDBC timestamp timezone convention

The business tables use `timestamp(6)` without a timezone, while IoTDA events may arrive as UTC instants (`Z`), explicit offsets (`+08:00`) or local date-time strings. The Flink sinks now normalize these values using `Asia/Shanghai` and bind JDBC timestamps with an explicit Shanghai `Calendar`; do not depend on the host/container default timezone. Local timestamps without an offset are interpreted as China Standard Time. This applies to raw landing, latest fitting rows, immutable versions and the staging physical-source sink.

Before production rollout, validate one known event whose payload contains `2026-12-02T10:00:00+08:00` and confirm the corresponding openGauss `timestamp` column reads `2026-12-02 10:00:00`, while the raw event-day partition is `2026-12-02`. Also test a UTC `Z` value and a local timestamp without offset to ensure all three encodings resolve to the same instant.

The GitHub Actions E2E workflow now automatically applies DDL 004 when `verify_source_tables=true`, using the `flink-staging` environment's GaussDB secrets. For manual/local runs, apply the same SQL file yourself before enabling the Flink job.

## 11. Large-scale E2E runs

The manual E2E workflow accepts numeric `vehicles`, `wait_seconds` and `timeout_minutes` inputs. A run with 10,000,000 vehicles emits about 200,000,000 Kafka events; expected physical staging source-table rows are 190,000,000 (ServiceAreaCapture is excluded pending mapping confirmation). For this scale, use an isolated staging database with adequate disk/WAL/partition capacity, pre-provision Kafka retention and Flink checkpoint storage, set `timeout_minutes=360`, and increase `wait_seconds` based on measured throughput. Start with 1,000 and 10,000 vehicle canaries and verify row reconciliation before attempting 10 million. This workflow does not claim that a 10-million-vehicle run has been executed.


## 12. E2E 验收门槛（当前 workflow 默认值）

`flink-e2e.yml` 当前默认 `verify_source_tables=true`，并默认 `require_api_load_test=true`。因此一次默认 E2E 必须启用 staging-only simulator physical source sink 并核对七张来源表，同时必须配置三个独立查询端点：`API_SNAPSHOTFLOW_URL`、`API_FEERECORDS_URL`、`API_CAR_TRACK_URL`。缺少任一端点会在 k6 前失败；不得用 `API_QUERY_URL` 单接口模式代替三个接口的完整验收。只有显式把 `require_api_load_test=false` 才允许跳过三接口压测，此类 run 不得标记为完整性能验收。

k6 还会校验 checks 成功率大于 99%、HTTP 失败率低于 1%、p95 小于 1.5 秒。应根据实际 API SLA 调整阈值，但调整必须记录依据，不能为通过测试而放宽。
