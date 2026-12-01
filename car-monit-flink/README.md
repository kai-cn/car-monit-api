# car-monit-flink

独立部署的 Flink 轨迹计算服务，不作为 Spring Boot API 运行时依赖。Java 8 / Flink 1.13.2 是当前 API 兼容基线。

## Data flow

IoTDA / simulator -> Kafka `device-raw-data` -> Flink -> (1) `jl_data01.iot_traffic_raw_event` 完整原始 JSON 落地区，(2) `jl_data01.zdata_trail_fitting` 出入口拟合轨迹，(3) Redis 活跃轨迹快照（TTL 604800 秒）。解析失败和状态溢出进入 `trail-invalid-dlq`。

Parser 接受标准事件及旧 IoTDA `{operationType,data}` 信封，通过 `datasource=ZdTrails:<type>` 识别来源。UPDATE/DELETE 仍不作为 append-only 点处理，必须进入后续 correction/retract 实现。

## Dictionary enrichment

已按 API 工程现有 Redis 实现读取 Fastjson JSON key：`dev_post`、`gantry_ip`、`station_ip`，每 60 秒检测快照变化并通过 Flink Broadcast State 更新。覆盖 locationDict rawCode、gantryip/bwlocation/gantryid/gantry、stationip/station 等别名；轨迹点补充 standardCode、devCode/devName、经纬度、road/section、direction、pileNo、gantryIpBO/stationIpBO。Redis Cluster 使用 `REDIS_CLUSTER_NODES=host1:6379,host2:6379`，单机使用 REDIS_HOST/PORT。缺失字典不会阻塞原始数据落库，点标记 `locationFlag=0`。

## Build and run

`mvn -f car-monit-flink/pom.xml clean verify`

使用 `src/main/resources/application-example.env` 配置环境变量及密钥，必须设置持久化 `FLINK_CHECKPOINT_URI`。Flink 集群必须运行 1.13.2，并将匹配版本的 `flink-connector-kafka_2.11` 和 `flink-statebackend-rocksdb_2.11` 安装到集群 lib（它们在 job POM 中为 provided）。

## Simulator volume

每辆车产生 20 条事件：1 入口、1 出口、8 收费流水、6 门架抓拍、省界称重/省界抓拍/服务区抓拍/收费站抓拍各 1 条。1,000 万辆车约 2 亿条事件；每个稀疏来源至少 1,000 万条。使用 `scripts/generate-load.ps1 -Vehicles 10000000 -PlatePrefix 赣Z`，请先确认 Kafka 保留空间、GaussDB 分区容量和 Flink checkpoint 容量。数据进入统一 raw landing，并通过 `source_table` 区分逻辑来源；不会自动写入七张既有业务表。

## Correctness decisions

* `zdata_trail_tracks` 已废弃；不向该表写入。
* 只有具备入口和出口证据才写 `zdata_trail_fitting`。不伪造 extime；未完成行程保留在 raw archive / Redis live state。
* `trailpoints` 是 GaussDB `text[]`，每个数组元素是一条 JSON 字符串。
* `_0` 车牌颜色后缀保留在 plateRaw，默认从 plateKey 去除；颜色是否参与跨来源身份须业务确认。
* ServiceAreaCapture 没有提供真实来源表和字段结构，当前模拟器/归档以未映射标签标识。
* 当前 fitting DDL 未声明 cid 唯一约束。JDBC 使用确定性 cid + UPDATE-then-INSERT；同一作业内按 plateKey 串行，但多作业/补算并发仍可能竞争。
* Flink checkpoint + JDBC/Redis 不是端到端 exactly-once。raw sink 在 checkpoint snapshot 前 flush，DB 使用幂等键/确定性 cid，Redis 使用版本比较。
* 默认 JDBC driver 是 PostgreSQL 兼容驱动。生产必须验证 Huawei GaussDB/openGauss 正式驱动、text[] 绑定、分区 DDL、ON CONFLICT 行为。
* 当前 keyed state 保留 7 天，最大 10,000 点/车；完整有界 pending retry queue、CDC UPDATE/DELETE 修正、历史 backfill 尚未实现。60 秒 timer 只周期性发布活跃状态。
* Flink 1.13.2/Scala 2.11 已是旧版本，生产应安排 Flink/JDK 升级。

## Validation

在 Kafka/Flink/Redis/GaussDB 隔离环境启动作业后，运行 `scripts/verify-pipeline.ps1 -Vehicles 1000`。脚本检查原始事件数、8 类逻辑来源覆盖、拟合轨迹数及 trailpoints 非空。接口压测脚本 `scripts/k6-trail-query.js` 要求传入真实 `API_QUERY_URL` 和认证头。

生产上线前必须完成：逐表 payload -> 原始业务表写入责任确认、真实驱动和 DDL 实测、DLQ/补算、checkpoint 故障恢复、全量对账及逐级压测。
