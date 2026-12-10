# B · Round 2 交叉审核报告

> 环境重置后重建（等价版）。保留 2026-12-10 前 Round 2 的结论与证据；未改动源码。

- 角色：独立会话 B（Spec/接口迁移）
- 输入：A-architecture-review.md、C-redteam-review.md、B-spec-review.md、00-process.md、Spec 01–05、三仓代码与 EVIDENCE-INDEX
- 方法：只对可复核的代码/DDL/配置行下结论；未连接生产，未执行压测。缩写：`EP`=endpoints.csv，`S02/S03/S04`=Spec 02/03/04，`API/`、`BE/`、`PT/`=三仓根目录。

## 1. 共识（按主题合并）

1. **设计方向可保留，v0.1 不能进生产实施。** 三方都认为职责分层、在线/归档解耦、ES/Redis 投影定位正确；分歧只在“问题定级与范围”。
2. **原始归档是最可能失败的地基。** 我与 C 都确认：`ods_raw_event_archive` 以 `event_id` 为主键、`ON CONFLICT DO NOTHING`（API/car-monit-flink/deploy/sql/02-trail-tables.sql:77-91；RawOdsJdbcSink.java:127-130），UPDATE 丢修订；DELETE 在解析器就被拒绝（EnvelopeParser.java:111-115），归档 sink 在解析器之后（TrailPipelineJob.java:106-135），**墓碑根本到不了归档**。A 补充“归档与 ODS 同事务、无分区/无 TTL”也成立（RawOdsJdbcSink.java:238-241,340-352）。三方一致：现有归档不能直接当 Bronze 权威。
3. **鉴权不是“新接口未来风险”，是现有面风险。** C 的 `/base/**` 无鉴权（InternalEndpointGuardConfig.java:59 只拦 `/api/v3/**`、`/api/v1/large/export/**`）与我 Round 1 的“新 `/portal/**` 裸奔”是同一根因；A 指出 Backend 丢弃用户身份（TrafficApiHttpClient.java:47-79），三方一致。
4. **plateKey/HMAC 与 cid 兼容是 P0。** 在线 `plateKey` 是规范化车牌（PlateNormalizer.java:69），`cid=md5(plateKey|firstPointUuid)`（Hashing.java:82-85），且 cid 进入 ES `_id`（BulkRequestBuilder.java:20-23）、Redis key（RedisLiveTrailSink.java:110）、`zdata_trail_fitting` 的去重写入（TrailFittingJdbcSink.java:109）。C 补充“cid 无唯一约束”（03-indexes.sql:91-94）也成立。
5. **指标字典与双跑阈值缺失。** S02:224-234 只有 9 个 Gold 主题，S03:89-100 只有 10 个端点；旧口径存在硬编码（ServiceCloudServiceImpl.java:70-72）和分母/单位陷阱（BigScreenController.java:869；TollCloudServiceImpl.java:61-63），全文却无一条数值阈值（S03:229,236；S04:190）。
6. **端点覆盖不足，但“452 条缺一不可”应分级。** 我与 C 都同意：数据展示/明细端点必须逐条；配置/SSO/健康检查可批量 `KEEP/OUT_OF_SCOPE`。A 的 423 与 EP 的 452 是计数口径差异，v0.2 应由脚本固定。

## 2. 不同意/需修正的结论

**2.1 A-P0-1（Backend 第二套采集/落库/ES/分区运行时）：方向成立，但定性过重。** 事实核验成立：`SnapshotFlowKafkaConsumerV2` 是 `@Component`+`@KafkaListener`，消费 `ods-rt-szdn-snapshot-flow`，写月分表并写 ES，降级还写 Flink 同名 ODS 表（BE/.../SnapshotFlowKafkaConsumerV2.java:43,88-90,225-251）；`PartitionMaintenanceTask` 同时维护 `zdata_trail_fitting` 分区（:34-39）；Mapper 可软删 SoR（ZdataTrailFittingMapper.xml:85-94）。因此“Backend 去写化”必须进迁移 P0 是对的。但 **S01:47-52 是目标边界，不是“现状已合规”的断言**，且它已承认 legacy SQL 兜底；问题应表述为“Spec 未把 Backend 的 Kafka/月分表/ES/DDL 写路径纳入 As-Is 与去写化计划”，而不是“Spec 的事实模型被证伪、必须整体重写”。

**2.2 A-P0-3（`archiveColdData` 冷热搬移）：应降为 P1。** `archiveColdData()` 全仓只有定义、无调用方（`grep -rn archiveColdData API/pro-business-api/src/main/java` 仅命中定义处 BillionLevelQueryService.java:179），ProgressiveQueryController 也没有暴露该动作。它是“一旦启用就危险”的潜伏能力，不是当前生产已发生的 P0；应降级并在 v0.2 冻结/删除该路径。

**2.3 A-P0-6（多语言 P0）：应降为 P1。** Go/Python/Rust 目录、路由和行为分叉注释存在，但 A 引用的 `car-monit-api-go/deploy/k8s.yaml` 只是清单，不能证明已部署为生产入口；C 也认为无部署证据。保留“权威实现 ADR + parity 门禁”作为 P1，不占 P0 名额。

**2.4 C-NEW-01（`/base/**` 无鉴权）：同意，但需限定网络前提。** 代码层确无鉴权；是否“生产暴露”取决于 API 是否仅内网可达，C 自己也用了“若内网可达”。我把它并入统一 AuthZ P0，而不是单独一条：`/base/**`、`/api/v1/large/sync/*`、`/api/v3/export/*`、新 `/portal/**` 必须一起纳入默认拒绝。

**2.5 C-NEW-03（导出无审批）：结论成立，但范围要写准。** API V3 `/api/v3/export/full|display` 无审批、任务只在内存、文件在 `${java.io.tmpdir}`（ExportV3Controller.java:28,46-60；ExportTask.java:12；application.yml:371-372）；但 Backend 大屏导出另有 `export-approval` 开关（FeatureSwitchService.java:83，默认 false；BigScreenExportService.java:125）。因此应写“API V3 直连导出无审批；Backend 审批开关默认关闭且不能替代 API 强制”，不能笼统说“所有导出都无审批”。

**2.6 对我 Round 1 两处结论的修正：**
- **“eventId 已精确对齐”过强。** 结构 `IOTDA:{stateType.code()}:{sourceKey}` 与 S02:49 同构（EnvelopeParser.java:153），但 `sourceSystem` 字面是 `IOTDA`，而 S02:27 注册值是 `HUAWEI_IOTDA`，且硬编码不可配置。应改为“结构对齐，来源系统字面/可配置性未对齐（P2）”。
- **“P0-03 称 cid 用作 ES `_id` 未找到证据”是错误，撤回。** `BulkRequestBuilder.docId` 明确为“逻辑表:主键”，轨迹表主键即 cid（BulkRequestBuilder.java:20-23；SearchTables.java:164-165）。既有报告该断言成立。
- **“Backend 已有 FeatureSwitchService”准确，但范围有限。** 它确实被 `BigScreenStatsService`、`BigScreenLocationService` 等使用（FeatureSwitchService.java:36-145；BigScreenStatsService.java:183），但只覆盖 Backend 大屏，不覆盖 Portal/API；因此既不能否定“迁移开关不可执行”，也不能说“开关不存在”。C 的 P1-09 判断正确。

## 3. 最终 P0 候选清单（合并去重，按生产风险排序）

| ID | 问题 | 证据 | 为什么 P0 | 关闭标准 |
|---|---|---|---|---|
| **P0-1** | **Backend 双写/数据所有权未收敛**：独立 Kafka 消费、月分表、ES 写入、SoR 软删与分区维护，与 Spec“单一 SoR/单一入口”冲突 | BE/SnapshotFlowKafkaConsumerV2.java:43,88-90,225-251；PartitionMaintenanceTask.java:34-39；ZdataTrailFittingMapper.xml:85-94；BE/application.yml:310-359 | 不先冻结写权，任何 Gold/Bronze 都可能建在双份事实上；迁移计划漏掉最大改造面 | 产出 As-Is 数据所有权矩阵；每条写路径指定迁 API/Flink/下线/保留并授权；同一表只允许一个写入者 |
| **P0-2** | **原始归档不保真且与在线写同事务**：`event_id` 主键+DO NOTHING 丢 UPDATE、DELETE 到不了归档、无 `source_version/payload_hash`、无分区/TTL、归档失败可回滚在线 ODS | 02-trail-tables.sql:77-91；RawOdsJdbcSink.java:127-130,238-241,340-352；EnvelopeParser.java:111-115；TrailPipelineJob.java:106-135 | Bronze/历史重算/回补全部依赖它；现有结构既丢修订又阻塞在线，Spec 的“保真+解耦”不成立 | 明确 Kafka/DB 归档/Iceberg 三者的权威与保留；Bronze 用 append-only 复合键（event_id+source_version+op）并异步写；Kafka 168h/24h 与 CDC `wal_status=lost`（docs/flink/08:387-392）写入恢复窗口 |
| **P0-3** | **用户级 AuthZ 缺失，现有与新增面均默认开放**：`/base/**`、`/large/sync/*`、`/portal/**` 不在拦截器；三套身份互不通；导出无用户身份 | InternalEndpointGuardConfig.java:59；LargeScaleQueryController.java:507-550；SsoController.java:102；PermissionDto.java:19-32；TrafficApiHttpClient.java:47-79；ExportV3Controller.java:28,46-60 | 一旦 Portal 接入即跨机构越权；导出可泄露明文车牌；这是数据安全事故而非功能缺陷 | 内部 JWT claims（sub/orgScopes/permVersion）+ BFF 签发 + API 默认拒绝；`/base/**`、`sync`、`export` 全部纳入；越权/跨机构/空 scope/伪造 token 测试通过 |
| **P0-4** | **轨迹身份与车牌模型冲突**：HMAC 替换会改 cid；cid 依赖首事件到达顺序、无唯一约束、无 version 列；冷分区不可 DELETE | PlateNormalizer.java:69；Hashing.java:82-85；BulkRequestBuilder.java:20-23；RedisLiveTrailSink.java:110；TrailAggregateFunction.java:225-233,272-278；02-trail-tables.sql:18-39；03-indexes.sql:91-94；TrailFittingJdbcSink.java:58-66 | 会导致历史轨迹“变两辆车”、ES/Redis/DB 同时断裂；CDC/增量抽取也缺键 | 在线 plateGroupKey/cid 不变；湖仓独立 plateToken+keyVersion；新增 trajectoryId/version 或声明 Silver 不镜像在线表；cid 映射表与回放测试 |
| **P0-5** | **452 端点无全量处置矩阵**：约 301 条（67%）无结论，大屏 111/180 空白 | EP；S03:41-56,164-179；Round 1 §2 统计 | 无法排期、无法判“迁移完成”，漏迁风险不可控 | 附录 A 100% 处置码（MIGRATE/ADAPT/KEEP/DEPRECATE/OUT_OF_SCOPE），含 Owner/阶段/开关/契约测试；CI 禁止空值 |
| **P0-6** | **新 metrics API 契约不可执行**：请求字段两套名、无 data schema/分页/错误体/幂等/缓存键；freshness 与 Gold 频率矛盾 | S03:91,112,121,142,150-160,199-201,212；S04:105,108；BigScreenStatsV3Controller.java:36-106 | 无法生成 OpenAPI/client/golden，前后端无法联调；上线即契约返工 | OpenAPI 3.1+JSON Schema+示例；统一错误体；游标/上限；`Idempotency-Key`（导出）；缓存键含 metricVersion/tenant/permVersion；freshness 分档 |
| **P0-7** | **指标字典与双跑阈值缺失**：9 个 Gold 主题对约 160 个指标语义端点；无 metricId/旧公式/阈值；服务区硬编码 | S02:224-236；S03:229,236；ServiceCloudServiceImpl.java:70-72；BigScreenController.java:869；TollCloudServiceImpl.java:61-63 | 即使新链路跑通，也无法证明同口径，不能业务签收 | 每页面展示数字一条 metricId；旧公式/单位/分母/去重/近似；按类别阈值矩阵（精确计数 0 差、金额 0 分、比例≤0.01pp）；固定样本 |
| **P0-8** | **迁移不可运营**：M0–M5 开关名不存在、无灰度/回滚/退出；ES 默认 legacy；API 27 个 `@Scheduled` 无分布式锁却计划多实例 | S03:220-227；S04:250；application.yml:323；`grep -c @Scheduled`=27，无调度锁；FeatureSwitchService.java:36-145 | 无法安全放量/回滚；多实例会重复同步/重算，legacy 会让 SLO 失真 | 开关注册表映射现有 `stats-api-first` 等；Portal 侧开关；每域 Runbook+回滚演练；M5 量化退出；ES 启用门禁；调度加锁或单实例 |

> 未入 P0 但保留 P1：A-P0-3 冷热搬移（无调用方）、A-P0-6 多语言（无部署证据）、导出审计、CDC 丢槽 Runbook、ES 重建版本域、Kafka retention 基线、数据保留/PII。

## 4. 对 v0.2 的修订立场

| 主题 | 优先级 | 最小可交付形态 |
|---|---|---|
| 端点矩阵 | P0 | 脚本生成 452 行 CSV/附录 A；按“数据/指标/明细/配置/认证/健康”分级；配置/健康可批量规则；100% 处置码，无空值 |
| OpenAPI/错误体/分页 | P0 | 10 个 portal 端点 OpenAPI 3.1；共享 `Error/Page/ResponseMeta`；示例与 contract test；旧 `/bigscreen/stats/*` 冻结 |
| AuthN/AuthZ | P0 | 一条真实链路：UUM 不透明 token→BFF 内部 JWT→API 验签/org 求交；`/base/**`、`sync`、`export`、`portal` 默认拒绝；越权测试集 |
| 字段映射 | P0 | 8 类来源逐行映射表（含 Enter/Exit 的 `id/passid`）；RawEnvelope/StandardEvent v2 与 archive v2 schema；sourceVersion/operation/payloadHash 落地；cid/trajectoryId ADR |
| 指标字典 | P0（首域）/P1（其余域） | 先做首批灰度域（收费或综合大屏）的 metric registry + 阈值 + 样本；其余域按域门禁补齐，不在 M3 前一次性全量 |
| 迁移开关/Runbook | P0 | 开关注册表（复用 Backend FeatureSwitchService，新增 Portal/API 开关）；每域 Runbook 模板（开启条件/灰度/观测/回滚命令/退出）；一次回滚演练 |

顺序建议：**As-Is 所有权与归档（P0-1/2）→ 鉴权（P0-3）→ 端点矩阵/契约（P0-5/6）→ 字段映射（P0-4）→ 指标字典（P0-7）→ 开关/Runbook（P0-8）**。不要先把湖仓 POC 作为 Portal M1 的前置。

## 5. 应删除或降级的断言

1. **A-P0-3 冷热搬移 P0 → P1**：`archiveColdData` 无调用方（BillionLevelQueryService.java:179 仅有定义）。
2. **A-P0-6 多语言 P0 → P1**：无生产部署证据；保留 ADR 与 parity 门禁。
3. **A“Spec 事实模型被证伪、必须重写”→ 改为“As-Is 清单缺失、目标边界未含去写化”**：S01:47-52 已承认 legacy 兜底，问题是未列 Kafka/ES/DDL 写路径。
4. **我 Round 1“eventId 已精确对齐”→ 改为“结构对齐，sourceSystem 字面/可配置性未对齐”**。
5. **我 Round 1“P0-03 的 ES `_id` 无证据”→ 撤回**：`BulkRequestBuilder.docId` 已证明 `trail:cid`。
6. **既有 P2-03“eventId 未对齐”→ 部分错误**：结构已对齐；真正的缺口是 sourceSystem 硬编码与无 sourceVersion。
7. **C“导出无审批”需限定为 API V3 直连**：Backend 有 `export-approval` 开关，但默认 false，不能替代 API 强制。
8. **“452 条缺一不可”降为“数据端点 100% 逐条，非数据端点批量规则”**：与 C 的分级建议一致。

## 6. 结论

三方共识足以支撑 v0.2 的骨架，但 P0 排序必须调整：**先修数据所有权/归档与鉴权，再谈 Portal 覆盖与指标契约**。A 指出了最重要的被遗漏面（Backend 双写），C 补足了现有暴露面（`/base/**`、导出、CDC/保留期）；我撤回两处过度断言，并保留“归档不保真”这一最硬的 P0 证据。建议 Round 3 以本清单 P0-1～P0-8 为 spec-v0.2 的强制章节，未关闭不得进入 M3。
