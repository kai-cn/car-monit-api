# car-monit-flink

独立部署的 Flink 轨迹计算服务，不作为 Spring Boot API 运行时依赖。当前兼容基线为 Java 8 / Flink 1.13.2。

## Data flow

IoTDA / simulator -> Kafka unified `device-raw-data` (+ optional legacy `ods-rt-szdn-snapshot-flow` during migration) -> Flink -> (1) `jl_data01.iot_traffic_raw_event` 完整原始 JSON 落地区，(2) `jl_data01.zdata_trail_fitting_version` 不可变版本历史，(3) `jl_data01.zdata_trail_fitting` 最新兼容行，(4) Redis 活跃轨迹快照（TTL 604800 秒）。解析失败、重复身份内容冲突和状态溢出进入 `trail-invalid-dlq`；无法解析的原始消息同时幂等保存到 `iot_traffic_raw_message_quarantine`；旧信封 UPDATE/DELETE 原始消息进入 `trail-correction-dlq`，不会被误当作 INSERT 追加。

Flink 使用 `KAFKA_RAW_TOPICS` 逗号分隔订阅多个 topic（兼容旧 `KAFKA_RAW_TOPIC` 单 topic 配置）。当前 IoTDA 部署说明中的既有 topic 是 `ods-rt-szdn-snapshot-flow`，它只代表旧门架抓拍通道，不等于八类统一流；生产必须将 IoTDA 规则/转发统一到 `device-raw-data`，迁移期可同时订阅旧 topic。

Parser 接受标准事件及旧 IoTDA `{operationType,data}` 信封，通过 `datasource=ZdTrails:<type>` 识别来源。UPDATE/DELETE 暂不做在线 correction/retract；原始消息完整落库后进入 `trail-correction-dlq`，由后续修正/回放任务处理。

## Dictionary enrichment

按 API 工程现有 Redis JSON key 读取 `dev_post`、`gantry_ip`、`station_ip`，每 60 秒检测快照变化并通过 Flink Broadcast State 更新。覆盖 locationDict rawCode、gantryip/bwlocation/gantryid/gantry、stationip/station 等别名；轨迹点补充 standardCode、devCode/devName、经纬度、road/section、direction、pileNo、gantryIpBO/stationIpBO。Redis Cluster 使用 `REDIS_CLUSTER_NODES=host1:6379,host2:6379`，单机使用 REDIS_HOST/PORT。缺失字典不会阻塞原始数据落库，轨迹点标记 `locationFlag=0`。

## Versioning and bounded retry

* Keyed state TTL 30 天；每车最多 10,000 个待拼接/轨迹点事件，按事件时间排序；先全局按 sourceSystem+stateType+eventId 做 7 天 TTL 去重，再按 plateKey 聚合；车牌状态内继续按 pointUuid/eventId 双键兜底去重。指纹排除 receivedtime/load_time 摄取元数据但覆盖业务身份、时间、点位和 payload；重复身份但业务内容不同进入 DLQ。
* 每车牌事件按业务时间排序；只有收到 FeeStationExit 后才启动 60 秒静默窗口，持久化拟合版本前等待该车牌连续 60 秒无新事件。持续有事件时顺延截止时间；新收费站入口或 7 天断链会先尝试收尾旧行程，再切换状态。完整轨迹发布后取消 retry timer；只有出口证据存在但关联仍不完整的状态每 60 秒重试，最多 7 天，避免为所有活跃车牌保留周期定时器。超时后停止 retry，原始事件仍可用于离线修复。
* `trajectory_id` 等于稳定 cid；`version_no` 按每条轨迹实际内容版本递增；`version_uuid` 由 trajectory_id + version_no 确定性生成；记录 `supersedes_version_uuid`、`version_reason`、`content_hash`、`source_watermark`、`job_version`、`dictionary_version`。
* `zdata_trail_version_uuid_registry` 是不分区 UUID registry，保证 version_uuid 全局唯一且每个 trajectory_id/version_no 只能有一版；`zdata_trail_fitting_version` 保存不可变历史；`zdata_trail_fitting` 是当前最新版本兼容表。
* Raw/version/latest JDBC sink 批量上限 500 行，5 秒定时 flush，并在 checkpoint 前 flush；同一版本键内容不同会触发数据库约束失败，不静默覆盖。
* Redis live snapshot 用独立的 liveVersionNo CAS，避免同车新行程 version_no 从 1 重新计数时被旧行程覆盖。

## Build and run

`python3 car-monit-flink/scripts/verify-source-table-contract.py`

`mvn -f car-monit-flink/pom.xml clean verify`

先执行 `deploy/sql/001_iot_traffic_raw_event.sql`、`002_zdata_trail_fitting_version.sql` 和 `003_iot_traffic_raw_message_quarantine.sql`。两份 DDL 的 `p_default` 仅为兜底分区；生产上线前必须按 openGauss 6.0 实际语法建立日/月分区滚动维护，不能让数十亿行长期堆积在单一默认分区。第二份是拟议的 openGauss 6.x 分区 DDL，必须先在目标 minor release 验证 partition/constraint/ON CONFLICT/text[] 行为。使用 `src/main/resources/application-example.env` 配置密钥；必须设置持久化 `FLINK_CHECKPOINT_URI`。Flink 集群须运行 1.13.2，并安装匹配版本的 `flink-connector-kafka_2.11` 和 `flink-statebackend-rocksdb_2.11`。

## Simulator volume

每辆车产生 20 条事件：1 入口、1 出口、8 收费流水、6 门架抓拍、省界称重/省界抓拍/服务区抓拍/收费站抓拍各 1 条。1,000 万辆车约 2 亿条事件。使用 `scripts/generate-load.ps1 -Vehicles 10000000 -PlatePrefix 赣Z`；每次运行默认生成独立 SIM_RUN_ID 和 SIM_BASE_TIME；需断点重放时必须同时传入相同 SIM_RUN_ID 与 SIM_BASE_TIME，请先确认 Kafka 保留空间、GaussDB 分区容量和 Flink checkpoint 容量。数据进入统一 raw landing，并通过 `source_table` 区分逻辑来源。默认不写入七张原始业务来源表；如需在隔离 staging 做物理表 E2E，可显式启用下文的 simulator-only sink。ServiceAreaCapture 仍未映射到物理表，当前只保证完整原始 JSON 进入统一 raw landing。

## Staging physical source-table simulator sink

The opt-in `SimulatorSourceTableSink` writes only Kafka events whose `sourceSystem=IOTDA_SIMULATOR` and `operationType=INSERT` into the seven confirmed physical source tables. It uses a fixed column whitelist, checks actual target catalog types at startup, writes an idempotency ledger in the same transaction, and flushes pending source rows before checkpoint completion. It excludes ServiceAreaCapture until the actual IoTDA table mapping is confirmed.

For an isolated staging database only:

1. Apply `deploy/sql/004_iot_simulator_source_write_ledger.sql` (the GitHub E2E workflow applies it automatically when `verify_source_tables=true`).
2. Set these Flink JobManager/TaskManager environment variables before deploying/restarting the job:

```text
SIMULATOR_SOURCE_TABLE_SINK_ENABLED=true
SIMULATOR_SOURCE_TABLE_SINK_MODE=STAGING
SIMULATOR_SOURCE_TABLE_SINK_ACK=I_UNDERSTAND_STAGING_ONLY
```

The sink is disabled by default and refuses to start without the explicit staging mode/acknowledgement. Never enable it against production. See `docs/flink-staging-e2e-runbook.md` for expected per-table row counts and the optional `verify_source_tables` workflow input.

All JDBC timestamp writes use `Asia/Shanghai` explicitly; local timestamp strings without an offset are interpreted as China Standard Time. This avoids dependence on the Flink container's default timezone.

## Correctness decisions and remaining gates

* `zdata_trail_tracks` 已废弃；只使用 `zdata_trail_fitting`。
* 只有入口和出口证据齐全才写 fitting 表；不伪造 extime。未完成行程留在 raw archive / Redis live state。
* `trailpoints` 是 GaussDB `text[]`，每个数组元素是一条 JSON 字符串。
* `_0` 车牌颜色后缀保留在 plateRaw，默认从 plateKey 去除；颜色是否参与跨来源车辆身份须业务确认。
* ServiceAreaCapture 的候选表是 `ods_cxzt_fwqclls`（字段 `plateno/crosstime`），但数据说明与 Flink Spec 仍标记来源未确认；因此当前保留 `UNMAPPED_SERVICE_AREA_SOURCE`，不把候选表作为已确认映射。
* 当前 fitting DDL 未确认 cid 唯一约束；最新表 UPDATE-then-INSERT 在单作业内按 plateKey 串行，多作业/补算并发仍有竞争风险。
* Flink checkpoint + JDBC/Redis 不是分布式事务。raw sink 在 checkpoint snapshot 前 flush；两个轨迹 sink 各自幂等提交；失败恢复依赖重放。
* 默认 JDBC driver 是 PostgreSQL 兼容驱动。生产必须验证 Huawei GaussDB/openGauss 正式驱动、text[] 绑定、分区 DDL、ON CONFLICT。
* CDC UPDATE/DELETE correction、历史 backfill、生产 IoTDA 来源表的权威写入责任/正式 writer 迁移尚未确认；staging simulator sink 不替代生产 writer。ServiceAreaCapture 候选表映射、CDC UPDATE/DELETE correction、ES CDC 投影、真实集群故障恢复及千万级压测尚未完成。
* Flink 1.13.2/Scala 2.11 已是旧版本，生产应安排 Flink/JDK 升级。

## Validation

在隔离环境创建两张 DDL 并启动 Kafka/Flink/Redis/GaussDB 后，运行 `scripts/verify-pipeline.ps1 -Vehicles 1000`。脚本检查 raw event 数量、8 类逻辑来源覆盖、latest trail、immutable version、UUID registry、trailpoints 和 content_hash。接口压测 `scripts/k6-trail-query.js` 要求真实 `API_QUERY_URL` 和认证头。
