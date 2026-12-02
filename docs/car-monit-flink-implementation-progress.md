# Flink 实施进度与生产验证记录

- Repository: `kai-cn/car-monit-api`
- Branch: `iot-flink-gpt`
- 当前阶段：独立 Flink 服务、Redis 字典广播、不可变版本 sink、UUID registry、批量 JDBC flush、原始落库和验证脚本已实现；最新代码 CI 已验证通过；真实环境联调未完成。
- 前序 CI：run 46651795916，Maven BUILD SUCCESS，9 项测试通过；该次不包含后续版本历史和批量 JDBC 改动。

## 已落地

1. 独立 `car-monit-flink` Maven 工程，Java 8 / Flink 1.13.2。
2. Kafka 标准事件及旧 IoTDA `{operationType,data}` 信封解析；INSERT 进入聚合，UPDATE/DELETE（含仅 big_id 的 DELETE）保留 raw 并进入 correction DLQ。
3. 8 类来源模拟数据、路线 GPS 点、稳定事件 ID、34 进制唯一测试车牌。
4. Flink 先按 sourceSystem+stateType+eventId 全局去重（7 天 TTL），再按 plateKey keyBy；30 天 keyed-state TTL、7 天行程切分、10,000 点队列上限、事件时间排序；每车牌静默 60 秒后发布持久化拟合版本，静默重试最长 7 天。
5. 全局按 sourceSystem+stateType+eventId 做 7 天 TTL 去重，车牌状态内按 eventId+pointUuid 双键兜底；业务内容冲突进入 DLQ。
6. 原始事件幂等落地；解析失败的原始 Kafka 消息另存 `iot_traffic_raw_message_quarantine`，RawEvent/RawQuarantine sinks 均在 checkpoint snapshot 前 flush/commit；新增 DDL `003_iot_traffic_raw_message_quarantine.sql`。
7. `zdata_trail_fitting` 最新行映射，`trailpoints` 写成 text[]。
8. `zdata_trail_fitting_version` 不可变历史版本 sink；不分区 UUID registry 保证 version_uuid 全局唯一；content_hash 冲突检测。
9. Raw/version/latest JDBC sinks 批量 500 行/5 秒 flush，并在 checkpoint 前 flush。
10. Redis `dev_post`、`gantry_ip`、`station_ip` 快照广播和轨迹点位置富集；支持 Redis Cluster。
11. Redis 活跃轨迹副本、独立 liveVersionNo CAS、7 天 TTL。
12. 解析失败、重复身份冲突、状态溢出写 Kafka DLQ。
13. GitHub Actions CI、手动 Flink REST staging 部署、负载生成、E2E 校验和 k6 压测脚本。

## 字典映射依据

读取 API 已有 JSON Redis keys：`dev_post`（rawCode -> ZdataLocationDict）、`gantry_ip`（id/gantryCode aliases）、`station_ip`（ip/tollCode aliases）。每 60 秒轮询变化并通过 Broadcast State 替换快照，不在每条事件上访问 Redis。轨迹点补充 standardCode、devCode/devName、lon/lat、roadCode、sectionCode、direction、pileno、locationFlag、gantryIpBO/stationIpBO。无匹配字典时标记 locationFlag=0，原始事件继续入库。

## 来源映射（仍需以数据说明文档最终核验）

| stateType | 逻辑来源表 | 事件时间 |
|---|---|---|
| BorderWeighingCapture | ods_szdn_province_border_vehicle_weight_newstructure | checkTime / checkTimeUnix |
| GantryCapture | ods_rt_szdn_snapshot_flow_addcode | snapshottime |
| ProvCapture | ods_rt_szdn_snapshot_flow_provcapture_addcode | head/side/tail capture time（优先级待确认） |
| ServiceAreaCapture | 未确认（候选 ods_cxzt_fwqclls） | crosstime（候选字段） |
| StationCapture | ods_rt_szdn_snapshot_flow_stationcapture_addcode | snapshottime |
| FeeRecord | ods_lwzxsfsj_fee_records_01 | transtime |
| FeeStationEnter | ods_lwzxsfsj_fee_station_enter_01 | entime |
| FeeStationExit | ods_lwzxsfsj_fee_station_exit_01 | extime |

每辆模拟车产生 20 条消息：1 入口、1 出口、8 收费流水、6 门架抓拍，以及省界称重、省界抓拍、服务区抓拍、收费站抓拍各 1 条。1,000 万辆车约产生 2 亿条 Kafka 事件，各逻辑来源至少 1,000 万条。

**来源依据与关键缺口：** 已在仓库根目录找到并复核 `车辆轨迹数据说明文档2.txt`、Flink 独立架构 v2、Flink 开发 Spec v2、Backend 查询/导出 Spec 和 8 亿级查询架构。另核对 `car-monit-backend/docs/IoTDA部署与接入说明.md`：现有 IoTDA/Consumer topic 为 `ods-rt-szdn-snapshot-flow`，信封为 `{operationType,data}`，它是旧门架抓拍通道，不代表八类统一数据流。Flink 已支持 `KAFKA_RAW_TOPICS` 多 topic 订阅；生产仍需将八类设备规则统一转发到 `device-raw-data`，或在迁移期并行订阅旧 topic。ServiceAreaCapture 在数据说明和 Spec 中仍为 `/` / 未提供，`ods_cxzt_fwqclls` 只是表结构文档中的候选服务区车辆流水表，尚未与真实 IoTDA payload 对齐。当前 raw landing 保存带 source_table 标签的完整 JSON，没有把 payload 再映射写入七张已确认来源业务表；ServiceAreaCapture 的候选表 ods_cxzt_fwqclls 尚未与真实 IoTDA 消息契约核验。必须确认由 IoTDA 接入服务继续写，还是新增逐表 JDBC sink，不能把 landing 计数冒充业务表入库数。

## 独立架构判断

- `zdata_trail_tracks` 已废弃；只使用 `zdata_trail_fitting`。
- `trailpoints` 是 text[]，不能按 JSONB 或单个 text 写。
- `trajectory_id` 使用稳定 cid；version_no 按实际内容变更递增；version_uuid 确定性生成；不分区 UUID registry 保证全局唯一；相同版本键内容不同则失败，不静默覆盖。
- keyed state TTL 30 天，最多 10,000 个事件，按 eventId/pointUuid 双键去重；60 秒重试最多持续 7 天，状态溢出 DLQ。
- 只有入口和出口证据齐全才写 fitting 表；不伪造 extime。
- 默认去除 plateRaw 的 `_0` 后缀作为 plateKey；拟合主表的 envehicleid/exvehicleid 和 trailpoints.platenumber 统一使用归一车牌，同时保留原始 plateRaw 便于追溯；颜色是否参与身份需要业务确认。
- Flink checkpoint + JDBC/Redis 不是分布式事务；raw sink checkpoint 前提交，两个轨迹 sink 幂等重放，Redis liveVersionNo 防止跨行程旧快照覆盖。
- Redis 字典对象只在 Broadcast State 存一份，不复制到每条 keyed event，避免 RocksDB state 膨胀。
- Flink 1.13.2/Scala 2.11 是兼容 Java 8 的过渡基线，长期生产应升级。

## 2026-12-02 复核与修正

- 核心验证提交：车牌归一化/轨迹点 JSON 测试 `48f0833`（CI run `46788023379` success）；模拟器源表 ID 长度修正 `5e64638`（CI run `46788247032` success）；可重放 SIM_BASE_TIME `b98fb5d`（CI run `46788339631` success）；多 topic 订阅 `72c9214`（CI run `46788788441` success）；key-only DELETE 安全归档 `1f8d47e`（CI run `46788858402` success）；全局 eventId 去重 `89b39be`（CI run `46789024282` success）。服务区字段修正提交 `9ec6a54` 的 CI run `46787617802` success；crosstime fallback 提交 `1308699` 的 CI run `46787731829` success。
- 近期 GitHub Actions Flink CI：run `46786267035`、`46786675515`、`46786799188`、`46787158960`、`46787357043` 均 success；服务区字段与仿真器测试提交 `9ec6a54` 的 CI run `46787617802` success。一次中间 CI（run `46787564734`）因新增测试 JSON fixture 转义错误失败，已修复并由后续 run 验证通过。CI 只执行 `mvn clean verify`，不代表 Kafka/Flink/Redis/GaussDB 实机链路通过。
- Flink CI 的 path filter 已覆盖 Flink 服务代码及 Flink CI/CD workflow 文件，避免仅修改 E2E workflow 时不触发验证；包含行程边界与 E2E workflow 修正的 CI run `46787158960` success；定时器优化核心代码提交 `cb7a3de` 的 CI run `46787357043` success。CI 通过只证明 Maven 编译和自动化单测，不代表实机链路通过。
- 行程边界修正后，下一次 FeeStationEnter 到达会触发旧行程收尾；旧行程若只有 FeeStationExit 事件，则从该事件携带的 `entime` 提取入口时间作为边界证据。
- 新增手动触发的 `flink-e2e.yml` 真实环境验证流水线：要求配置 Kafka、Flink REST/job ID、GaussDB 凭据和 001/002/003 DDL；执行仿真生产并对 raw（至少 20 条/车）、8 类事件、7 类已确认物理来源标签、ServiceArea 未映射隔离、latest、immutable version、UUID registry join、trailpoints（至少 3 点）及 raw quarantine（本批应为 0）做对账。可选配置 API_QUERY_URL，或 SNAPSHOTFLOW_URL/FEERECORDS_URL/CAR_TRACK_URL 及认证信息，k6 并发压测三个查询接口。未配置环境 secrets 前不宣称已实机运行。
- 修正轨迹持久化发布时机：事件到达后立即更新 Redis live state；GaussDB 拟合版本延迟到同一车牌连续 60 秒无新事件后发布，避免在收费出口事件到达瞬间就发布、随后才到的乱序点只能形成过多修订版本。持续到达的事件会顺延静默截止时间。
- 修正行程边界：新收费站入口到达时，先尝试持久化上一段已有完整入口/出口证据的轨迹，再切换到新行程状态；若只有收费站出口记录，则从出口记录的 `entime` 恢复入口边界。7 天断链同样先收尾旧状态。增加当前行程时间下界，超出在线乱序容忍范围的旧事件进入 DLQ/backfill，不得串入新行程。
- 定时器资源优化：不再为每个活跃车牌持续创建 60 秒定时器；只有收到 FeeStationExit 后才启动 60 秒静默窗口和缺失关联重试。完整轨迹发布后取消 retry timer；未完成但有出口证据的状态才每 60 秒重试，最多 7 天。这样避免 10M 车牌规模下无意义的千万级周期定时器。
- 修正仿真器事件身份：每次启动默认生成独立 `SIM_RUN_ID` 和 `SIM_BASE_TIME`；要精确重放同一批事件时必须同时设置相同两者。仿真 payload 中的 receivedtime/load_time 改为相对事件时间生成，避免同一 eventId/pointUuid 重放时内容哈希冲突；物理来源表 big_id/datauuid 使用 32 位稳定 sourceId，符合 varchar(50) 限制。
- 修正 parser 对标准事件根节点 `sourceKey` 的读取：原先只从 payload 的 `big_id/datauuid/guid/id/passid/cid` 推导，仿真器写入的 root sourceKey 会丢失；现在优先读取根节点稳定 sourceKey，供原始事件对账和重放追踪。
- 新增全局 `EventDedupFunction`：按 sourceSystem+stateType+eventId 做 7 天 TTL 去重；同 ID 同业务内容丢弃重复，同 ID 不同业务内容进入 DLQ。指纹忽略 `receivedtime/load_time` 等摄取元数据，但包含 sourceKey、plateRaw/plateKey、业务时间、pointUuid、locationCode/locationId、direction 及规范化 payload；车牌状态内保留 pointUuid/eventId 双键兜底。
- 修正车牌身份一致性：收费流水 `vehicleplate/identifyvehicleid` 的颜色后缀（如 `_0`）只保留在原始 `plateRaw`，拟合主表 `envehicleid/exvehicleid` 和轨迹点 `platenumber` 统一使用归一化 `plateKey`，同时在点 JSON 中保留 `plateRaw`。新增单测验证 `text[]` 中的 JSON 内容。
- E2E workflow 为每次 GitHub run 使用独立车牌前缀，按 run_id 隔离 raw、latest 和 version 对账，避免历史压测批次污染当前验收。
- 复核仓库 `5.表结构说明` 中的八类来源表 DDL，及 `zdata_trail_fitting` 样例：轨迹点数组为 text[]，元素是独立 JSON；收费站入口/出口表包含入口、出口关键字段。本轮已直接读取 `车辆轨迹数据说明文档2.txt`：ServiceAreaCapture 来源表明确为 `/`；同时在 `5.表结构说明` 发现候选服务区车辆流水表 `ods_cxzt_fwqclls`，字段 `plateno/crosstime`。由于原始轨迹说明和 Flink Spec 均未确认其与 IoTDA ServiceAreaCapture 消息的对应关系，代码保持 UNMAPPED 占位；下一步需要真实 IoTDA ServiceAreaCapture payload 样例确认。

## 尚未完成（不可宣称实机通过）

当前执行环境没有 Docker 和 Maven CLI，也没有可访问的 Kafka/Flink/Redis/openGauss staging 凭据；已通过 GitHub Actions Maven CI，但不能在本会话中启动真实服务或执行手动 E2E。

1. 逐字段把 raw payload 写回每张既有来源业务表，或确认上游接入/CDC 已负责；raw event/quarantine landing 不等于七张业务表已写入。
2. openGauss 6.0 正式驱动、text[] 绑定、分区 DDL、ON CONFLICT 和 cid 并发幂等实测；当前新增 raw/version 表只有 p_default 兜底分区，生产必须补日/月分区滚动维护。
3. Kafka/Flink/Redis/GaussDB 实机启动、checkpoint kill/recovery、重复消费和全量对账；当前 RawQuarantineSink 已加入 checkpoint flush，但尚无真实故障注入测试。
4. 每张既有来源表及 fitting 表千万级真实落库、API k6 压测和性能基线。
5. CDC UPDATE/DELETE correction/retract、历史回放、ES CDC 投影和人工修复工作流；当前 UPDATE/DELETE（包括只有 big_id 的 DELETE）已归档并路由 correction DLQ，但尚未执行轨迹撤销/重算。
6. staging secrets 配置及一次真实 Flink REST 部署演练。
7. 获取真实 IoTDA 八类消息样例，重点确认 ServiceAreaCapture 候选表、ProvCapture 时间字段优先级、车牌颜色码规则及多 Topic 去重键。

## 验证脚本

- `scripts/generate-load.ps1 -Vehicles 10000000 -PlatePrefix 赣Z`：约 2 亿事件。
- `scripts/verify-pipeline.ps1 -Vehicles 1000`：需先执行 001/002 DDL 并启动 Kafka/Flink/Redis/GaussDB。
- `scripts/k6-trail-query.js`：支持 snapshotflow、feeRecords、carTrack 三个独立 URL，可分别配置 GET/POST、body、QPS、duration 和 Authorization；未提供端点时可用 API_QUERY_URL 单接口模式。

## 下一步

A. 配置 staging secrets 并真实运行手动 E2E；B. 获取 IoTDA 八类真实 payload，确认 ServiceAreaCapture 候选表和 ProvCapture 时间字段；C. openGauss 6.0 DDL/驱动/分区滚动维护实测；D. 明确七张来源业务表由现有 IoTDA consumer 写入还是新增 JDBC sink；E. 完成 UPDATE/DELETE correction/retract/backfill 和 ES CDC 一致性；F. 逐步扩大 1,000 / 10 万 / 100 万 / 千万级负载；G. 灰度部署、回滚和持续对账。


## 2026-12-02 后续推进：openGauss 分区运维脚本

- 复核了当前真实 DDL：`iot_traffic_raw_event.event_day` 为 DATE 分区键，`zdata_trail_fitting_version.extime` 为 TIMESTAMP 分区键；两表当前仅有 `p_default`，此前 runbook 已明确不能长期依赖默认分区。
- 新增 `car-monit-flink/scripts/New-OpenGaussPartitionSql.ps1`：`Bootstrap` 模式将现有默认分区切为历史 catch-up 分区并预建未来月分区；`Extend` 模式按月从默认分区切出刚结束月份。脚本仅生成 SQL，不接触数据库凭据，也不自动执行。
- Runbook 已增加首次初始化、每月滚动、维护窗口、数据重分布/WAL 风险及执行后核查说明。SQL 采用 openGauss 6.0 文档定义的 RANGE 分区 SPLIT 语法；必须先在目标 6.0.x staging 演练。
- 本次未执行生成器或数据库 SQL：当前会话没有 PowerShell/openGauss staging 实例及数据库凭据；不能把脚本存在等同于分区实测通过。


- 分区脚本复核：修正 Extend 边界，使其在每月运行时向预建窗口末端追加一个月（默认 `下月月初 + MonthsAhead`），避免在 Bootstrap 已预建月份时重复切分已存在边界。
- 分区脚本提交 `bca5529` 的 Flink CI run `46823426261` 已完成，结果 `success`（Maven `clean verify`）。该 CI 不执行 PowerShell 生成器，也不连接 openGauss；因此仅证明仓库 Java 模块未受影响，脚本解析与分区 SQL 仍待 PowerShell/openGauss staging 验证。


## 2026-12-02 后端来源表写入责任审计

- 新增 `docs/source-table-ingestion-audit.md`，直接检查 `kai-cn/car-monit-backend/master` 的 Kafka consumer package：只有 `SnapshotFlowKafkaConsumerV2` 的 `@KafkaListener` 处于启用状态，订阅旧门架 topic `ods-rt-szdn-snapshot-flow`，写 `ods_rt_szdn_snapshot_flow_addcode` 并更新 ES；`SnapshotFlowKafkaConsumer` 和两类 Debezium consumer 的 listener 注解均被注释。
- `OdsLwzxsfsjFeeRecords01ServiceImpl` 是普通 CRUD Service，不是 Kafka ingestion consumer；已检查的 consumer package 没有 FeeRecord、FeeStationEnter/Exit、省界称重、省界抓拍、收费站抓拍、服务区抓拍的对应活动消费者。
- 结论：当前可证实的上游写入路径只有门架抓拍。不能假设其余六张源流水表会被现有 backend 自动写入；也不能在未确定 writer ownership 前贸然增加第二个 Flink writer。下一阶段需核对外部 IoTDA 规则/CDC/部署，若确无 writer，再按每张表真实 DDL 和 payload 契约建设幂等 JDBC sink。
- 该审计仅覆盖公开仓库 `master` 源码，不排除仓库外的 IoTDA 规则、CDC connector 或其他部署。


## 2026-12-02 模拟器源表字段对齐复核

- 逐表抽取 `5.表结构说明` 的真实列定义，确认七类来源表的主键策略并不一致：门架抓拍和收费流水/收费站出口使用业务 big_id；省界称重、省界抓拍、收费站抓拍、收费站入口使用序列或数据uuid字段；省界称重/抓拍/收费站抓拍/收费站入口并非都存在主键约束。
- 修正模拟器源 payload：省界称重改为实际 `datauuid` 字段并补充 `dataSource/dataType/axleNum/vehicleWeight/limitWeight/load_time`；收费站入口补 `id/passid/cid/vehicleid/receivetime/load_time` 等真实列；收费站出口补 `id/cid/passid/fee/payfee/transfee/receivetime/load_time`。
- 此变更只使 Kafka 模拟消息更贴近原表列契约，不代表原始表 JDBC 入库已经实现。真实来源表写入必须在明确 writer ownership 后另行实现；避免 Flink 和 backend 双写冲突。


## 2026-12-02 真实来源表 DDL 契约

- 新增 `docs/source-table-ddl-contract.md`，依据仓库 `5.表结构说明` 对七类确认来源表抽取物理字段、主键/序列策略和事件时间列，并单独记录服务区候选表 `ods_cxzt_fwqclls`。
- 进一步修正 `TrafficSimulatorProducer` 的省界抓拍消息，补齐实际表中的 `datasource`、`platenumber`、head/side/tail capture time 及 Unix 秒字段；此前已补充省界称重 `datauuid` 和收费站进出口源表字段。
- 明确：模拟器仍只写 Kafka；尚未创建七张来源表的 Flink JDBC sink。由于多表无唯一约束、主键策略各异，若获批由 Flink 负责写入，必须通过同一事务中的幂等 ledger + 源表插入来避免重放重复；上线前必须确认现有写入 owner，禁止未经协调双写。
- 本轮变更等待 CI 对应 `ead28d7` 验证；E2E 和 openGauss 真实 catalog 仍未连接执行。

- 新增 `TrafficSimulatorProducer.requiredSourceFields/validateSourcePayload`，每条消息发送 Kafka 前强制校验其来源表物理字段契约；新增 `TrafficSimulatorSourceContractTest` 覆盖八类事件字段契约、缺字段拒绝和未知类型拒绝。该校验只验证模拟消息结构，不代替数据库写入验证。

- CI 修复记录：第一次提交时源码行尾误写入字面量 `\\n`，导致 `TrafficSimulatorProducer.java` 编译失败（run `46826936984` / `46826975861`）。已修正为真实换行；后续 run `46827011218` 在 Java 8 下执行 `mvn clean verify` 成功，包含新增的 `TrafficSimulatorSourceContractTest`。当前 CI success 仅覆盖构建和单测，不代表连接真实 Kafka/openGauss 的 E2E 完成。


## 2026-12-02 staging-only 原始来源表写入链路

- 新增 `SimulatorSourceTableSink`：只接受 `sourceSystem=IOTDA_SIMULATOR`，按固定白名单写入七张已确认物理来源表；服务区事件明确排除。字段类型从 openGauss JDBC `DatabaseMetaData` 读取，缺表/缺列/必填字段缺失会失败关闭，不动态拼接不可信 payload 字段。
- 新增 `004_iot_simulator_source_write_ledger.sql`，使用 `(source_system,state_type,event_id)` 主键；ledger 和原表写入在同一数据库事务中提交，500 条批量 flush，并在 Flink checkpoint 前 flush。用于隔离 staging 的 Kafka 模拟器重放幂等，不改变生产 IoTDA writer。
- Flink 作业通过 `SIMULATOR_SOURCE_TABLE_SINK_ENABLED` 显式开启，并强制要求 `SIMULATOR_SOURCE_TABLE_SINK_MODE=STAGING` 与 `SIMULATOR_SOURCE_TABLE_SINK_ACK=I_UNDERSTAND_STAGING_ONLY`。仅筛选模拟器 INSERT 事件；默认关闭。
- Runbook 新增 DDL/环境变量/安全限制和七张表预期行数；E2E workflow 增加可选 `verify_source_tables` 输入，逐表对账（门架 6N、省界称重 N、省界抓拍 N、收费站抓拍 N、收费流水 8N、收费站入口 N、收费站出口 N，ledger 19N）。
- 重要边界：这是一条显式 opt-in 的 staging simulator sink，不是生产 IoTDA 来源表 owner 的替代品。必须在隔离 staging 数据库应用 DDL 004，并重启 Flink job 开启变量后，才能运行物理来源表对账。

- CI 验证：source-table sink 与 checkpoint flush 的构建/单测 CI run `46827337715`、FlinK job wiring run `46827293162`、SQL DDL run `46827277343` 均 success；E2E workflow 增加可选七张来源表核对的 CI run `46827417572` success。以上仍不等于 staging E2E 已执行。


## 当前分支最新检查点（2026-12-02）

- 最新分支提交：`0d53ad77cde3aa2b701a5578e00215cc87b00e7f`（之后的文档进度提交仍需刷新 HEAD）。
- 已完成 staging-only 7 张来源表 JDBC sink、事务幂等 ledger、checkpoint flush、可选 E2E 逐表对账工作流；相关 Java/SQL/workflow CI runs `46827244276`、`46827277343`、`46827293162`、`46827337715`、`46827417572` 均 success。
- 分区 Extend 说明已明确：Bootstrap 执行当月不运行 Extend；从下一个自然月开始每月延伸一次。仍需目标 openGauss 6.0 staging 演练。
- 生产 IoTDA 写入责任仍未在仓库外确认；staging sink 只消费模拟器 sourceSystem，默认关闭，不可视为生产数据接入完成。


## 2026-12-02 JDBC timestamp timezone normalization

- 新增 `GaussDbTime`，统一解析 `Z`、显式 offset、无 offset 本地时间三种格式；无 offset 本地时间按 `Asia/Shanghai` 解释，所有 JDBC `setTimestamp` 均使用显式 Shanghai Calendar，避免依赖 TaskManager JVM 默认时区。
- 覆盖 raw event landing、latest `zdata_trail_fitting`、immutable version history 和 staging simulator source sink。
- 新增 `GaussDbTimeTest`：验证 `2026-12-02T10:00:00+08:00`、`2026-12-02T02:00:00Z`、`2026-12-02 10:00:00` 解析为同一 instant，并验证 JDBC Calendar 时区。
- 仍需在 openGauss 6.0 staging 上核验 timestamp without time zone 的最终显示值及分区边界；单元测试不替代 JDBC 实机验证。

- 时区修正 CI：首次重构时误删了 `SimulatorSourceTableSink` 的 flush/close 尾部，导致 `reached end of file while parsing`（run `46827899439`/`46827927586`）；已恢复方法并通过 run `46828013628`（Java 8 `mvn clean verify` success）。`GaussDbTimeTest` 和所有 JDBC sink 的 Asia/Shanghai Calendar 绑定均已纳入本次成功构建。

- 最终时区/来源 sink 修复 CI：`46828139305`（Asia/Shanghai timestamp binding + safe null binding）与 `46828144441`（来源表 batch result 检查）均 success。当前已通过 Java 8 `mvn clean verify` 的相关最新代码提交分别为 `c757b797` 和 `11d1568a`；后续只有文档提交，不改变已验证代码。

- 本次工作流结束时分支 HEAD：`11d1568a3f6769932ad420a23592fa45aae20a0c`。

- E2E workflow进一步自动化：当 `verify_source_tables=true` 时，GitHub Actions 在核验 Flink Job 前通过 `flink-staging` Environment 的 GaussDB 连接自动应用幂等 DDL 004；手工运行仍按 Runbook 执行。workflow CI run `46828257857` success。

- E2E workflow新增数值输入 `timeout_minutes`（默认 60，支持设置至 360）、`vehicles` 与 `wait_seconds`，可承载大规模 staging 批次；Runbook 记录 1,000/10,000 车辆 canary 后再上 10,000,000 车辆（约 2 亿 Kafka 事件、约 1.9 亿七类来源表行）的步骤与容量前置条件。尚未实际运行千万级批次。

- 大规模 E2E workflow 配置 CI run `46828512379` success；支持数值车辆数/等待秒数/最长 360 分钟超时。当前仍无实际 staging secrets、Kafka/Flink/GaussDB 实例，不能执行手工 workflow_dispatch；千万级数据量仍是待实测目标。
- 当前分支检查点 HEAD：`1c05600840ec44723368f444ec9789c33db26b12`。

- 模拟器测试加强：将实际 payload 生成抽取为可测试的 `buildPayload`，单测现在直接构造八类真实模拟消息并逐字段断言必填源表字段存在，不再仅测试字段清单本身。Java 8 Maven CI run `46828648114`（重构）和 `46828665680`（实际 payload 测试）均 success。
- 当前分支 HEAD：`1e33f1aa8f8b839be117790d610541d505b024a3`。

- 新增 `verify-source-table-contract.py`，CI 在 Maven 前解析真实 `5.表结构说明` DDL，与七类 simulator source sink 白名单逐列比对，校验 required 字段和 ServiceArea 未映射状态。GitHub CI run `46828765760` 的 DDL verifier 与 Java 8 Maven build/test 均 success。
- 当前分支代码提交 `94f191a8` 已通过上述 CI；本次检查时分支 HEAD：`94f191a84558ab7fb148cbbf8e7318e1a7f0752c`（后续进度文档提交不改动代码）。

- 真实 DDL 反向核查发现 `5.表结构说明` 中省界称重示例的 `dataSource` 值是 `ZdTrails:BorderWeighing`，而 parser 原先只识别 `BorderWeighingCapture`。已增加旧别名归一化及回归测试，防止旧 envelope 被识别为 UNKNOWN；修复 CI run `46828959112`（DDL contract verifier + Maven clean verify）success。
- 当前分支 HEAD：`a737f5eeb1324c17c34ebe3b1429d1f77a9df515`。

- DDL contract verifier进一步加强：同时校验 `TrafficEventParser` 的 eventType→physical table 映射与 `TrafficSimulatorProducer.requiredSourceFields` 对 sink 必填列的覆盖，防止 parser、producer、JDBC sink 三处映射漂移。CI run `46829100809` 的 Python DDL/parser/producer contract verifier 与 Java 8 Maven clean verify 均 success。

- BorderWeighing alias 回归测试进一步校验 sourceKey=`datauuid` 与 `checkTime` 的 +08:00 时间解析结果，CI run `46829228713`（DDL contract verifier + Java 8 Maven clean verify）success。


## 2026-12-02 本轮交接状态

- 最新 HEAD（本次交接）：`a6123c947bed936c186fa43c268ea447042e2d88`。
- 最新成功 CI：`46829228713`，包括 DDL/source mapping contract verifier 与 Java 8 Maven clean verify。
- 代码阶段已补齐：staging-only 七表 JDBC simulator sink、同事务幂等 ledger、checkpoint flush、时区统一、实际模拟 payload 字段测试、BorderWeighing 历史 datasource alias、DDL/parser/producer 自动一致性检查、可选大规模 E2E workflow。
- 尚未验收：实际 openGauss 6.0 catalog/DDL/driver、真实 Kafka/Flink/Redis/GaussDB E2E、七张表逐表数据对账、10M 车辆/约 200M Kafka events、k6 API 压测、生产 IoTDA 来源表 owner 与 ServiceAreaCapture 正式映射、UPDATE/DELETE correction/backfill、ES CDC。
- 需要 staging 环境的 GitHub Environment `flink-staging` secrets：`FLINK_REST_URL`、`FLINK_JOB_ID`、`KAFKA_BOOTSTRAP_SERVERS`、`GAUSSDB_HOST`、`GAUSSDB_PORT`、`GAUSSDB_DATABASE`、`GAUSSDB_USERNAME`、`GAUSSDB_PASSWORD`（可选 SSL 参数）；另需 Redis/Kafka/Flink JobManager/TaskManager 环境变量配置。不要把任何密码贴到聊天中。
- 若启用七表 staging 写入，先在隔离数据库应用 DDL 004，并让 Flink JobManager/TaskManager 设置 `SIMULATOR_SOURCE_TABLE_SINK_ENABLED=true`、`SIMULATOR_SOURCE_TABLE_SINK_MODE=STAGING`、`SIMULATOR_SOURCE_TABLE_SINK_ACK=I_UNDERSTAND_STAGING_ONLY` 后重启作业；再手动运行 `flink-e2e.yml`，设置 `verify_source_tables=true`。千万级批次先做 1k/10k canary。


## 2026-12-02 E2E 验收门槛加固

- 检查 `flink-e2e.yml` 发现 `verify_source_tables` 默认 false，且三个查询接口的 k6 URL 均为可选；这会允许一次仅验证 raw/trajectory 的 run 被误读为完整链路验收。
- 已调整 E2E 默认要求 `verify_source_tables=true`，新增 `require_api_load_test=true`，默认强制提供 snapshotflow、feeRecords、carTrack 三个独立端点；缺少任一端点会在压测前失败，不再以 generic API 代替三条真实查询接口。
- k6 增加 `checks` 成功率阈值，避免仅有 HTTP transport 成功但业务状态检查失败时仍然通过；HTTP 失败率与 p95 1.5s 阈值保留。
- 这是验收门槛代码修正，尚未执行 staging E2E；需要 GitHub Environment secrets、真实服务与作业配置。

- 加固 `scripts/verify-pipeline.ps1`：增加 `-VerifySourceTables` 显式开关，默认不会把 raw source labels 当作物理表入库；启用后逐一查询七张物理表及事务 ledger，按每车 6/1/1/1/8/1/1 行的最小期望值核对。所有 psql 查询均检查退出码并要求单一整数结果；新增拟合点数、完整轨迹类型、入口/出口时间、版本 UUID registry join、重复版本和 quarantine 检查。未启用物理表校验时输出明确 WARNING。
- 本轮 E2E 验收门槛修改提交 `46ec91a` 的 CI run `46861043675` 已成功（source DDL contract verifier + Java 8 Maven clean verify）。

## 2026-12-02 最新代码验证记录（本轮继续）

- 当前分支 HEAD：`c8c66deef3c46cc763c0190356ec33b9e3e6e409`。
- 前一检查点 `43ad60e` 与 CI run `46829228713` 对应提交 `73a847e` 的关系已通过 GitHub compare 核对：`73a847e` 是当前检查点历史中的祖先提交，因此该次 CI 可作为历史基线；但不代表本轮新提交通过。
- E2E 验收门槛修正提交 `46ec91a`：CI run `46861043675` success。
- 本轮 `verify-pipeline.ps1` 加固提交 `c8c66de`：CI run `46861275844` success，步骤包括 DDL/source mapping contract verifier 与 Java 8 Maven `clean verify`。
- 新增 `-VerifySourceTables` 后，验证脚本可以区分 raw source labels 与七张物理业务表实际行数；默认未打开时明确 warning，不再让 raw 标签数量被误读为物理源表持久化。
- 当前仍没有任何 `workflow_dispatch` 类型的 `flink-e2e.yml` 运行记录；未收到 staging 环境实测结果。E2E、k6 和 openGauss JDBC/DDL 不能标记通过。


## 2026-12-02 外部变量清单与 PowerShell CI 语法门禁

- 新增 `docs/flink-external-variables.md`，按 Flink Job、Kafka producer、Redis standalone/cluster、openGauss JDBC、staging-only source sink、GitHub Environment E2E Secrets 分类列出代码实际读取的变量、必需性、默认值和部署顺序。
- 新增 `car-monit-flink/deploy/env/flink-job.staging.example.env`，仅含示例地址与空凭据，不包含任何真实密钥；明确 staging-only sink 默认关闭。
- 通过遍历当前 Java 源码确认 FlinkTrailJob / TrafficSimulatorProducer 实际读取的环境变量；没有把尚未实现的 `CHECKPOINT_INTERVAL_MS`、`FLINK_PARALLELISM`、Kafka SASL/SSL 等写成可用配置。
- 发现既有 Flink CI 只执行 Python DDL verifier 和 Java Maven 构建，不解析 PowerShell 运维脚本。新增 PowerShell 7.4 Parser CI 步骤，解析 `car-monit-flink/scripts/*.ps1`，避免 Windows 运维脚本语法错误漏过 Linux Maven CI。
- 该步骤及变量模板提交后等待 GitHub Actions 验证；真实 staging secrets、服务地址和认证信息仍需环境管理员配置，不生成虚假凭据。


## 2026-12-02 部署产物运行时依赖审计

- 审查 `flink-deploy.yml` 后发现它只上传 shaded 应用 JAR；原 Maven 配置却把 Kafka Connector 和 RocksDB State Backend 标为 `provided`，因此无法保证上传的 JAR 自包含所需 connector/backend 类。若 Flink 集群未预装完全匹配的依赖，部署会在类加载阶段失败。
- 将 `flink-connector-kafka_2.11` 与 `flink-statebackend-rocksdb_2.11` 改为 runtime scope，让 shade 插件将组件类打入应用 JAR；Flink 核心 API/runtime 仍保持 provided，避免与集群核心类重复打包。
- 新增 CI artifact smoke test，检查最终 JAR 包含 `FlinkKafkaConsumer`、`RocksDBStateBackend`、Jedis 和 PostgreSQL Driver，并检查 Flink 核心 `ExecutionConfig` 未被打入。
- 本次改动提交后需等待 Maven/PowerShell/artifact CI 结果；尚未执行 Flink REST 部署或集群 classloader 实测。


- 打包依赖第一次调整 CI run `46864564552` 失败：`runtime` scope 虽会参与打包，但不进入 Maven compile classpath，导致 FlinkTrailJob 编译时找不到 Kafka Connector / RocksDB backend。PowerShell Parser 和 DDL verifier 均通过。已将两项依赖改为 `compile` scope，既可编译也可由 Shade 打包；等待后续 CI 验证。


- 修复依赖 scope 后的后续提交需补齐 artifact smoke test：先前一次 Git tree 构造以旧 tree 为 base，未保留 JAR smoke 检查段落和变量目录附录；现以当前 HEAD tree 为 base 重新补入，避免覆盖分支已有改动。


- JAR smoke test首次执行（run `46864886515`）因 workflow shell 中 grep 正则的引号/锚点被写坏而失败；Maven build 与 PowerShell parser 实际成功。已将检查改为不依赖单引号和正则锚点的 `grep -Fq` 固定字符串匹配，等待 CI 重跑。

## 2026-12-02 外部变量与部署 JAR 验证结果

- 外部变量目录与 staging env 示例已提交；逐项核对 E2E workflow 的 25 个 `secrets.*` 引用，均已在 `docs/flink-external-variables.md` 文档化，无遗漏。
- CI run `46864348411` success：三个 PowerShell 运维脚本均由 PowerShell 7.4 Parser 成功解析，Maven clean verify success。
- CI run `46864737317` success：将 Kafka Connector 与 RocksDB State Backend 依赖改为 compile scope 后，Java 8 Maven clean verify success。
- CI run `46865065256` success：DDL/source mapping verifier、PowerShell Parser、Java 8 Maven clean verify、最终 shaded JAR 运行时类检查全部 success。JAR 已验证包含 FlinkKafkaConsumer、RocksDBStateBackend、Jedis、PostgreSQL Driver，且未重复打包 Flink 核心 ExecutionConfig。
- 中间失败记录：`46864564552` 为 runtime scope 不进入编译 classpath；`46864886515` 为 shell grep 引号错误。两项均已修复并由后续 run 覆盖验证。
- 当前分支检查点：`18fea3c4a8a8ae7040302918874e2559590c6b3a`；本段记录提交后会更新 HEAD。
- 当前 GitHub Actions `workflow_dispatch` 查询未发现 Flink E2E 手动运行记录；尚无 staging E2E/k6 实测结果。
