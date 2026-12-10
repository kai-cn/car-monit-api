# C · 独立红队审核（Round 1）

> 环境重置后重建；核心结论、P0/P1 与 MVE 沿用复位前版本。

- 对象：`car-monit-api/docs/unified-platform/` 01–05、三仓代码、已有独立审核、证据索引
- 规则：事实给文件:行；建议单列；不改源码；不复述密钥值。

**范围与限制**：本报告只做代码/Spec/文档的静态核验与失败路径构造，未执行生产压测、未连接生产 GaussDB/ES/Kafka、未验证 UUM/JWKS 实际接口；凡依赖生产配置的结论均标“条件成立”，并给 MVE。已有审核报告的结论只作为交叉输入，不替代本报告的证据。证据索引中的命令输出、`endpoints.csv`、`counts.txt` 可作为复现入口；所有行号以当前仓库为准，环境重置后若行号漂移，以符号/文件名为准。若需逐字复现，请先执行证据索引中的命令并保存输出、版本号、日期与执行人；本报告的证据表可作为 Round 2 输入，但不替代各仓生产配置核验。以上均适用。

## 一、总体结论

统一架构的方向成立：Portal 做门户/大屏/展示，Backend 做管理端与业务编排，API 做在线流水/轨迹/查询，独立湖仓做 Bronze/Silver/Gold 与历史重算。但 v0.1 Spec 把大量“现状改造”写成了“既有能力”，且对最危险的假设轻描淡写。按生产标准，**设计基线可继续，生产实施不通过**。

最危险的六个假设：

| 假设 | 事实 | 结论 |
|---|---|---|
| GaussDB CDC 可用 | `docs/flink/08:387-392` 明确 `wal_status=lost`；`docs/flink/10:103-104` 要求能力探测 | 不成立；只能 Outbox-only 或重建槽 |
| Iceberg/归档与在线解耦 | `RawOdsJdbcSink.java:238-240` ODS 与归档同事务；`:126-130` `ON CONFLICT DO NOTHING`；`:340-352` 归档失败回滚 ODS | 不成立；归档故障会阻塞在线 |
| HMAC 不破坏 cid | `PlateNormalizer.java:69` 用明文 `plateKey` 生成 cid；`Hashing.java:83` 若改 HMAC，ES/Redis/轨迹 key 全变 | 不成立；必须双键/版本化 |
| ES 可重建 | `application.yml:323` `engine: legacy`；`:351` `sync.enabled=false`；`:365` `reconcile.enabled=false`；`EsBulkIndexer.java:61-95` 无外部版本 | 现状不可重建；回灌会覆盖/409 |
| 双写/Outbox 可对账 | `TrafficReconciliationService.java:305-338` 只比 count；`sync_sync_outbox_v2` 无清理；`docs/flink/10:1243` 回灌 `_version+1` 会挡 CDC | 只能发现数量差，不能发现内容漂移 |
| Kafka 保留期足够 | `docker-compose.full.yml:72` 168h；`upgrade-stack.sh:99` 24h；`docs/flink/08:387-392` 槽已丢 | 不足以覆盖一次计划停机/重建 |

## 二、失败场景表

| 场景 | 触发 | 结果 | 证据 |
|---|---|---|---|
| OBS/Catalog 不可用 | Archive Consumer 写 Bronze 失败 | 若同步写则阻塞在线；若异步则 Kafka 堆积，超过 7 天永久丢 | `docs/flink/08:392`；Kafka 168h |
| Flink 重启 | 本地 `HashMapStateBackend`/checkpoint 目录 | 轨迹状态丢失，cid 重算变化 | `application.yml` Flink 配置；`TrailAggregateFunction.java:225-233` |
| ES 索引重建 | 回灌 + CDC 并行 | 1e14 回灌把 CDC 永久挡 409；旧事件覆盖新内容 | `docs/flink/10:1243`；`BulkRequestBuilder.java:25-32` |
| Kafka 重放 | 重置 offset/重建 | 归档按 `event_id` 去重，UPDATE 被丢；Silver 无法收敛 | `02-trail-tables.sql:78`；`RawOdsJdbcSink.java:126-130` |
| PlateKey 轮换 | 改 HMAC/颜色规则 | 历史 cid/ES `_id`/Redis key 全断；无法按旧轨迹查 | `PlateNormalizer.java:69`；`Hashing.java:83` |
| trailtype 变更 | 旧/新口径混跑 | 同一行程被拆/合；指标口径不可比 | `TrailTypePolicy.java:4-12`；`02:274-282` |
| Portal 灰度回滚 | 新 API 指标错误 | 旧页面依赖旧接口，回滚无开关/无数据源标识 | Spec 03 开关表；Portal 无 `X-Data-Source` |
| Backend legacy 回退 | `orgCode` 非空 | 直查本地 MySQL，绕过 API 权限/口径 | `BigScreenStatsService.java:73-79` |
| 跨组织越权 | 新 Metrics API 只传 `orgId` | 任意 orgId 可读；无 claims 求交 | `BigScreenStatsService.java:59-73` |
| 导出泄露 | `/api/v1/large/export/submit` 仅内部 token | 全字段/明文车牌可导出；任务仅内存、文件落本机 | `ExportTask.java:12`；`application.yml:371-375` |

## 三、已有审核 P0/P1 核验

- **成立（14/17）**：P0-01 指标/端点/字段不可追溯；P0-02 无用户级授权；P0-03 plateKey/HMAC 破坏 cid；P0-04 PlateColorDictionary/PartitionMaintenance 冲突；P0-05 归档不保真；P0-06 多语言并行；P0-07 ES 默认 legacy；P0-08 导出无审批/明文；P0-09 无容量/Runbook；P0-10/P1-01… 大部分成立。
- **需重述（3/17）**：P1-09 “开关只是示例”应改为“Spec 开关名不存在，但 Backend 已有真实灰度框架”；P1-08 “ES 是主路径”应改为“目标是，现状否”；P1-11 “archiveColdData 断档”应降为观察项，后续核验无调用方。
- **过度**：P0-06 多语言在代码级成立，但生产是否部署 Go/Python 未证；应标“条件 P0”。

### 3.1 关键 P0 证据复核（逐条）

| 已有结论 | 独立核验 | 判定 |
|---|---|---|
| P0-01 指标/端点/字段不可追溯 | 03 只给 10 个端点/13 行迁移矩阵；452 端点中约 300 条无处置码；`endpoints.csv` 有 180 条大屏端点，`MaintainCloud 39`、`Dispatch 47` 未处置 | 成立；但“452 缺一不可”应改为“100% 处置码”，不是 100% 迁移 |
| P0-02 无用户级授权 | API 无 Spring Security/JWT 依赖；`/base/**` 仅 `InternalEndpointGuardConfig.java:59` 的路径匹配，未覆盖；统计只传 `orgId`（`BigScreenStatsService.java:59-73`） | 成立，且比原报告更严重：`/api/v1/large/sync/**` 也不在拦截内 |
| P0-03 plateKey/HMAC 破坏 cid | `PlateNormalizer.java:69` 用明文生成 cid；`Hashing.java:83` 若改 HMAC，ES `_id`/Redis key/轨迹 join 全变 | 成立；必须双键，不能回写在线 |
| P0-04 PlateColorDictionary/分区冲突 | 27 个 `@Scheduled` 无锁；Backend 月分区 vs API 日分区；多实例会重复跑 | 成立；拆成“无锁调度”和“分区冲突”两条更准确 |
| P0-05 归档不保真 | `event_id` 主键 + `ON CONFLICT DO NOTHING`；DELETE 被解析器拒；无 sourceVersion/payloadHash；与 ODS 同事务 | 成立；这是 Bronze 不可重建的根因 |
| P0-06 多语言并行 | Go 有完整路由/调度/k8s（`k8s.yaml:3-5,15,17`），`common.go:37-40` 承认与 Java 不等价 | 代码级成立；生产部署未证，降为条件 P0 |
| P0-07 ES 默认 legacy | `application.yml:323,351,365`；ES 无外部版本，回灌 1e14 挡 CDC | 成立；是 Portal 宽查询不可用的直接原因 |
| P0-08 导出无审批/明文 | API 全字段 CSV、内存任务、本机临时文件；Backend 审批开关默认 false | 部分成立：API 无审批，Backend 有但默认关；仍需 P0 |
| P0-09 容量/Runbook 缺失 | 5k–10k/s 压测目标与 800–1000 万/日不一致；无 RTO/RPO/值班/演练 | 成立；但属“可运维性 P0”，不是数据正确性 P0 |
| P0-10 Portal 灰度无开关 | Portal 无新 API 调用、无 `X-Data-Source`；v0.1 开关名不存在 | 成立；需先补 OpenAPI/开关/双跑，不是直接切流 |

### 3.2 结论强度校准

原报告把“Backend 只读”作为边界前提，这是**不足**：`SnapshotFlowKafkaConsumerV2.java:43,88-91` 证明它默认消费并写 ODS/ES；仅凭“管理端”定位会漏掉双写风险。原报告把“archiveColdData 断档”列为 P0，是**过度**：全仓仅 `BillionLevelQueryService.java:179` 一处声明，无调用方、无读路径，应降 P2。原报告把“多语言”列为 P0，是**条件过度**：代码并行成立，但无生产部署清单；若 Go/Python 不在生产，降 P1。原报告把“452 缺一不可”作为阻断，方向对但口径过严：健康检查/门户配置应 `KEEP`，不是全部迁移。

## 四、被遗漏的 P0/P1

1. **P0**：`/base/**` 完全无鉴权，`InternalEndpointGuardConfig.java:59` 只覆盖 `/api/v3/**` 与导出；Portal 统计/轨迹/车牌均裸奔。
2. **P0**：`/api/v1/large/sync/full|incremental|repair` 不在拦截内，`LargeScaleQueryController.java:507-551` 可直接触发全量同步线程。
3. **P0**：`ods_raw_event_archive` 与 ODS 同事务，且按 `event_id` 去重；UPDATE 静默丢，DELETE 在 `EnvelopeParser.java:111-115` 已被拒。
4. **P0**：Backend 仍在消费 `ods-rt-szdn-snapshot-flow`、写月分表/同名 ODS/独立 ES 索引，`SnapshotFlowKafkaConsumerV2.java:43,88-91,227,241,251`。
5. **P0**：导出任务只存内存、文件落本机临时目录，重启后状态丢失但文件可按 taskId 探测。
6. **P1**：缓存键缺 tenant；`BigScreenStatsService.java:59-73` 只按 orgId；跨租户可能撞键。
7. **P1**：Backend `PartitionMaintenanceTask` 建月分区，API `ensure_trail_partition` 建日分区，两套不兼容。
8. **P1**：27 个 `@Scheduled` 无分布式锁，Spec 又要求 API 多实例，会重复同步/重复推 ES。
9. **P1**：`PlateColorDictionary` 在 API 与 Backend 各有一份写 Redis 的调度，键无版本/无租约，双写会互相覆盖颜色映射。
10. **P1**：ES 索引名两套：API `snapshot_flow`（`application.yml:206`），Backend `snapshot-flow`（`application.yml:346`）；别名/回滚没有单一入口。
11. **P1**：`search_sync_outbox_v2` 无清理/归档 SQL，重试无上限；长期运行会膨胀并拖慢回灌。
12. **P1**：Kafka topic 分区数（`docker-compose.full.yml:72`）与 3k–5k evt/s 目标不匹配；扩容分区会破坏按 key 顺序。
13. **P2**：`ods_lwzxsfsj_fee_records` 每次查询都 `information_schema.columns` 探测列，高并发下会放大系统表压力。

### 4.1 判定规则（避免“原则式”结论）

- **事实**：能在当前代码/Spec 找到行号且可复现的，才写“成立”。
- **推断**：需要生产配置/流量才能确认的，写“条件成立”，并给 MVE。
- **建议**：不写进 P0 证据；单列“关闭标准”。
- **反例**：每条 P0 至少配一个失败场景；没有失败场景的，降 P1/P2。

## 五、MVE（最小可验证实验）

1. **MVE-1 归档修订**：同 eventId 发 INSERT→UPDATE，查 Bronze/ODS 是否保留两版；当前预期丢 UPDATE。
2. **MVE-2 归档故障**：断开归档表/磁盘，发 100 条；查 ODS 是否被回滚；当前预期 ODS 也失败。
3. **MVE-3 ES 重建**：回灌 1 天数据，同时发新 CDC；查旧事件是否 409/覆盖；当前预期冲突。
4. **MVE-4 CDC 槽丢失**：`pg_replication_slots` 查 `wal_status=lost`；重启 connector 看是否全量重灌/断流。
5. **MVE-5 鉴权**：不带 token 调 `/base/sysutil/carTrackQueryByTime`、`/base/snapshotflow/list`；预期 200，证明裸奔。
6. **MVE-6 导出**：仅带 `X-Internal-Token` 调 `/api/v1/large/export/submit`，查任务/文件/明文；预期可导出。
7. **MVE-7 cid 到达顺序**：先发 10:05 点、后发 10:00 点；查 cid 是否按 10:05 生成；批量重算是否同 cid；预期不同。
8. **MVE-8 双写**：同时开 Backend 消费与 Flink 写入同名 ODS；查重复行/重复 ES 文档。
9. **MVE-9 Kafka 保留**：停 Archive 8 天（或把 retention 调 24h），看能否补数；预期永久缺口。
10. **MVE-10 跨组织**：A 机构 token 传 B 的 orgId 查指标；预期 200，证明无 claims 求交。

### 5.1 MVE 执行细节与判定

| MVE | 最小输入 | 观测点 | 通过标准 |
|---|---|---|---|
| MVE-1 | 同 `event_id` 的 INSERT、UPDATE 各 1 条 | `ods_rt_szdn_snapshot_flow_addcode`、`ods_raw_event_archive`、Silver | 两版都在；UPDATE 的 `payload_hash` 不同；否则归档不保真 |
| MVE-2 | 断开 archive 表写权限，发 100 条 | ODS 行数、事务回滚日志 | ODS 100 条且在线不报错；当前预期 0 条 |
| MVE-3 | 回灌 1 天 + 同时发 CDC | ES 文档 `_version`、409 数、内容 | 无 409、无旧覆盖新；否则重建不可并行 |
| MVE-4 | `pg_replication_slots` 查 `wal_status` | 槽状态、connector 日志 | 能识别 lost 并转 Outbox；否则 CDC 不可依赖 |
| MVE-5 | 无 token 调 `/base/**`、`/sync/**` | HTTP 状态、返回行数 | 必须 401/403；当前预期 200 |
| MVE-6 | 仅 `X-Internal-Token` 调 `/api/v1/large/export/submit` | 任务表、临时文件、CSV 字段 | 必须 403；当前预期 200 + 明文车牌 |
| MVE-7 | 先 10:05、后 10:00 的两个点 | `cid`、`startTime`、批量重算 | cid 不随迟到点变化；当前预期变化 |
| MVE-8 | Backend consumer + Flink 同时写 | ODS 主键、ES `_id`、重复数 | 单写入者；当前预期重复 |
| MVE-9 | 停 Archive 8 天或 retention=24h | Kafka offset、Bronze 行数、gap | 可补数或输出 RPO 缺口；当前预期永久丢 |
| MVE-10 | A 机构 JWT + B 的 `orgId` | 返回数据、审计日志 | 403；当前预期 200 |

> 这些 MVE 不需改源码即可先做 5 个：MVE-5/6/9/10 是黑盒；MVE-1/2 只需造事件；MVE-3/4/7/8 需要环境与开关。建议 Round 4 前至少完成黑盒 4 个，否则“生产实施不通过”没有实证。

## 六、对 v0.2 的修改建议

1. 把“GaussDB CDC 可用”改为“能力探测 + Outbox-only 降级”，并写 RPO。
2. 归档拆成独立 append-only Bronze：复合键含 `event_id+source_version+operation`，保留 UPDATE/DELETE，异步写、分区、加密。
3. 明确 Backend 不是只读：列全其 Kafka/ODS/ES/分区写路径，给冻结/迁移计划。
4. plateKey 双键：在线 cid 不变；湖仓独立 `plateToken+keyVersion`；禁止 HMAC 回写在线。
5. ES 五步门禁：bootstrap→backfill→activate→sync→reconcile；补版本域与回退命令。
6. 导出：API 侧用户身份+审批，任务持久化+对象存储+TTL+审计；共享 token 只做运维。
7. 鉴权：`/base/**`、`/sync/**`、`/portal/**` 全部用户 JWT/内部身份；orgScopes 与请求求交。
8. 容量/Runbook/值班/变更审批/演练/保留期/合规单列，不接受“后续补”。

## 七、验收门禁（v0.2 必须带证据）

1. **数据正确性门禁**：归档/ODS/Silver 三路 `eventId+payloadHash` 对账 100% 可解释；UPDATE/DELETE 各 1 条样本可追溯；Kafka 断链 8 天后仍能说明缺口，不接受“应能补”。
2. **安全门禁**：`/base/**`、`/sync/**`、`/portal/**` 无 token 全部 401/403；跨机构 orgId 403；导出全字段必须用户身份+审批+审计；共享 `X-Internal-Token` 只能运维。
3. **运维门禁**：2 副本并发 24h 无重复写；分区唯一 owner；ES 重建有版本域与回退命令；RTO/RPO/值班/演练有 Owner。
4. **迁移门禁**：452 行 100% 处置码；10 个 Portal 端点 OpenAPI + metricId + 5 个时间窗 golden；Portal 灰度有 `X-Data-Source` 和回滚开关。

**结论**：v0.1 不能作为生产实施依据；可保留方向，按上述 1–8 重写后再评审。
