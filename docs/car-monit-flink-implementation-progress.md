# Flink 实施进度与生产验证记录

- Repository: `kai-cn/car-monit-api`
- Branch: `iot-flink-gpt`
- 当前阶段：独立 Flink 工程和自动化测试代码已提交；最新增强提交的 CI 需复核；真实环境联调仍未完成。
- 首轮 GitHub Actions：run 46648514840，Maven BUILD SUCCESS，4 个测试通过（该次 CI 对应较早提交，不代表后续增强提交已验证）。

## 已落地

1. 独立 `car-monit-flink` Maven 工程，Java 8 / Flink 1.13.2。
2. Kafka 统一主题 `device-raw-data`，标准事件契约及旧 IoTDA `{operationType,data}` 信封解析（通过 datasource）。
3. Java Kafka 模拟生产者，8 类来源事件、路线坐标、稳定事件 ID、幂等 Producer；可用 34 进制车牌序列生成千万级唯一测试车辆。
4. Flink 按车牌 keyBy、30 天状态 TTL、7 天切分、重复过滤、轨迹时间排序。
5. 原始事件幂等落地表 `jl_data01.iot_traffic_raw_event`；raw Sink 在 Flink checkpoint snapshot 前 flush/commit。
6. `zdata_trail_fitting` 现有字段映射，`trailpoints` 写成 text[]，每个元素是一条 JSON 字符串。
7. Redis 活跃轨迹副本、7 天 TTL、版本比较防止旧快照覆盖。
8. 解析失败和状态溢出事件进入 Kafka `trail-invalid-dlq`。
9. GitHub Actions Maven CI、手动 Flink REST staging 部署、负载生成、E2E 校验和 k6 压测脚本。

## 来源映射

| stateType | 逻辑来源表 | 事件时间 |
|---|---|---|
| BorderWeighingCapture | ods_szdn_province_border_vehicle_weight_newstructure | checkTime / checkTimeUnix |
| GantryCapture | ods_rt_szdn_snapshot_flow_addcode | snapshottime |
| ProvCapture | ods_rt_szdn_snapshot_flow_provcapture_addcode | head/side/tail capture time（优先级待确认） |
| ServiceAreaCapture | 未提供真实来源表 | 待补充 |
| StationCapture | ods_rt_szdn_snapshot_flow_stationcapture_addcode | snapshottime |
| FeeRecord | ods_lwzxsfsj_fee_records_01 | transtime |
| FeeStationEnter | ods_lwzxsfsj_fee_station_enter_01 | entime |
| FeeStationExit | ods_lwzxsfsj_fee_station_exit_01 | extime |

每辆模拟车产生 20 条消息：1 入口、1 出口、8 收费流水、6 门架抓拍，以及省界称重、省界抓拍、服务区抓拍、收费站抓拍各 1 条。1,000 万辆车约产生 2 亿条 Kafka 事件，各逻辑来源至少 1,000 万条。

**边界说明：** 当前 raw landing 存储带 `source_table` 标签的完整原始 JSON，并没有把每条 payload 再映射写入七张既有业务流水表。是否由 IoTDA 接入服务继续写业务表，或新增逐表 JDBC sink，必须根据现有表主键、非空列、分区和幂等规则确认后实施。不得把 landing 表计数冒充为既有业务表的入库计数。

## 独立架构判断

- `zdata_trail_tracks` 已废弃；只使用 `zdata_trail_fitting`。
- `trailpoints` 是 text[]，不能当 JSONB 或单个 text 写。
- `zdata_trail_fitting` 当前 DDL 未声明 cid 唯一约束。当前 JDBC 使用确定性 cid + UPDATE-then-INSERT；单作业内同一 plateKey 由同一 keyed subtask 串行处理，多作业/补算并发仍有竞争风险。
- 只有入口和出口证据齐全才写 fitting 表；不伪造 extime。未完成行程留在 raw archive / Redis 活跃状态。
- 默认将收费车牌 `赣B21E85_0` 的 plateKey 归一化为 `赣B21E85`，颜色是否参与跨来源身份需要业务确认。
- Flink checkpoint + JDBC/Redis 不是端到端 exactly-once。原始 Sink 在 checkpoint snapshot 前提交；数据库通过稳定键重放幂等；Redis 通过版本比较保护。
- Flink 1.13.2 / Scala 2.11 是兼容 Java 8 的过渡基线，长期生产需要安排 Flink/JDK 升级。

## 尚未完成（不可宣称实机通过）

1. Redis 字典快照 + 增量广播，locationCode -> locationId/名称/坐标富集。
2. 有界 pending queue、严格 60 秒重试、late event 独立补算。
3. CDC UPDATE/DELETE correction/retract、历史回放和不可变版本表。
4. 逐字段把原始 payload 写回每张现有业务流水表，或确认上游接入/CDC 已负责该写入。
5. GaussDB 正式驱动、text[] 绑定、分区 DDL、ON CONFLICT 和 cid 并发幂等验证。
6. Kafka/Flink/Redis/GaussDB 真实环境启动、checkpoint kill/recovery、重复消费和数据对账。
7. 每张既有来源表和 fitting 表千万级真实落库、API k6 压测和性能基线。
8. 手动部署工作流配置 staging secrets 并实际部署一次。

## 验证脚本

- `scripts/generate-load.ps1 -Vehicles 10000000 -PlatePrefix 赣Z`：约 2 亿合成事件；按 source_table 字段区分逻辑来源。
- `scripts/verify-pipeline.ps1 -Vehicles 1000`：需先启动 Kafka/Flink/Redis/GaussDB，检查 raw 事件数、8 类逻辑来源覆盖、拟合轨迹数、trailpoints 非空。
- `scripts/k6-trail-query.js`：传入真实 `API_QUERY_URL` 和认证信息；不臆造接口参数。

## 下一步

A. 最新提交 CI；B. 在目标 openGauss 6.0 验证 DDL/驱动；C. 隔离环境跑 1,000 车 E2E；D. 核对八类逻辑来源和 fitting；E. 逐步扩大 10 万/100 万/千万级；F. 完成字典广播、pending queue、补算和 CDC 修正；G. 灰度部署、回滚和持续对账。
