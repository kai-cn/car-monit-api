# Flink 实施进度与生产验证记录

- Repository: `kai-cn/car-monit-api`
- Branch: `iot-flink-gpt`
- 当前阶段：独立 Flink 服务、Redis 字典广播、原始落库和验证脚本已提交；真实环境联调未完成。
- 已完成 CI：run 46649573881，Maven BUILD SUCCESS，7 个测试通过（对应 94c 后提交；之后新增的旧 IoTDA envelope 测试需等下一轮 CI）。

## 已落地

1. 独立 `car-monit-flink` Maven 工程，Java 8 / Flink 1.13.2。
2. Kafka 统一主题标准事件及旧 IoTDA `{operationType,data}` 信封解析。
3. 8 类来源模拟数据、路线 GPS 点、稳定事件 ID、34 进制唯一测试车牌。
4. Flink 按 plateKey keyBy、7 天状态 TTL、7 天行程上限、去重、乱序排序、10,000 点状态上限。
5. 原始事件幂等落地；Sink 在 checkpoint snapshot 前 flush/commit。
6. `zdata_trail_fitting` 映射，`trailpoints` 写成 text[]。
7. Redis `dev_post`、`gantry_ip`、`station_ip` 快照广播和轨迹点位置富集；支持 Redis Cluster。
8. Redis 活跃轨迹副本、版本 CAS、7 天 TTL。
9. 解析失败和状态溢出写 Kafka DLQ。
10. GitHub Actions CI、手动 Flink REST staging 部署、负载生成、E2E 校验和 k6 压测脚本。

## 字典映射依据

读取 API 已有 Fastjson JSON Redis keys：`dev_post`（rawCode -> ZdataLocationDict）、`gantry_ip`（id/gantryCode aliases）、`station_ip`（ip/tollCode aliases）。每 60 秒轮询变更并通过 Broadcast State 原子替换；不在每条事件上访问 Redis。轨迹点补充 standardCode、devCode/devName、lon/lat、roadCode、sectionCode、direction、pileno、locationFlag、gantryIpBO/stationIpBO。无匹配字典时标记 locationFlag=0，原始事件继续入库。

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

每辆模拟车产生 20 条消息：1 入口、1 出口、8 收费流水、6 门架抓拍，以及省界称重、省界抓拍、服务区抓拍、收费站抓拍各 1 条。1,000 万辆车约 2 亿条 Kafka 事件，各逻辑来源至少 1,000 万条。

**边界说明：** raw landing 保存带 source_table 标签的完整 JSON，并没有把 payload 再映射写入七张既有业务流水表。需确认由 IoTDA 接入服务继续写业务表，还是新增逐表 JDBC sink；必须按真实主键、非空列、分区和幂等规则实施。不得把 landing 表计数冒充既有业务表入库数。

## 独立架构判断

- `zdata_trail_tracks` 已废弃；只使用 `zdata_trail_fitting`。
- `trailpoints` 是 text[]，不能按 JSONB 或单个 text 写。
- 当前 fitting DDL 未声明 cid 唯一约束。JDBC 使用确定性 cid + UPDATE-then-INSERT；同一作业内按 plateKey 串行，多作业/补算并发仍可能竞争。
- 只有入口和出口证据齐全才写 fitting 表；不伪造 extime。
- 默认去除 plateRaw 的 `_0` 后缀作为 plateKey；颜色是否参与身份需要业务确认。
- Flink checkpoint + JDBC/Redis 不是端到端 exactly-once；raw sink checkpoint 前提交，数据库靠稳定键重放幂等，Redis 用版本比较。
- 轨迹聚合只在 keyed state 保留 7 天，且不把完整 rawPayload/全量字典对象复制到每条轨迹状态，降低 RocksDB state 膨胀风险。
- Flink 1.13.2/Scala 2.11 是兼容 Java 8 的过渡基线，长期生产应升级。

## 尚未完成（不可宣称实机通过）

1. 有界 pending queue、严格 60 秒重试、late event 独立补算。
2. CDC UPDATE/DELETE correction/retract、历史回放和不可变版本表。
3. 逐字段把 raw payload 写回每张现有来源业务表，或确认上游接入/CDC 已负责。
4. GaussDB 正式驱动、text[] 绑定、分区 DDL、ON CONFLICT 和 cid 并发幂等验证。
5. Kafka/Flink/Redis/GaussDB 实机启动、checkpoint kill/recovery、重复消费和全量对账。
6. 每张既有来源表及 fitting 表千万级真实落库、API k6 压测和性能基线。
7. staging secrets 配置及一次真实 Flink REST 部署演练。

## 验证脚本

- `scripts/generate-load.ps1 -Vehicles 10000000 -PlatePrefix 赣Z`：约 2 亿事件。
- `scripts/verify-pipeline.ps1 -Vehicles 1000`：需先启动 Kafka/Flink/Redis/GaussDB。
- `scripts/k6-trail-query.js`：必须提供真实 API_QUERY_URL 和认证信息。

## 下一步

A. 最新提交 CI；B. openGauss 6.0 DDL/驱动验证；C. 1,000 车 E2E；D. 核对 8 类来源与 fitting；E. 逐步扩大 10 万/100 万/千万级；F. pending queue、CDC、backfill；G. 灰度部署、回滚和持续对账。
