# car-monit-flink：车辆轨迹计算开发规格说明（Development Spec）

- 版本：2.0
- 日期：2026-11-28
- 目标：IoTDA 多源事件接入、Flink 轨迹聚合、Redis 实时副本、GaussDB 历史版本持久化
- 说明：类名为建议命名；生产字段映射、DDL、唯一约束、业务规则须先核实。

## 1. 交付范围

1. Kafka 消息契约与旧格式 Adapter；
2. Flink Job、checkpoint/savepoint、RocksDB 状态；
3. 多来源标准化和 Redis 字典广播；
4. 去重、乱序、待处理队列、60 秒重试、7 天轨迹切分；
5. Redis 活跃轨迹 sink；
6. GaussDB 轨迹版本 sink；
7. DLQ、迟到补算、回放、对账；
8. API 实时/历史/版本查询适配；
9. 监控、压测、灰度、回滚。

建议工程：

```text
car-monit-flink/
  flink-trail-job/{source,model,mapping,normalize,dictionary,dedup,
                   aggregate,state,sink,dlq,metrics,config}
  flink-trail-backfill/
  flink-trail-tools/
  deploy/{dev,test,prod,sql,dashboards}
  docs/
```

## 2. Kafka 消息契约

### 2.1 标准消息

Topic 建议 `device-raw-data`：

```json
{
  "schemaVersion": 1,
  "eventId": "source:stateType:sourceKey",
  "pointUuid": "uuid",
  "stateType": "GantryCapture",
  "sourceSystem": "HUAWEI_IOTDA",
  "deviceId": "device-id",
  "eventTime": "2026-11-28T10:20:30+08:00",
  "ingestTime": "2026-11-28T10:20:31+08:00",
  "plateRaw": "赣K05828",
  "locationCode": "gantryip:36.103.130.67",
  "direction": null,
  "sourceKey": "big_id-or-datauuid",
  "payload": {}
}
```

契约要求：
- schemaVersion 必填，字段只做加法兼容；
- eventId、pointUuid 稳定，重投不得重新生成；
- eventTime 是业务发生时间；
- Kafka key 优先 plateKey；车牌无法识别时用 deviceId/eventId；
- producer `acks=all`、幂等生产；3 副本、min ISR 需运维确认；
- Topic 保留期覆盖实际回放窗口。仅保留 7 天不能满足 30 天状态重建，须延长或归档原始事件。

### 2.2 兼容现有信封

现有接入资料指向 Consumer `SnapshotFlowKafkaConsumerV2`，Topic `ods-rt-szdn-snapshot-flow`，信封为 `{operationType,data}`，以 `bigId` 幂等。开发 `LegacyEnvelopeAdapter`：
- INSERT/UPDATE/DELETE 均需处理；
- UPDATE 不能直接当作新点追加，需 sourceKey correction/retract 或重算；
- DELETE 产生撤销/修正事件；
- bigId 是否跨来源全局唯一须核验；
- 新旧 Topic 若同时包含相同事件，必须 pointUuid/eventId 跨 Topic 去重；
- Flink 与旧 Consumer 不得并行重复写同一轨迹，除非完成隔离验证。

## 3. 来源映射注册表

建议以配置驱动，不在算子中散落 if/else：

```yaml
source-mappings:
  GantryCapture:
    table: ods_rt_szdn_snapshot_flow_addcode
    event-time-field: snapshottime
    plate-field: platenumber
    point-id-field: datauuid
    fallback-id-field: big_id
    location-code-field: deviceip
  FeeRecord:
    table: ods_lwzxsfsj_fee_records_01
    event-time-field: transtime
    plate-field: vehicleplate
    point-id-field: big_id
```

必须为以下来源逐一冻结字段映射：
- BorderWeighingCapture：`checkTime/checkTimeUnix`、`plateNo`、`datauuid`；
- GantryCapture：`snapshottime`、`platenumber`、`datauuid/big_id`；
- ProvCapture：head/side/tail 采集时间优先级、`platenumber/tailplatenumber`、`guid/datauuid/big_id`；
- ServiceAreaCapture：当前未提供表和字段，补齐前不启用；
- StationCapture：`snapshottime`、`platenumber`、`datauuid/big_id`；
- FeeRecord：`transtime`、`vehicleplate`、稳定业务主键；
- FeeStationEnter：`entime`、`identifyvehicleid/vehicleid`、`id/passid`；
- FeeStationExit：`extime`、`envehicleid/exvehicleid/identifyvehicleid`、`id/passid`。

启动时校验映射完整性；缺字段来源应明确禁用/拒绝启动，不能用 null 参与聚合。

## 4. Java 数据模型

```java
class StandardTrafficEvent {
  String eventId;
  String pointUuid;
  String stateType;
  String sourceKey;
  String plateRaw;
  String plateCore;
  String plateColorCode;
  String plateKey;
  Instant captureTime;
  Instant ingestTime;
  Boolean direction;
  String locationCode;
  String locationId;
  boolean valid;
  Set<String> qualityFlags;
  Map<String, Object> compactPayload;
}

class TrailPoint {
  String pointUuid;
  String stateType;
  Instant captureTime;
  Boolean direction;
  String locationCode;
  String locationId;
  Map<String, Object> attributes;
}

class TrailVersion {
  String trajectoryId;
  String versionUuid;
  long versionNo;
  String supersedesVersionUuid;
  String plateKey;
  short type;          // 0 incomplete, 1 complete
  int pointCount;
  Instant enterTime;
  Instant exitTime;
  List<TrailPoint> points;
  String versionReason;
  Instant createdAt;
  long dictionaryVersion;
  String jobVersion;
}
```

收费车牌 `赣B21E85_0` 拆为 plateCore 和 colorCode；0 为合法值。plateKey 是否包含颜色码必须由业务决定并配置化。无时区 timestamp 按 Asia/Shanghai 解释；统一转 Instant。

## 5. Flink 作业配置

| 参数 | 初始值 | 说明 |
|---|---:|---|
| checkpoint interval | 60s | 用户提供的处理周期基线 |
| checkpoint timeout | 10min | 按状态量压测调整 |
| min pause | 30s | 防止 checkpoint 重叠 |
| state backend | RocksDB | 30 天 keyed state |
| restart | 10s × 3 | 按 HA 策略调整 |
| watermark out-of-orderness | 60s | 事件时间乱序容忍 |
| pending retry | 60s | processing-time timer |
| trajectory gap | 7d | 与当前轨迹末点比较 |
| state TTL | 30d | 仅计算状态 |
| Redis TTL | 604800s | 活跃轨迹副本 |
| JDBC batch | 500 rows / 5s | 压测调整 |

示意初始化：

```java
StreamExecutionEnvironment env =
    StreamExecutionEnvironment.getExecutionEnvironment();

env.enableCheckpointing(60_000, CheckpointingMode.EXACTLY_ONCE);
env.getCheckpointConfig().setMinPauseBetweenCheckpoints(30_000);
env.getCheckpointConfig().setCheckpointTimeout(10 * 60_000);
env.getCheckpointConfig().setExternalizedCheckpointCleanup(
    CheckpointConfig.ExternalizedCheckpointCleanup.RETAIN_ON_CANCELLATION);
env.setStateBackend(new EmbeddedRocksDBStateBackend(true));
env.setRestartStrategy(RestartStrategies.fixedDelayRestart(
    3, Time.seconds(10)));

KafkaSource<String> source = KafkaSource.<String>builder()
    .setBootstrapServers(config.kafkaBootstrapServers())
    .setTopics("device-raw-data")
    .setGroupId("flink-trail-job-v2")
    .setStartingOffsets(OffsetsInitializer.committedOffsets())
    .setProperty("commit.offsets.on.checkpoint", "true")
    .setDeserializer(new SimpleStringSchema())
    .build();
```

生产必须配置持久化 checkpoint storage、Flink HA、Kafka TLS/SASL、稳定 operator UID。具体 API 按锁定 Flink 版本调整。

## 6. 字典广播流

字典 DTO 至少含 `dictionaryKey/locationId/locationType/locationName/dictionaryVersion/effectiveTime/deleted`。

1. 启动从 Redis 读带版本完整快照；
2. 转为 Broadcast State；
3. 增量变更由 `trail-dictionary-change` Topic 广播；
4. subtask 仅接受更高版本，删除使用 tombstone；
5. Redis 若只是缓存，必须有权威 DB/配置源；
6. 未映射 IP 保留 locationCode，设置 `locationResolved=false`；
7. 监控每个 subtask 的 dictionaryVersion；
8. 广播只存可控维表，不存流水历史。

## 7. 去重与轨迹状态

### 7.1 去重

`keyBy(eventId)`，保存近期 pointUuid/eventId 与 payload hash：
- 相同 ID、相同内容：重复丢弃；
- 相同 ID、不同内容：duplicate-conflict DLQ；
- UPDATE/DELETE：进入 correction 流程；
- 去重 TTL 按最大重放窗口设置，初始可 7 天，但必须与 Kafka retention 对齐。

### 7.2 keyed state

`keyBy(StandardTrafficEvent::getPlateKey).process(TrailAggregateProcessFunction)`。

每车牌状态：
- `ValueState<ActiveTrail> activeTrail`
- 有界 `pendingEvents`（按 captureTime 排序）
- `MapState<pointUuid, fingerprint>` 去重
- `lastProcessedEventTime`
- `nextRetryAt`
- `lastPublishedVersion`
- `stateSchemaVersion`

ActiveTrail 包含稳定 trajectoryId、plateKey、start/end、points、pointCount、OPEN/CLOSED、INCOMPLETE/COMPLETE、lastPointTime、versionNo。

### 7.3 核心伪代码

```java
public void processElement(Event e, Context ctx,
                           Collector<TrailVersion> out) throws Exception {
    if (isDuplicate(e)) return;

    ActiveTrail trail = activeTrailState.value();
    if (trail == null) {
        trail = newTrail(e);
    } else if (e.getCaptureTime().isAfter(trail.getLastPointTime())
            && Duration.between(trail.getLastPointTime(),
                                e.getCaptureTime()).compareTo(Duration.ofDays(7)) > 0) {
        publishClosedVersion(trail, "GAP_CLOSE", out);
        trail = newTrail(e);
    }

    insertPendingOrdered(trail, e);
    ctx.timerService().registerEventTimeTimer(
        e.getCaptureTime().toEpochMilli() + 60_000L);
    ctx.timerService().registerProcessingTimeTimer(
        nextProcessingMinute(ctx.timerService().currentProcessingTime()));
    activeTrailState.update(trail);
}
```

`onTimer`：
- event-time timer：flush `captureTime <= watermark` 的事件；
- processing-time timer：每 60 秒重试 pending queue，处理前 N 条，下一轮再注册；
- 合并后更新轨迹并发布新版本；
- pending 超限写 overflow DLQ，不得静默丢弃。

7 天逻辑建议为 `event.captureTime - lastPointTime > 7d`；迟到事件早于末点时先尝试回补，不应因负差值新建轨迹。恰好 7 天不切分，7 天+1ms 切分；如业务采用 >=，同步调整边界测试。

### 7.4 完整性

现有说明只定义 0 不完整、1 完整，未定义完整判定规则。建议参数化：
- 入口证据：FeeStationEnter 或出口流水中的入口字段；
- 出口证据：FeeStationExit/出口流水；
- 普通抓拍点不单独作为完成依据；
- 入口、出口、车牌、时间合理才可 COMPLETE；
- 单边收费/纯抓拍标 INCOMPLETE；
- 冲突和设施未映射作为质量标记。
必须确认 direction 适用来源，不能将设备上/下行当收费站进出方向。

## 8. TTL 规格

Flink 状态：
- activeTrail、pending、dedup 可分别设置 TTL；
- 活跃轨迹初始 30 天，建议 OnCreateAndWrite；
- TTL 清理可能惰性发生，不保证精确到期时刻；
- 只清理 Flink 状态，不删除 Kafka、GaussDB 历史；
- 超 TTL 迟到事件进 late topic，由 backfill job 回放。

示例：

```java
StateTtlConfig ttl30d = StateTtlConfig.newBuilder(Time.days(30))
    .setUpdateType(StateTtlConfig.UpdateType.OnCreateAndWrite)
    .setStateVisibility(StateTtlConfig.StateVisibility.NeverReturnExpired)
    .build();
```

Redis：
- `trail:live:{plateKey}:{trajectoryId}`
- `trail:live:plate:{plateKey}:active`
- TTL 604800 秒，每次有效更新刷新；
- 用 Lua CAS，incoming versionNo 小于当前版本则拒绝覆盖；
- 大轨迹拆元数据和分段点列表，限制最大 key；
- Redis 丢失后从 Kafka/轨迹版本事件重建，Redis 不是 Flink 状态恢复源。

## 9. GaussDB 版本化存储

### 9.1 结构差异

概念字段：`uuid/type/point_count/plate_key/enter_time/exit_time/trail_points/create_time`。

现有 `jl_data01.zdata_trail_fitting` DDL：`cid/envehicleid/entime/extime/trailpoints/trailtype` 等；trailpoints 样本是 `_text`（text[]），数组元素为 JSON 字符串；现有表注释称按 extime 日分区。不能把概念字段当成现存列。

### 9.2 版本模型

“补点新 UUID 并存”与“同一 UUID 代表多个版本”有语义冲突。推荐：
- `trajectory_id`：同一次行程稳定 ID；
- `version_uuid`：每次发布唯一 UUID；
- `version_no`：同轨迹递增；
- `supersedes_version_uuid`：前一版本；
- `version_reason`：INITIAL/LATE_EVENT/GAP_REPAIR/MANUAL_REPAIR/REPLAY；
- 已发布版本不可变，修订生成新 version_uuid。

推荐新增 `jl_data01.zdata_trail_fitting_version`，旧表作为兼容 latest 表/视图。逻辑 DDL：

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

示例不含最终 PK/分区。分区表唯一约束通常受分区键限制；若按 exit_time 分区，不能未经验证假定 version_uuid 单列全局唯一。可使用不分区 UUID registry 或版本分配机制。生产 DDL/主键/分区需先核验。

### 9.3 写入约束

- sink 输出 trajectoryId/versionUuid/versionNo；
- 相同 versionUuid 重放幂等；
- 实时和 backfill 不得并发随意分配版本号；
- 批量 500/5 秒起步，压测后调整；
- text[] 每个元素一条 JSON 字符串；
- JDBC 失败有限重试，耗尽后 fail task，由 checkpoint 重放；
- 不允许吞异常后继续提交 offset；
- 使用 GaussDB 兼容驱动，不能未经验证假定 PostgreSQL driver 方言完全兼容。

## 10. DLQ 与补算

Topic：
- `trail-invalid-dlq`
- `trail-parse-dlq`
- `trail-duplicate-conflict`
- `trail-overflow-dlq`
- `trail-late-events`
- `trail-version-events`

每条 DLQ 保留原始消息、topic/partition/offset、eventId、错误码、错误原因、失败时间、parser/job version。DLQ 写失败时不得提交源 offset。

超过 30 天状态范围的迟到事件：
1. 写 late topic；
2. 独立 Backfill Flink job/批任务按车牌和时间回读 Kafka/原始流水；
3. 独立 checkpoint/savepoint 和资源池限速；
4. 读取最新 versionNo，通过 CAS/锁定分配新版本；
5. 输出新版本，不覆盖历史版本；
6. 对 pointUuid 集合、点数、时间边界做差异校验。

## 11. API 与 Backend

建议 API：
- `GET /api/v2/vehicles/{plateKey}/trail/live`：Redis 实时轨迹；
- `GET /api/v2/vehicles/{plateKey}/trails`：GaussDB 历史列表；
- `GET /api/v2/trails/{trajectoryId}/versions`：版本列表；
- `GET /api/v2/trails/{trajectoryId}/versions/{versionUuid}`：版本详情；
- 受权限保护的内部补算任务接口。

API 负责权限、脱敏、审计、分页；历史列表只查摘要，详情再取 trail_points；默认最新版本。Redis 不可用时明确返回实时数据不可用，不回退全表扫描。

Backend 继续只调用 `vehicleMonitor.baseUrl`，不配置 Redis/Kafka/Flink/GaussDB 连接。页面显示轨迹状态、点数、起止时间、更新时间、版本号和修复原因。

## 12. 测试矩阵

| 测试 | 输入 | 预期 |
|---|---|---|
| 多源正常拼接 | 同车牌多个来源点 | 一条轨迹、业务时间排序 |
| 重复消息 | 同 pointUuid 两次 | 点数不增加 |
| 60 秒乱序 | 10:00:30 先到，10:00:00 后到 | 缓冲后正确排序 |
| 60 秒重试 | 关联上下文延迟到达 | timer 重试后拼接 |
| 7 天内 | 末点后 6 天 | 同轨迹 |
| 恰好 7 天 | 间隔恰好 7 天 | 按严格 > 规则同轨迹 |
| 7 天+1ms | 间隔 7 天+1ms | 关闭旧轨迹、新建 |
| 迟到补点 | 插入已发布轨迹中间 | 新 versionUuid，旧版保留 |
| 31 天无活动 | 状态过期 | Flink 状态可清理，DB 历史仍在 |
| Redis 过期 | 7 天未更新 | Redis 过期，历史仍可查 |
| Redis 乱序写 | v3 后到 v2 | CAS 拒绝旧版本 |
| DB 故障 | JDBC sink 失败 | job fail/replay，无重复版本 |
| 字典缺失 | 未知 IP | 保留原码、标记未解析 |

还需测试 checkpoint kill/recovery、savepoint 升级、跨 Topic 重复、DLQ 故障、历史补算与实时版本竞争、旧 API latest 兼容。

## 13. 发布计划

阶段 0：冻结来源字段映射、Kafka 契约、plateKey、完整性、7 天规则、GaussDB DDL。

阶段 1：影子消费，只计算不写生产；与现有轨迹按车牌/时间对账。

阶段 2：写独立 Redis prefix 和 GaussDB shadow table；验证 checkpoint、DLQ、重放、版本链。

阶段 3：按 topic/partition 或 plateKey hash 灰度；同一 plateKey 同时只能由一个生产聚合链路处理。

阶段 4：切 API 实时/历史读取；持续监控一个完整业务周期。

回滚：停止新 job 写入，保留 Kafka、checkpoint/savepoint 和新版本表；API 切回旧读取链路；不清空 Redis、不删除已发布历史版本。

## 14. Definition of Done

- 所有来源映射业务确认且有契约测试；
- Kafka 原始事件可回放；
- Flink 稳定 UID、checkpoint、savepoint、状态 TTL 可用；
- 字典广播有版本控制；
- 去重、乱序、60 秒重试、7 天切分通过测试；
- 30 天 Flink TTL 与 7 天 Redis TTL 分别验证；
- Redis CAS 防旧版本覆盖；
- GaussDB 版本链不可变且可追溯；
- DLQ、补算、回放、对账工具可用；
- API/Backend 兼容；
- 峰值压测、故障演练、灰度与回滚演练完成；
- D1–D14 待确认项关闭或由业务负责人书面接受风险。
