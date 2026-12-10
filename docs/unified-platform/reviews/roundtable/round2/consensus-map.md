# Round 2 共识地图（A/B/C 交叉审核汇总）

- 日期：2026-12-10
- 输入：`round1/A-architecture-review.md`、`round1/B-spec-review.md`、`round1/C-redteam-review.md`、`round2/A-cross-review.md`、`round2/B-cross-review.md`、`round2/C-cross-review.md`
- 规则：至少 2/3 同意且证据可复核，才进入 v0.2 的 P0；有分歧的降级/待定项单列。

## 1. 三方共识 P0（进入 v0.2）

| 共识 ID | 问题 | 共识度 | 关键证据 | v0.2 必须回答 |
|---|---|---|---|---|
| C-P0-1 | 用户级 AuthN/AuthZ 缺失；`/base/**`、`/api/v1/portal/**`、`/api/v1/large/sync/**` 未受保护；UUM/Backend JWT/API 内部 token 三套身份不连通 | 3/3 | `InternalEndpointGuardConfig.java:15-26,59`；`TrafficApiHttpClient.java:47-79`；Portal `SsoController.java:102`、`PermissionServiceImpl.java:57,62,212`；API 无 Spring Security/JWT（`auth-search.txt`） | 身份桥（UUM→BFF JWT→API）、claims schema、org scope 求交、缓存 permVersion、现有端点保护基线、越权测试 |
| C-P0-2 | 现有 `ods_raw_event_archive` 不能承载 Spec 的 Bronze：与 ODS 同事务、`event_id` 主键 + `ON CONFLICT DO NOTHING` 丢 UPDATE、DELETE 被解析器拒绝、无分区/保留/`source_version`/`payload_hash`、`plate_raw` 明文 | 3/3 | `RawOdsJdbcSink.java:123-135,238-241,340-352`；`02-trail-tables.sql:77-92`；`EnvelopeParser.java:111-115,169-173`；`PayloadHash` 全仓无命中 | 归档权威 ADR、Bronze append-only 复合键、DELETE tombstone、分区/保留、明文分级/加密、Kafka/DB/Iceberg 三路对账 |
| C-P0-3 | Backend 不是“只经 API 的管理端”：存在 Kafka 消费、MySQL ODS 分表、独立 ES 写入、软删 `zdata_trail_fitting`、分区维护；与 Spec 的 Backend 职责冲突 | 3/3 | `SnapshotFlowKafkaConsumerV2.java:43,88-91,227,241,251`；`application.yml:310-360`；`ZdataTrailFittingMapper.xml:85-94`；`PartitionMaintenanceTask.java:34-48` | As-Is 数据所有权矩阵（表/Topic/索引 × 写者/读者/DDL/保留/Owner）、“Backend 去写化”清单与顺序、单一写入者证明 |
| C-P0-4 | `plateKey`/HMAC 与现有 `cid`、ES `_id`、Redis key、Kafka 分区键不兼容；`cid` 依赖首事件到达顺序，批量重算不能稳定复现 | 3/3 | `PlateNormalizer.java:69`；`Hashing.java:83-84`；`SearchDocumentMapper.java:125-126`；`BulkRequestBuilder.java:20-32`；`RedisLiveTrailSink.java:110`；`TrailAggregateFunction.java:225-233,268-278` | 双键模型（在线 plateGroupKey/cid 不变；湖仓 plateToken 独立）、keyVersion/双读、cid 保持与 trajectoryId 方案、ES/Redis/分区键迁移 |
| C-P0-5 | Portal 迁移覆盖不足：452 端口中约 301 条无处置结论；新 metrics API 无完整 schema/分页/错误体/幂等/缓存键/新鲜度，且与旧裸 JSON 路由冲突 | 3/3（C 要求改为风险分级，不是“452 缺一不可”） | `endpoints.csv`/`counts.txt`；`03:41-56,85-102,106-146,164-179`；`BigScreenStatsV3Controller.java:36-88`；`TrafficApiClient.java:56-64,358-420` | 452 行处置矩阵（MIGRATE/ADAPT/KEEP/DEPRECATE/OUT_OF_SCOPE + Owner/阶段/开关/契约测试）；OpenAPI/数据 schema/分页/错误体/幂等/缓存键/新鲜度；旧路由冻结 |
| C-P0-6 | 指标字典与双跑阈值缺失：约 160 个指标语义端点、仅 9 个 Gold 主题；旧口径单位/分母/硬编码未入册，双跑只有原则没有数值 | 3/3 | `02:224-236`；`03:229,236`；`TollCloudServiceImpl.java:60-72`；`ServiceCloudServiceImpl.java:66-72,113-125`；`BigScreenController.java:856-874`；`TollCloudController.java:56-83` | Metric Registry（旧公式/单位/分子分母/去重/时区/近似/阈值/Owner/version）；双跑阈值矩阵与固定样本；业务签字 |
| C-P0-7 | ES 主路径未启用且重建/对账不可证明：默认 `engine=legacy`、`sync.enabled=false`、`reconcile=false`、`auto-create/attach-ilm=false`；回灌与在线事件版本域不一致，对账只比 count | 3/3 | `application.yml:218,222,323,351,364-365`；`docs/flink/10:1243`；`EsBulkIndexer.java` vs `BulkRequestBuilder.java`；`TrafficReconciliationService.java:305-338` | ES 启用门禁（bootstrap→回灌→activate→对账）、版本域、重建 Runbook、内容级对账（payload_hash 抽样） |
| C-P0-8 | 生产可运维性门禁缺失：API 多实例与 27 个无分布式锁 `@Scheduled` 冲突；导出任务内存/本地临时文件/API 侧无审批；迁移开关名与现有 `FeatureSwitchService` 不一致 | 2/3~3/3 | 27 处 `@Scheduled`（grep）；`ExportTaskService.java:92,712-725`；`application.yml:371-375`；`FeatureSwitchService.java:36-145`；`ops-runbook-v3.md:27-52` | 调度与 worker 分离/leader election；导出持久化+对象存储+签名下载+审批/审计；统一开关注册表与回滚命令；M5 退出条件 |

## 2. 有分歧、v0.2 降级为 P1/待定

| ID | 问题 | 分歧 | 当前处置 |
|---|---|---|---|
| D-01 | `BillionLevelQueryService.archiveColdData` 冷热搬移 | A Round1 P0；C 核验“无调用方”，降 P2；A Round2 接受 P1 | P1：冻结/删除该能力；若保留，必须同时提供归档读路径与幂等/分批 |
| D-02 | 多语言实现（Go/Python/Rust/C++/C#/Kotlin） | A Round1 P0；C/B 认为无生产部署证据，降 P1；A Round2 接受 P1 | P1：ADR 明确 Java 权威；部署清单确认；behavior-spec parity 门禁 |
| D-03 | Backend `PartitionMaintenanceTask` | A 认为与 Flink 重复维护分区；但 Backend 主数据源是 MySQL，任务用 PG 方言，可能根本不工作 | P1：确认是否启用；若无效则删除/标注；若有效则纳入数据所有权矩阵 |
| D-04 | `trailtype` “Spec 过时” | 既有报告 P0-04；C 认为 Spec 已引用冲突文档，问题是漏引 `TrailTypePolicy` 与旧字段迁移；B 认为需重述 | P1 文档缺口 + P0 迁移缺口（旧字段写入/回填/业务签字）；保留 `TrailTypePolicy` 引用 |
| D-05 | `eventId` 是否未对齐 | 既有 P2-03；B 认为格式已对齐（`IOTDA:{stateType}:{sourceKey}`）；A 认为字面不一致 | 撤销“未对齐”P2；改为 P2“sourceSystem 硬编码/跨源前缀注册” |
| D-06 | `cid` 是否用于 ES `_id` | B 曾认为无证据；A 在 Round2 用 `SearchDocumentMapper.docId`/`BulkRequestBuilder` 证明有 | 采纳 A：cid 进入 ES `_id`；B 已撤回 |
| D-07 | 导出审批 | C 原 P1“API 无审批”；后自纠 Backend 有 `export-approval` 但默认关闭，API 侧确无 | P1：API 导出补审批/持久化；Backend 审批开关状态纳入验收 |
| D-08 | Backend 是否允许 legacy SQL | 01:149 禁止；03:214 允许 hybrid；代码 `BigScreenStatsService.java:73-79,94-116` 直查本地库 | P1：明确“本地业务库”与“API 事实库”边界，给退出标准；不得含糊 |
| D-09 | Flink 状态后端/checkpoint | 代码默认 hashmap/本地 file checkpoint；Spec 04 按 RocksDB/HA 设计容量 | P1：生产 BOM 强制 RocksDB + 对象存储/HDFS checkpoint；状态丢失后的 cid 规则 |
| D-10 | 容量数字 | A 指出日均 93–116 条/s、高峰 231–347 条/s 与 5k–10k/s 目标差 14–86 倍，不是 2×/5× | P1：统一“日均/高峰/突发/单组件压测上限”口径与倍率 |

## 3. 已撤回/修正的断言

- 既有 P2-03“eventId 未对齐”：撤销，改为 `sourceSystem` 硬编码/跨源前缀注册。
- 既有 P0-03 “cid 用作 ES `_id`”曾被 B 质疑；A 提供 `SearchDocumentMapper.docId` 证据，维持。
- 既有 P1-09“没有迁移开关”：部分错误；Backend 已有 `FeatureSwitchService`/`GraySwitchProperties`，问题是 Spec 未引用、名称不一致、未覆盖 Portal/API 新指标。
- 既有 P0-04“Spec 描述过时”：部分过度；改为“漏引现有策略 + 迁移缺口”。
- A Round1 P0-3（冷热搬移）：因无调用方降 P1。
- A Round1 P0-6（多语言）：因无生产部署证据降 P1。
- C Round1“导出无审批”：Backend 有审批实现但默认关闭；API 侧确无，保留 P1。

## 4. v0.2 的最小交付形态

1. **架构 v0.2**：As-Is 数据所有权矩阵 + 目标职责 + 在线/归档/湖仓数据流 + 身份桥 + 部署/容量/SLO/DR + 实施顺序（Backend 去写化前置）。
2. **Spec v0.2**：452 行处置矩阵 + OpenAPI/错误体/分页/幂等/缓存键 + 字段映射 + 归档/Bronze 契约 + Metric Registry + 双跑阈值 + 开关注册表/Runbook。
3. **验收 v0.2**：C-P0-1..8 的关闭标准 + MVE/故障注入 + 三路对账 + 业务签字。

## 5. Round 3 任务分配

- A：起草 `round3/architecture-v0.2.md`。
- B：起草 `round3/spec-v0.2.md`。
- C：待 A/B 完成后，红队审核两份草稿，写 `round3/redteam-review-v0.2.md`，给出阻断项与 MVE。
- A/B 根据 C 意见修订；C 复核；Round 4 三方投票。
