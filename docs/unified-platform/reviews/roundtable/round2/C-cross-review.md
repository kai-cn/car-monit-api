# C · Round 2 交叉审核（红队/一致性）

> 环境重置后重建；结论与最终 P0 清单沿用复位前版本。

- 输入：A/B Round 1、C Round 1、Spec 01–05、三仓代码、`EVIDENCE-INDEX.md`
- 规则：逐条给“成立/部分成立/不成立”及文件:行；事实与建议分开；只写本文件。

## 1. 结论

1. **A 的最强新增事实成立：Backend 不是只读管理端。** 它默认消费独立 Kafka topic、写月分表/同名 ODS/独立 ES 索引，并维护与 API 不同粒度的分区（A-P0-1）。这直接推翻 Spec 01 §4 的“单一入口/单一事实源”前提。
2. **B 的最强新增事实也成立：归档在结构上不保真。** `event_id` 主键 + `ON CONFLICT DO NOTHING` 会丢 UPDATE，DELETE 在解析器已被拒，归档没有任何内容级版本字段；它不是 Bronze 权威，只是在线排查副本。
3. **A/B 都有 2 处需要降级或改写：** A-P0-3 的 `archiveColdData` 无任何调用方，应降为 P2；A-P0-1 的“软删 SoR”只有 Mapper、无调用方且 `del_flag` 不在 API DDL 中，应从 P0 证据里删除。B 的“eventId 已对齐”只对格式成立，对 `sourceSystem` 值与字段语义不成立；“Backend 已有可用开关”只覆盖 Backend 大屏，不覆盖 Portal/新指标 API。
4. **最终 P0 不是 18 条，而是 8 条。** 大量条目是同一根因的不同表现，合并后见 §3。
5. **投票倾向：设计基线 CONDITIONAL；生产实施 REJECT。** A 的“不通过设计评审”过严，B 的“REJECT 生产实施”准确；v0.2 应先补 As-Is 与归档/授权两章，再谈湖仓。

## 2. A/B 新证据逐条核验

| 断言 | 结论 | 证据 |
|---|---|---|
| Backend Kafka 消费/ODS/ES/分区 | **部分成立（核心成立，软删不成立）** | `SnapshotFlowKafkaConsumerV2.java:43,88-91`（`@Component`+`@KafkaListener`，topic `ods-rt-szdn-snapshot-flow`）；`:227` 写月分表、`:241` 降级写 `ods_rt_szdn_snapshot_flow_addcode`、`:251` 写 ES；`ruoyi-admin/.../application.yml:315-317,342-348,355-362`。分区：`PartitionMaintenanceTask.java:34-37,48` 建**月**分区，而 API `02-trail-tables.sql:53-70` 建**日**分区，两套不兼容。软删：`ZdataTrailFittingMapper.xml:85-92` 只有 Mapper，无 Service/Controller 调用；且 API DDL `02-trail-tables.sql:18-39` 无 `del_flag` 列。故“软删 SoR”应删除，双采集/双投影保留。 |
| `archiveColdData` 无调用方 | **成立** | 全仓仅 `BillionLevelQueryService.java:179` 一处声明；三张 `*_archive` 表在 Java/Go/Python/Backend 中均无查询代码。它是死代码，不是当前生产风险。 |
| API 27 个无锁 `@Scheduled` | **部分成立** | `grep -rn "@Scheduled" pro-business-api/src/main/java | wc -l` = 27；无 ShedLock/leader election。但 `DwsEtlService`（`etl.enabled=false`）、`OutboxRelay`（`sync.enabled=false`）、`Reconcile`（`enabled=false`）默认不跑；应按“实际启用清单”而非 27 计风险。 |
| ES 默认 legacy | **成立** | `application.yml:323` `engine: legacy`；`:332` `auto-bootstrap:false`；`:351` `sync.enabled:false`；`:365` `reconcile.enabled:false`。 |
| 归档 `ON CONFLICT` 丢修订 | **成立，且比 A/B 更严重** | `02-trail-tables.sql:78` `event_id` 主键；`RawOdsJdbcSink.java:126-130` `ON CONFLICT DO NOTHING`；`:238-240` 同事务 commit；DELETE 在 `EnvelopeParser.java:111-115` 已被拒，根本到不了归档。 |
| `/base/**` 无鉴权 | **成立，范围更大** | `InternalEndpointGuardConfig.java:59` 只拦 `/api/v3/**`、`/api/v1/large/export/**`；`LargeScaleQueryController.java:507-551` 的 `/api/v1/large/sync/full|incremental|repair` 不在拦截内且会起线程；Go `router.go:76` 只有 RequestID/AccessLog/Recovery/ErrorHandler，无 token 中间件，`query.go:55,63` 同样暴露 sync。 |
| 导出无审批 | **部分成立** | Backend 有审批：`BigScreenExportService.java:123-133,497-511`，但开关默认关（`FeatureSwitchService.java:83` `export-approval:false`）；API 侧无审批、无用户身份，`ExportRequest.java:34` 注释明确“backend 已校验，api 仅记录”；V3 任务只存内存（`ExportTask.java:12`），文件落本机（`application.yml:371-375`）。故“API 直连可绕过审批”成立，“全系统无审批”不成立。 |
| CDC 槽 lost | **成立** | `docs/flink/08:387-392` 明确 `wal_status=lost`；`docs/flink/10:103-104` 要求能力探测，不满足只能 Outbox-only。 |
| `cid` 依赖到达顺序 | **成立** | `TrailAggregateFunction.java:230` 仅在 `newTrail` 用首事件 `pointUuid` 生成 cid；`insertPoint` 对迟到更早点只更新 `startTime/lastPointTime`，不改 cid（`:268-290`）；批量重算会得到不同 cid。 |

## 3. A/B 分歧裁决

| 分歧 | 裁决 | 依据 |
|---|---|---|
| A-P0-3 是否因无调用方降级 | **降为 P2** | 无调用方、归档表无读路径；保留为“死代码风险”，不得作为 P0 阻断。A 的“一旦被调度”是假设，不是事实。 |
| A-P0-6 多语言是否 P0 | **P1（条件升级）** | Go 有完整路由/调度/k8s 基线（`k8s.yaml:3-5,15,17`、`router.go:76`、`query.go:55,63`），行为分叉有注释证据（`common.go:37-40`）。但无生产部署清单，不能断言已对外。若在部署清单中，立即升 P0。 |
| B“452 缺一不可”是否过度 | **过度，但方向对** | 需要的是 **100% 处置码**（MIGRATE/ADAPT/KEEP/DEPRECATE/OUT_OF_SCOPE），不是 100% 迁移。`MaintainCloud 39`、`Dispatch 47` 等必须显式处置；健康检查/门户配置可 `KEEP`。 |
| eventId 是否已对齐 | **仅格式对齐** | `EnvelopeParser.java:153` = `IOTDA:{stateType}:{sourceKey}`，与 S02:49 结构一致；但 `sourceSystem` 值应为 `HUAWEI_IOTDA`，且 `StandardEvent` 无 `sourceSystem/sourceVersion/operation/payloadHash`，不能算“已对齐”。 |
| Backend 是否已有可用灰度开关 | **部分可用** | `FeatureSwitchService.java:36-51,106-148` + `ops-runbook-v3.md:27-52` 真实存在，覆盖 Backend 大屏并支持 percent/tenant；但不覆盖 Portal、`/api/v1/portal/*`，且 export-approval 默认关。B 纠正了“完全没有开关”，但 P1-09 的“Spec 开关不可执行”仍成立。 |
| archive 是否可作 Bronze 权威 | **当前不成立；改造后才可讨论** | `event_id` 去重、无 sourceVersion/payloadHash、无分区/保留、与在线同事务、明文 plate（`02-trail-tables.sql:77-92`、`RawOdsJdbcSink.java:421-427`）。A 的方案 C 必须先改复合键、分区、异步写、加密，才成立。 |

## 4. 最终 P0 候选清单（8 条，按生产风险排序）

| ID | 问题 | 关键证据 | 为什么是 P0 | 关闭标准 |
|---|---|---|---|---|
| **R2-P0-1** | 用户级授权缺失，且 `/base/**`、`/sync/**`、新 `/portal/**` 均无保护 | `InternalEndpointGuardConfig.java:59`；`LargeScaleQueryController.java:507-551`；`BigScreenStatsService.java:59-73` 仅 orgId；Go `router.go:76`；API 无 Security/JWT 依赖 | 任何内网调用方可读全量车辆流水/轨迹，或直接触发全量同步；新指标 API 一旦暴露即越权 | `/base`、`/sync`、`/portal` 全部 401/403；JWT claims + orgScopes 求交；跨机构/伪造/过期/缓存 permVersion 测试通过 |
| **R2-P0-2** | 原始归档不可作 Bronze，历史不可重建 | `02-trail-tables.sql:78`；`RawOdsJdbcSink.java:126-130,238-240,340-352`；`docs/flink/08:387-392`；Kafka 168h/24h（`docker-compose.full.yml:72`、`upgrade-stack.sh:99`）；`zdata_trail_fitting` 无 version（`02-trail-tables.sql:18-39`） | Bronze/Silver/Gold、历史重算、审计全部依赖它；当前会丢 UPDATE/DELETE、丢 CDC 段、超出 Kafka 保留即永久丢失 | 独立 append-only Bronze（复合键含 eventId+sourceVersion+payloadHash），异步写、分区、加密；Kafka/归档/Iceberg 三路对账 100% 可解释；MVE-1/2/4/9 通过 |
| **R2-P0-3** | Backend 是第二套采集/落库/投影/分区运行时 | `SnapshotFlowKafkaConsumerV2.java:43,88-91,227,241,251`；`application.yml:315-317,342-348,355-362`；`PartitionMaintenanceTask.java:34-37,48` | 同一流水两套拓扑、两份表、两套 ES 索引、月/日分区冲突；“API 唯一入口”与数据所有权前提失真 | As-Is 表/Topic/索引所有者矩阵；冻结/迁移 Backend 写路径；同一张表仅一个写入者；分区方案单主 |
| **R2-P0-4** | plateKey/HMAC 与 cid/ES/Redis 不兼容，cid 依赖到达顺序 | `PlateNormalizer.java:69`；`Hashing.java:83`；`TrailAggregateFunction.java:225-233,268-290`；`SearchTables.java:164-165`；`RedisLiveTrailSink.java:110` | 直接改 HMAC 会让历史轨迹、ES `_id`、Redis key 同步断裂；批量重算无法复现 cid | 在线 `plateGroupKey/cid` 不变；湖仓独立 `plateToken+keyVersion`；`cidAlgorithmVersion` 与映射表；30 天重放 cid/轨迹一致性通过 |
| **R2-P0-5** | Portal 迁移矩阵与指标契约不可执行 | 452/66（`counts.txt`）；03:41-56,164-179 仅 13 行；`MaintainCloud 39/Dispatch 47` 未处置；无 OpenAPI/metricId/golden；Gold 缺逃费/稽核/收入/预警（`DwsEtlService.java:98-128` vs 02:224-234） | 无法开发、联调、灰度、验收；“同口径”没有阈值和样本，业务无法签收 | 100% 处置码（非 100% 迁移）；10 个 portal 端点 OpenAPI；metric registry 覆盖展示数字；1h/1d/7d/31d/365d 双跑阈值 + 固定样本 |
| **R2-P0-6** | 导出数据泄露面：API 无审批/无身份、任务不持久、全字段含明文车牌 | `ExportTask.java:12`；`ExportTaskService.java:152-163,211-216`；`ExportV3Controller.java:51-54`；`LargeScaleQueryController.java:322-341`；`FeatureSwitchService.java:83` 默认关；`ExportRequest.java:34` | 持有共享内部 token 即可导出全字段；重启后状态丢失但文件仍可按 taskId 探测；无审计/TTL | API 侧强制用户身份/审批或网络隔离；任务持久化+对象存储+签名下载；审批/用途/行数/字段/TTL 审计；MVE-6 通过 |
| **R2-P0-7** | 多实例承诺与无锁调度/分区冲突 | 04:25“API 多实例”；27 个 `@Scheduled` 无锁；`PartitionMaintenanceTask.java:34-37,48` vs `02-trail-tables.sql:53-70`；Go `k8s.yaml:3-5,15,17` 因无锁强制单副本 | 多副本会重复同步、重复推 ES、重复 DWS；月/日分区互相阻塞 | 分布式锁/leader election；2 副本并发测试无重复；分区唯一 owner；容量模型按实际部署重算 |
| **R2-P0-8** | ES 主路径未启用，重建/对账无版本与内容校验 | `application.yml:323,332,351,365`；`EsBulkIndexer.java:61-95` 无外部版本；`BulkRequestBuilder.java:25-32` `external_gte`；`TrafficReconciliationService.java:305-338` count-only；`docs/flink/10:1243` | 宽查询/P95 目标无基线；重建后旧事件可覆盖或 1e14 回灌把 CDC 永久挡 409；count-only 发现不了内容漂移 | bootstrap→回灌→activate 门禁；统一版本域；重建 Runbook；`payloadHash` 抽样对账；MVE-3/8 通过 |

> A-P0-6（多语言）、A-P0-3（archiveColdData）、P1-09（开关名）不进入最终 P0；分别转 P1/P2，见 §5。

## 5. 证据不足、应删除或降级的断言

| 来源 | 断言 | 处理 | 理由 |
|---|---|---|---|
| A | A-P0-3 `archiveColdData` 会导致 180 天后断档 | **降 P2，删除“P0 阻断”** | 无调用方、archive 表无读路径；是死代码。 |
| A | A-P0-1 证据含“Backend 软删 SoR” | **从 P0 证据删除该子项** | Mapper 无调用方；`del_flag` 不在 API DDL。保留 Kafka/ODS/ES/分区四项。 |
| A | A-P0-4 “27 个无锁任务” | **改为“27 个声明，按启用清单核验”** | 多个任务默认关闭；数量不等于风险。 |
| A | A-P0-6 多语言 P0 | **降 P1（条件 P0）** | 无生产部署证据；代码级分叉成立。 |
| B | “301 条/33% 无处置” | **保留结论，标注启发式** | 统计基于 Controller/Service 推断，精确值应由脚本生成；结构缺口成立。 |
| B | “452 缺一不可” | **改为“100% 处置码”** | 健康检查/门户配置应 KEEP/OOS，不是迁移。 |
| B | “eventId 已对齐” | **改为“格式对齐、语义未对齐”** | `IOTDA` vs `HUAWEI_IOTDA`，缺 sourceSystem/sourceVersion/operation/payloadHash。 |
| B | “Backend 已有可用开关” | **限定为 Backend 大屏** | 不覆盖 Portal/新指标 API；export-approval 默认关。 |
| C（自纠） | Round 1 “导出无审批” | **改为“API 无审批；Backend 有审批但默认关”** | `BigScreenExportService.java:123-133`、`FeatureSwitchService.java:83`。 |
| C（自纠） | Round 1 “P0-06 多语言 P0” | **降 P1，条件升级** | 与 A 同因：无部署证据。 |
| C（自纠） | Round 1 “P0-04 Spec 描述过时” | **改为“Spec 缺迁移设计”** | Spec 02:274-282 已引用冲突文档；`TrailTypePolicy.java:4-12` 也承认两种口径不等价，不是“过时”。 |

## 6. 对 v0.2 的红队门禁

| P0 | 降级所需最小证据 | 不可降级条件 |
|---|---|---|
| R2-P0-1 | 未带 token 的 `/base`、`/sync`、`/portal` 全部 401/403；跨机构/伪造/过期/权限变更缓存 5 类测试通过 | 任一现有端点仍可匿名读全量，或 API 仍只信 `X-Internal-Token` |
| R2-P0-2 | MVE-1（UPDATE 保留）、MVE-2（归档故障不阻塞 ODS）、MVE-4（槽 lost 恢复）、MVE-9（retention 耗尽）；三路 `eventId+payloadHash` 对账 100% | 归档仍按 event_id 去重，或 7 天内无法覆盖一次计划停机 |
| R2-P0-3 | As-Is 所有权矩阵签字；Backend 写路径逐条有替代方；同一表/索引单写入者证明 | 同一 `zdata_trail_fitting` 仍有两套分区/写入者 |
| R2-P0-4 | 30 天重放：cid、ES `_id`、Redis key 与现网 100% 一致；HMAC 只在湖仓 | 在线 plateKey 或 cid 改变 |
| R2-P0-5 | 452 条 100% 处置码；OpenAPI + metric registry；5 个时间窗双跑阈值 + 3 组固定样本 | 仍有 B 统计的 111 条大屏/4 类 DWS 指标无处置 |
| R2-P0-6 | MVE-6：全字段导出必须带用户身份+审批；任务重启可恢复；文件对象存储+TTL | 共享 token 仍可直接导出明文车牌 |
| R2-P0-7 | 2 副本并发 24h 无重复 ES/DWS/分区冲突；锁/leader 生效 | 仍靠单副本或人工停任务 |
| R2-P0-8 | MVE-3（重建+旧事件）、MVE-8（内容漂移）；bootstrap→backfill→activate 全链路报告 | 仍默认 legacy 或 count-only 对账 |

## 7. 结论

A 发现了最重要的 As-Is 事实（Backend 双运行时），但把死代码 `archiveColdData` 误定 P0；B 发现了最重要的契约/归档事实，但把“处置覆盖”写成“迁移覆盖”，并对 eventId/开关的“已具备”略有高估；C Round 1 对导出审批的描述需要按 Backend 实现修正。三者合并后，**真正阻断生产的是授权、归档、双运行时、plateKey/cid、迁移契约、导出、多实例、ES 八项**，不是任何单一份报告的 6–11 条简单相加。

**投票：设计基线 CONDITIONAL（需按 §4 重写 01 §4、01 §5.1、03 §2/§4、04 §2.2/§10）；生产实施 REJECT，直至 §4 八条全部有关闭证据。**
