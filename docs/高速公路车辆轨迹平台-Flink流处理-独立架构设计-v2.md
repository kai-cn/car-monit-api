# 高速公路车辆轨迹平台：Flink 流处理架构设计

- 文档类型：独立架构设计
- 版本：2.0（轨迹流处理专项重构）
- 日期：2026-11-28
- 范围：IoTDA、Kafka、Flink、Redis、华为 GaussDB、ES、car-monit-api、car-monit-backend
- 状态：设计基线；生产 topic、字段映射、GaussDB 约束和业务判定规则须在联调前核实。

## 1. 目标与系统边界

```text
华为/海康/信路威设备
        |
       IoTDA --规则引擎--> Kafka 原始事件
                              |
                              v
                       Flink 轨迹计算
                      /      |       \
                     /       |        \
              Redis实时副本  GaussDB   DLQ/迟到事件
                             历史版本      |
                                |          +--> 回放/补算
                                v
                         CDC / Outbox
                                |
                                v
                               ES
                                |
                                v
                         car-monit-api
                                |
                                v
                       car-monit-backend
```

Flink 是轨迹聚合的唯一主计算链路；Kafka 是可回放事件入口；Flink keyed state 是计算状态；Redis 是实时轨迹查询副本；GaussDB 是历史轨迹事实存储（SoR）；ES 只存检索摘要。Backend 只通过 `vehicleMonitor.baseUrl` 调用 API，不直接访问 Kafka、Flink、Redis、GaussDB 或 ES。

Flink 输出不直接双写 ES。ES 由 GaussDB CDC 或事务 Outbox 同步，避免 DB 成功、ES 失败造成不可恢复的数据偏斜。逃费识别由独立分析服务/作业消费轨迹版本，不把最终追缴判定混入轨迹拼接算子。

## 2. 核心设计决策

| 主题 | 决策 |
|---|---|
| 事件入口 | Kafka 原始事件 Topic，支持重放 |
| 统一模型 | RawDeviceEvent → StandardTrafficEvent |
| 分组 | `keyBy(plateKey)`，同车牌状态串行归属一个 keyed key |
| 去重 | `pointUuid` 为主，来源业务主键为辅 |
| 时间语义 | `captureTime` 业务时间 + 60 秒 watermark |
| 待处理队列 | 每车牌有界、按业务时间排序；processing-time 每 60 秒重试 |
| 轨迹切分 | 新事件与当前轨迹末点间隔严格大于 7 天，开启新轨迹 |
| Flink 状态 TTL | 30 天；只清理计算状态 |
| Redis 实时轨迹 TTL | 604800 秒；每次成功更新刷新 |
| 历史轨迹 | GaussDB 不可变版本记录 |
| 版本标识 | 稳定 `trajectory_id` + 每版唯一 `version_uuid` + `version_no` |
| 输出可靠性 | checkpoint + 可重放 Kafka + 外部写入幂等 |
| 字典 | Redis 初始快照 + Flink Broadcast State 增量广播 |

**Exactly-once 说明：** Flink checkpoint 可恢复 Kafka offsets 和 managed state，但普通 Redis/JDBC sink 并非天然端到端 exactly-once。本设计使用幂等键、版本号 CAS、失败重放；不能把“开启 checkpoint”直接等同于所有外部系统严格一次写入。

## 3. 来源与字段映射

| stateType | 来源表 | 业务时间候选 | 车牌候选 | 唯一 ID 候选 |
|---|---|---|---|---|
| BorderWeighingCapture | `ods_szdn_province_border_vehicle_weight_newstructure` | `checkTime` / `checkTimeUnix` | `plateNo` | `datauuid` |
| GantryCapture | `ods_rt_szdn_snapshot_flow_addcode` | `snapshottime` | `platenumber` | `datauuid` / `big_id` |
| ProvCapture | `ods_rt_szdn_snapshot_flow_provcapture_addcode` | `headcapturetime` / `sidecapturetime` / `tailcapturetime` | `platenumber` / `tailplatenumber` | `guid` / `datauuid` / `big_id` |
| ServiceAreaCapture | 未提供来源表 | 待确认 | 待确认 | 待确认 |
| StationCapture | `ods_rt_szdn_snapshot_flow_stationcapture_addcode` | `snapshottime` | `platenumber` | `datauuid` / `big_id` |
| FeeRecord | `ods_lwzxsfsj_fee_records_01` | `transtime` | `vehicleplate` | `big_id` / `tradeid` / `passid` |
| FeeStationEnter | `ods_lwzxsfsj_fee_station_enter_01` | `entime` | `identifyvehicleid` / `vehicleid` | `id` / `passid` |
| FeeStationExit | `ods_lwzxsfsj_fee_station_exit_01` | `extime` | `envehicleid` / `exvehicleid` / `identifyvehicleid` | `id` / `passid` |
| IP dictionary | `ods_szdn_gantry_ip`、`ods_szdn_toll_station_ip` | 不适用 | 不适用 | IP + 设施编码 |

表中均为候选映射，不是生产事实。省界抓拍多个采集时间、多个车牌字段；收费表多个车辆字段；必须由业务确认时间优先级、车牌优先级和唯一键。服务区抓拍尚缺实际来源契约，未补齐前不得假装已接入。

### 3.1 标准事件

```json
{
  "schemaVersion": 1,
  "eventId": "source:stateType:sourceKey",
  "pointUuid": "uuid",
  "sourceSystem": "IOTDA",
  "stateType": "GantryCapture",
  "sourceTable": "ods_rt_szdn_snapshot_flow_addcode",
  "sourceKey": "big_id-or-datauuid",
  "plateRaw": "赣K05828",
  "plateKey": "normalized-plate-identity",
  "plateColorCode": null,
  "captureTime": "2025-10-01T10:05:49+08:00",
  "ingestTime": "2025-10-01T10:05:51+08:00",
  "direction": null,
  "locationCode": "gantryip:36.103.130.67",
  "locationId": "G151736058000810010",
  "payload": {},
  "qualityFlags": []
}
```

- `eventId`：稳定幂等键，优先 `sourceSystem + stateType + sourceKey`；无稳定源主键时使用 `pointUuid`。
- `pointUuid`：轨迹点唯一标识，跨 Topic 重发保持不变。
- `plateKey`：规范化分组键，不得直接使用未经规范化的 plateRaw。
- `captureTime`：业务发生时间；统一转 Instant，展示时区 `Asia/Shanghai`。
- `ingestTime`：仅用于延迟监控，不代替业务时间。
- `direction`：true=收费站进入、false=驶出、null=非进出类；设备上/下行方向必须单独字段。
- `locationCode`：原始 IP/设施编码；解析后设施 ID 放 `locationId`。
- payload 只保留必要白名单字段，不把宽表、图片路径等全部塞入 Flink 状态。

### 3.2 收费车牌

`赣B21E85_0` 应解析为 `plateCore=赣B21E85`、`plateColorCode=0`。`0` 是合法颜色码，不得按 false/空值处理。需业务确认 `plateKey` 是否包含颜色码：若同一车牌不同颜色仍视为同车，则只按 plateCore；若需区分车辆身份，则按 plateCore+颜色码。该规则必须配置化。

## 4. Flink 作业拓扑

```text
KafkaSource
  -> EnvelopeParser
  -> Schema/SourceMapping validation
  -> Plate/Time/Location normalization
  -> BroadcastProcessFunction(dictionary)
  -> keyBy(eventId): DedupProcessFunction
  -> keyBy(plateKey): TrailAggregateProcessFunction
       |-> Redis live snapshot sink
       |-> GaussDB version sink
       |-> side outputs: invalid / late / overflow / conflict
```

### 4.1 环境与恢复

- 生产版本锁定 Flink、JDK、Kafka connector、GaussDB JDBC driver 和 Redis client 兼容矩阵。
- 初始 checkpoint interval 60 秒，timeout 10 分钟，min pause 30 秒；启用外部持久化 checkpoint 和 savepoint。
- RocksDB state backend；checkpoint 不得写 TaskManager 临时本地盘。
- 每个算子设置稳定 UID；升级通过 savepoint，状态 schema 变更需迁移测试。
- Kafka source offset 随 checkpoint 提交；Kafka consumer group 与 job 唯一绑定。
- 重启策略初始 fixed-delay 10 秒 × 3，超限告警，具体按集群 HA 策略调整。

### 4.2 字典广播

字典包括设备 IP→设施、门架/收费站/服务区信息、stateType 字段映射版本、颜色/车型枚举等。

1. 启动从 Redis 读取带 `dictionaryVersion` 的完整快照。
2. 广播至 Broadcast State。
3. 增量更新经 `trail-dictionary-change` Topic 发布，含版本号、生效时间、变更类型、主键。
4. subtask 只接受比当前版本新的更新；删除使用 tombstone。
5. Redis 若只是缓存，必须明确权威字典 DB/配置源；Redis 不可用时从权威源/持久化快照恢复。
6. IP 未映射时保留原始 locationCode，标记 `locationResolved=false`，不丢弃合法流水。
7. Broadcast State 仅存体量可控维表，不得存流水历史。

## 5. 轨迹状态与拼接算法

### 5.1 每车牌状态

```text
TrailAggregateState
  activeTrail
  pendingEvents             // 有界、按 captureTime 排序
  recentPointIds            // 去重
  lastProcessedEventTime
  nextRetryProcessingTime
  lastPublishedVersion
  stateSchemaVersion

ActiveTrail
  trajectoryId              // 稳定逻辑轨迹 ID
  plateKey
  startTime / endTime
  points
  pointCount
  lifecycle                 // OPEN/CLOSING/CLOSED
  completeness              // INCOMPLETE/COMPLETE
  lastPointTime
  versionNo
```

pending queue 必须限制最大条数、最大跨度、最大字节数；超限进入 overflow DLQ/可重放 Topic，不能无限膨胀或静默丢点。

### 5.2 事件处理

1. 校验 eventId、pointUuid、plateKey、captureTime。
2. 查去重状态；相同 UUID 相同内容丢弃重复；相同 UUID 不同内容进入冲突 DLQ。
3. 无活跃轨迹则新建 trajectoryId。
4. 若事件晚于当前末点，且与末点间隔严格大于 7 天，关闭当前轨迹并新建。
5. 若事件早于末点，先作为迟到事件尝试插入已有轨迹，不因负时间差新建轨迹。
6. 事件进入按业务时间排序的缓冲队列。
7. watermark 到达后 flush 可安全处理的事件；processing-time 每 60 秒重试未拼接事件。
8. 合并后更新轨迹摘要、完整性、点数和版本。
9. Redis 更新实时副本；GaussDB 发布历史版本。

**7 天边界建议按 `event.captureTime - activeTrail.lastPointTime > 7d` 计算。** 不建议按首点计算，否则一条持续较长的轨迹会被错误切分。恰好 7 天不切分；7 天+1ms 切分。业务确认后冻结此规则。

### 5.3 乱序与 60 秒重处理

三种时间语义必须分开：

- watermark 乱序容忍：初始 60 秒；
- pending queue retry：处理时间每 60 秒触发；
- 最大在线补偿迟到窗口：尚需业务确认，超过窗口进入历史补算。

实现建议：
- `WatermarkStrategy.forBoundedOutOfOrderness(Duration.ofSeconds(60))`；
- event-time timer flush `captureTime <= watermark` 的队列前缀；
- processing-time timer 每 60 秒扫描 pending queue，单次只处理前 N 条；
- pending queue 按 captureTime 排序、pointUuid 去重；
- 迟到事件在 30 天状态范围内且能确认归属时，修订轨迹并生成新版本；
- 超出状态范围写 `trail-late-events`，由独立 Backfill job 回读 Kafka/原始流水表补算；
- 不得为了拼接而强行把时间冲突点塞入轨迹。

### 5.4 完整/不完整轨迹

现有说明只定义 `type=0` 不完整、`type=1` 完整，没有给出完整判定算法。建议参数化：
- FeeStationEnter 或出口流水中的入口字段作为入口证据；
- FeeStationExit/出口流水作为出口证据；
- 普通抓拍点不单独作为行程完成证据；
- 入口、出口、车牌和时间均一致时才可标 COMPLETE；
- 仅有抓拍/单边收费事件标 INCOMPLETE；
- 冲突、缺失、设施未解析写质量标记。
业务需确认 `direction` 适用的 stateType，不能把设备上/下行方向误用为收费站进出方向。

### 5.5 点排序

按 `captureTime ASC`；相同时间按配置的 stateType 优先级，再按 pointUuid 字典序稳定排序。pointUuid 去重；源 UUID 不可靠时用 stateType+sourceKey。相邻同设施点是否压缩由业务确认，默认保留原始点。

## 6. 状态 TTL 与 Redis TTL

### 6.1 Flink 30 天状态 TTL

- activeTrail、pending、去重状态可分别配置 TTL；不能假设所有状态必须同一 TTL。
- 活跃轨迹初始 30 天；建议 OnCreateAndWrite 刷新，避免纯读取无限续期。
- TTL 是状态清理语义，通常非精确时刻删除。
- TTL 到期只清理 Flink 计算状态，不删除 Kafka 原始事件、GaussDB 历史轨迹。
- 作业从 checkpoint/savepoint 恢复；超过 30 天未更新的状态不保证存在，需通过 Kafka/原始流水回放重建。
- 去重 TTL 应覆盖最大重复/重放窗口，必要时独立设为 7 天或更长。

### 6.2 Redis 活跃轨迹 7 天

Key 建议：
```text
trail:live:{plateKey}:{trajectoryId}
trail:live:plate:{plateKey}:active
```

Value 至少含 trajectoryId、versionUuid、versionNo、plateKey、start/end、pointCount、type、points、updatedAt。

- TTL 固定 604800 秒；每次有效更新刷新。
- 轨迹关闭时清理 active pointer，是否保留短时只读快照由产品决定。
- 使用 Lua CAS/版本号比较，incoming versionNo 小于 Redis 当前版本时拒绝覆盖。
- 大轨迹拆成元数据和分段点列表，限制最大 key/value 字节数。
- Redis 丢失后可由 Kafka/已发布版本事件重建；Redis 不是状态恢复源。
- Redis 不可用时有限重试、告警和补写；不可无限缓冲或吞异常。

## 7. GaussDB 历史轨迹与版本模型

### 7.1 DDL 差异

概念结构：`uuid/type/point_count/plate_key/enter_time/exit_time/trail_points/create_time`。

现有表 `jl_data01.zdata_trail_fitting` 实际结构包括 `cid/envehicleid/entime/extime/trailpoints/trailtype` 及入口/出口车道、收费站、车型、重量字段；`trailpoints` 样本为 `_text`（text[]），每个元素是 JSON 字符串。现有表注释提及按 `extime` 日分区。两者不能当作同一张已存在结构。

### 7.2 版本标识

“补点生成新 UUID 并与原记录并存”与“同一 UUID 表示多个版本”存在语义冲突。建议明确拆分：
- `trajectory_id`：同一次行程稳定不变；
- `version_uuid`：每次发布唯一 UUID；
- `version_no`：同一 trajectory_id 单调递增；
- `supersedes_version_uuid`：前一版本；
- `version_reason`：INITIAL / LATE_EVENT / GAP_REPAIR / MANUAL_REPAIR / REPLAY；
- 每个版本不可变，旧版本保留。

建议新建 `jl_data01.zdata_trail_fitting_version`，旧表作为兼容 latest 表/视图，不直接改变旧 cid 语义。

逻辑 DDL（仅示意，需按 GaussDB 版本核验）：
```sql
CREATE TABLE jl_data01.zdata_trail_fitting_version (
  trajectory_id varchar(64) NOT NULL,
  version_uuid varchar(64) NOT NULL,
  version_no bigint NOT NULL,
  supersedes_version_uuid varchar(64),
  plate_key varchar(255) NOT NULL,
  trail_type smallint NOT NULL,
  point_count integer NOT NULL,
  enter_time timestamp(6),
  exit_time timestamp(6),
  trail_points text[] NOT NULL,
  version_reason varchar(32) NOT NULL,
  source_watermark timestamp(6),
  job_version varchar(64),
  dictionary_version bigint,
  created_at timestamp(6) NOT NULL DEFAULT now()
);
```

分区表唯一约束通常受分区键约束；若按 exit_time 分区，不能未经验证假定 version_uuid 单列全局唯一。可增加不分区 UUID registry/版本分配机制。真实 DDL、主键、唯一索引、分区策略先核实再迁移。

### 7.3 写入幂等

- 输出携带 trajectoryId/versionUuid/versionNo。
- 相同 versionUuid 重放必须幂等。
- 同一轨迹版本号分配必须串行/compare-and-set；实时 job 与 backfill 不得并发随意分配。
- 推荐写可靠版本事件/Outbox，再 JDBC 批量落库；直接 JDBC sink 时必须唯一键幂等。
- DB commit 成功后更新已持久化版本；Redis 更新失败不能回滚历史版本。
- JDBC 失败有限重试后 fail task，让 checkpoint 重放；不得吞异常。
- trail_points 作为 text[] 写入，每个元素一条 JSON 字符串，不能把整个 JSON 数组塞进单一元素。

## 8. Kafka Topic 规划与现网差异

| Topic | 用途 | Key |
|---|---|---|
| `device-raw-data` | IoTDA 原始统一事件 | plateKey；缺失时 deviceId/eventId |
| `traffic-standard-events` | 标准化事件，可选 | plateKey |
| `trail-dictionary-change` | 字典增量 | dictionaryKey |
| `trail-version-events` | 轨迹版本发布事件 | trajectoryId |
| `trail-late-events` | 超在线补偿窗口迟到事件 | plateKey |
| `trail-invalid-dlq` | 解析/校验失败 | eventId |
| `trail-overflow-dlq` | pending 队列溢出 | plateKey |

已有接入资料显示：架构规划 Topic `device-raw-data`；现有 Java Consumer 却监听 `ods-rt-szdn-snapshot-flow`，消息体为 `{operationType,data}`，以 `bigId` 幂等。必须在 IoTDA 规则 SQL、Adapter、现有 Consumer、Flink Source 间冻结唯一契约。推荐新增标准原始流，不要假设两个 Topic 格式相同。若同一事件进两条 Topic，使用相同 eventId/pointUuid 跨 Topic 去重。

IoTDA 规则引擎可以做字段筛选、别名和条件过滤；Kafka 推送后由应用自行消费。生产 Topic、分区数、保留期、SASL/TLS 和 `acks=all` 配置需运维确认。Kafka 保留期必须覆盖实际回放窗口；若只保留 7 天而要求 30 天状态重建，则需原始事件归档。

## 9. 可靠性与故障策略

| 故障 | 策略 |
|---|---|
| Kafka 不可用 | Source 重试、背压；恢复后从 checkpoint offset 继续 |
| 字典 Redis 不可用 | 使用已加载 Broadcast State；新实例从权威源/持久化快照恢复 |
| IP 未映射 | 保留 locationCode，标记未解析，不丢合法流水 |
| Redis sink 故障 | 有界重试；由版本事件重建；不吞异常 |
| GaussDB sink 故障 | 有限重试后 fail job，checkpoint 重放 |
| checkpoint 失败 | 按重启策略恢复最近成功 checkpoint |
| DLQ 写入失败 | 不提交对应 source offset |
| 热点车牌 | 监控 hot key；队列上限和旁路保护 |
| 状态超 TTL 的迟到事件 | late topic + backfill |
| 字典更新乱序 | dictionaryVersion 单调检查，拒绝旧版本 |

## 10. 可观测性

Flink：records in/out、busy/backpressure、watermark lag、checkpoint duration/failure、RocksDB state size、restart count。

业务：新建轨迹数、7 天切分数、pending queue 深度、60 秒 retry 成功率、迟到事件数、轨迹版本发布数、完整/不完整比例、每车牌点数分布。

Kafka：各分区 lag、吞吐、反序列化失败、DLQ 数量。

Redis：内存、eviction、最大 value size、TTL、CAS 冲突、sink retry。

GaussDB：批量写入耗时、唯一冲突、死锁、连接池等待、分区写入量。

字典：各 subtask dictionaryVersion、广播延迟、location 未解析比例。

建议告警：lag 连续 5 分钟超阈值；watermark 落后 ingest 超 2 分钟；pending 深度持续增长；checkpoint 连续失败 3 次；sink 失败率超阈值；DLQ 增长；字典版本落后。

## 11. 容量与性能

每张核心流水表约 70 万/日，三表各自约 70 万/日；轨迹融合还有更多来源，不能把单表 70 万/日视为 Flink 总输入。容量需以所有来源合计峰值、payload 字节数、活跃车牌数、平均轨迹点数、pending 深度和 30 天状态规模测算。

压测覆盖正常、5 倍峰值、10 倍短峰；热点车牌；重复消息；60 秒/10 分钟/24 小时迟到；30 天 RocksDB 状态；Redis 大 key；GaussDB 批量 upsert；savepoint 升级与故障恢复。没有实测前不固定并行度和 TaskManager 数。

## 12. API/Backend 边界

API 建议提供：
- `GET /api/v2/vehicles/{plateKey}/trail/live`：Redis 实时轨迹；
- `GET /api/v2/vehicles/{plateKey}/trails`：GaussDB 历史列表；
- `GET /api/v2/trails/{trajectoryId}/versions`：版本列表；
- `GET /api/v2/trails/{trajectoryId}/versions/{versionUuid}`：版本详情；
- 内部受控补算任务接口。

历史列表只返回摘要，详情再取 trail_points；默认最新版本，版本接口可追溯历史。Redis 不可用时明确返回实时数据暂不可用，不回退全库扫描。Backend 仍只调用 API，不连接 Redis/Flink/Kafka。

## 13. 上线阻断待确认

| ID | 必须确认 | 影响 |
|---|---|---|
| D1 | plateKey 是否含车牌颜色码 | 跨源聚合 |
| D2 | ProvCapture 业务时间优先 head/side/tail 哪个 | 排序 |
| D3 | ServiceAreaCapture 实际 Topic/表/字段 | 来源完整性 |
| D4 | 每类 pointUuid/sourceKey 全局唯一性 | 去重 |
| D5 | direction 对哪些 stateType 有效 | 入口/出口 |
| D6 | type=1 完整轨迹判定条件 | 完整性 |
| D7 | 7 天按末点差值还是其他规则 | 切分 |
| D8 | 超 60 秒在线修订最大窗口 | 在线/离线补算 |
| D9 | 30 天 TTL 适用哪些状态 | 状态容量 |
| D10 | trajectory_id/version_uuid 最终字段命名 | 版本 DDL |
| D11 | GaussDB 版本、分区及全局唯一约束能力 | 版本表 |
| D12 | Redis 实时副本故障恢复要求 | 可用性 |
| D13 | 两个现网 Topic 是否同时生产同一事件 | 重复消费 |
| D14 | `jl_data01` 生产 DDL/约束/分区是否与资料一致 | 写入安全 |

## 14. 架构验收

- 所有已确认来源经标准模型进入 Flink；坏消息进入可追踪 DLQ。
- pointUuid 重复投递不重复追加。
- 60 秒乱序可稳定排序；pending 每 60 秒重试且有界。
- 大于 7 天断链按确认规则新建轨迹。
- Flink 30 天 TTL 不影响 GaussDB 历史。
- Redis TTL 604800 秒，CAS 防止旧版本覆盖。
- 补点生成新 versionUuid，旧版本可查询。
- checkpoint 恢复后无重复点；DB sink 失败不丢数据。
- Redis 可从 Kafka/版本事件重建。
- 版本链可按 trajectoryId 查询。
