# 数字大脑 × 车辆监测 × 湖仓：总体架构 v0.2

> 环境重置后重建（等价版本）：保留 v0.2 的全部 P0 响应、As-Is 矩阵、归档 ADR、身份桥、调度拆分与 C-P0 映射；部分段落压缩，结论不变。

- 版本：v0.2（Round 3 架构草稿）
- 日期：2026-12-10
- 上游：`round2/consensus-map.md`、A/B/C Round 1/2、Spec v0.1 01–05
- 说明：本文件回答“边界、所有权、数据流、决策与顺序”；接口字段、452 行矩阵、Metric Registry 由 `spec-v0.2.md` 承载

路径缩写：`API/`=`/workspace/audit/repos/car-monit-api`；`BE/`=`/workspace/audit/repos/car-monit-backend`；`PT/`=`/workspace`；`S01..S05`=Spec v0.1 对应文档。

---

## 0. 本版解决了什么、还差什么

| P0 | 本版响应 | 设计状态 | 实现关闭仍需 |
|---|---|---|---|
| C-P0-1 鉴权 | §6 身份桥+保护清单+claims/缓存键 | 已决策 | BFF/API 代码、5 类越权测试 |
| C-P0-2 归档不可承载 Bronze | §5 ADR-ARCH-01+Bronze 契约+三路对账 | 已决策 | 新表 DDL、异步 Sink、MVE-1/2/9 |
| C-P0-3 Backend 第二数据面 | §2 As-Is 矩阵+§3 去写化顺序 | 已决策 | 写路径清单签字、逐条迁移/下线 |
| C-P0-4 plateKey/cid | §7.3 双键模型+cid 冻结 | 已决策 | 映射表、30 天重放一致性 |
| C-P0-5 452 端点/契约 | §3.3 边界+§9 门禁；明细交 B | 部分 | 452 行处置矩阵、OpenAPI |
| C-P0-6 指标字典/阈值 | §7.4 单一写入者+域边界；明细交 B | 部分 | Metric Registry、双跑阈值、业务签字 |
| C-P0-7 ES 未启用/不可重建 | §8.4 五步门禁 | 已决策 | bootstrap/回灌/activate/对账报告 |
| C-P0-8 可运维性 | §8.2 调度拆分+§8.5 开关注册+导出 | 已决策 | 锁/leader、导出持久化、回滚演练 |

**仍未决**：生产实际版本/数据源/Redis 生产者（S05 OPEN-001/002）；GaussDB 逻辑解码/复制槽（OPEN-005，实测已出现 `wal_status=lost`，`API/docs/flink/08:387-392`）；OBS/Catalog/Trino 版本/HA（OPEN-006）；数据保留/PII（OPEN-008/009）；RTO/RPO/成本（S04:110,221）；452/OpenAPI/Metric Registry（由 B 补）。

> 一句话：v0.2 把“怎么建”定下来，但没有把“现场能不能建”证明完；C-P0 只能按 §10 的验收逐条关闭。

---

## 1. 架构原则（对 v0.1 的修订）

1. 先有 As-Is 所有权，才有 To-Be 分层；任何“单一事实源/入口”必须先指出每张表的唯一写入者。
2. 在线可写性优先于归档完整性；归档/湖仓失败不得回滚在线 ODS。
3. 一个数据域只有一个权威写入者；读模型、ES、Redis、Iceberg Gold 都是投影。
4. 身份只从服务端登录上下文派生；请求 `orgCode/sectionCode` 只是筛选。
5. “目标态”与“现状”分栏写；迁移计划必须包含去写化/去直连。
6. 容量、SLO、RTO/RPO 必须带数据集/并发/机器规格。

---

## 2. As-Is 数据所有权矩阵

| 对象 | 现状写入者 | 现状读取者 | DDL/分区维护者 | 保留 | 目标 Owner | 证据 |
|---|---|---|---|---|---|---|
| `zdata_trail_fitting`（GaussDB，日分区） | Flink `TrailFittingJdbcSink`；Backend 仅 Mapper 软删（无调用方） | API `/base/sysutil/*`、`/base/trailtracks`；Backend `/manager/cartrackinfo` | API `ensure_trail_partition`（日）；Backend `PartitionMaintenanceTask`（月，PG 方言对 MySQL 大概率失败） | 无显式 TTL；`hot-days=180` 搬移无调用方 | API | `API/car-monit-flink/deploy/sql/02-trail-tables.sql:17-42,53-70`；`API/.../sink/TrailFittingJdbcSink.java:109`；`BE/.../PartitionMaintenanceTask.java:34-37,48`；`BE/.../ZdataTrailFittingMapper.xml:85-94` |
| 8 张 ODS | Flink `RawOdsJdbcSink`；Backend `SnapshotFlowKafkaConsumerV2` 写月分表 `ods_rt_szdn_snapshot_flow_yyyyMM`，降级写 `..._addcode` | API 查询；Backend 管理页 | Flink 建表/API 日分区；Backend 月任务 | 无表级 TTL；Kafka 168h/24h | API | `API/.../enumtype/StateType.java:26-70`；`API/.../sink/RawOdsJdbcSink.java:319-353`；`BE/.../SnapshotFlowKafkaConsumerV2.java:227,241`；`BE/ruoyi-admin/.../application.yml:315-317,357-359` |
| `ods_raw_event_archive`（无分区） | Flink `RawOdsJdbcSink`（与 ODS 同事务） | 仅 `TrailVerifier` 计数/审计 | Flink 启动时建表；无 `PARTITION BY` | 无 | 湖仓（改造后）或 API 运维副本 | `API/.../02-trail-tables.sql:77-92`；`API/.../og/12-archive-table.sql:4-6`；`API/.../RawOdsJdbcSink.java:123-135,238-241` |
| `search_sync_outbox_v2` | Flink `TrailFittingJdbcSink`（同事务） | Flink `OutboxRelay`、API `SearchSyncConsumer`（默认关） | DDL；无清理 | 无上限 | API | `API/.../05-outbox-v2.sql:49-64`；`API/.../TrailFittingJdbcSink.java:124,429`；`API/.../cdc/OutboxRelay.java:90,163`；`API/.../application.yml:351` |
| ES `snapshot_flow`/`fee_records`/`trail_fitting`（+`trail-fitting-v2-read`） | Flink `flink-trail-search-sync`；API Outbox relay（默认关） | API（仅 `engine=es`；默认 `legacy`） | `EsIndexManageService`（`auto-create=false`、`attach-ilm=false`） | ILM 已定义未挂载 | API | `API/.../application.yml:206-222,323`；`API/.../sync/EsBulkSink.java:174-195`；`API/.../sync/BulkRequestBuilder.java:21-32` |
| ES `snapshot-flow` | **Backend** `SnapshotFlowElasticsearchService` | Backend 自身 Search | Backend 启动/模板 | 无 | 退役/合并 | `BE/ruoyi-admin/.../application.yml:342-346`；`BE/.../SnapshotFlowElasticsearchService.java:50,64,119` |
| Kafka `device-raw-data` | IoTDA/适配器 | Flink 在线 Job | — | 168h/24h | API | `API/.../PipelineOptions.java:32`；`API/.../docker-compose.full.yml:72`；`API/.../upgrade-stack.sh:99` |
| Kafka `ods-rt-szdn-snapshot-flow` | 外部生产者 | Backend 消费组 | — | 168h | API | `BE/ruoyi-admin/.../application.yml:315-319` |
| Redis `trail:live:*` | Flink `RedisLiveTrailSink` | API | TTL | — | API | `API/.../RedisLiveTrailSink.java:110-111` |
| Redis 门户 Key | 旧任务（生产者未证） | Portal | 未证 | — | Portal 兼容模型 | `PT/.../ElectromechanicalConstant.java:14-18,479`；`PT/.../LocationPlatformCache.java:16` |
| `dws_escape_daily`/`dws_income_daily`/`dws_warning_section_daily` | API `DwsEtlService`（默认关） | API `BigScreenStatsService`（默认关） | DDL | 无 | Backend 业务域 | `API/.../007_dws_tables.sql:49,65,81`；`API/.../DwsEtlService.java:26,47,98-128`；`API/.../application.yml:378,382` |

**8 张 ODS**（`StateType.java:26-70`）：`ods_szdn_province_border_vehicle_weight_newstructure`、`ods_rt_szdn_snapshot_flow_addcode`、`ods_rt_szdn_snapshot_flow_provcapture_addcode`、`ods_cxzt_fwqclls`、`ods_rt_szdn_snapshot_flow_stationcapture_addcode`、`ods_lwzxsfsj_fee_records_01`、`ods_lwzxsfsj_fee_station_enter_01`、`ods_lwzxsfsj_fee_station_exit_01`；Enter/Exit 的来源键是 `id`（`:63-70`）。

**三条硬结论**：① 双采集（`device-raw-data` vs `ods-rt-szdn-snapshot-flow`；Backend 主库 MySQL `carmonitdb`，`BE/.../application-druid.yml:10`）；② 双投影（`snapshot_flow` vs `snapshot-flow`，`cid` 进入前者 `_id`，`BulkRequestBuilder.java:21-23`）；③ 双分区（API 日 vs Backend 月；Backend 任务方言不匹配，是否执行待核验）。

---

## 3. 目标职责与现状差距

| 系统 | 拥有 | 可读 | 禁止 |
|---|---|---|---|
| Portal | 门户/大屏/布局/分组/菜单/收藏；视频与业务管理 | BFF→API；专业适配器 | 直连 GaussDB/ES/Kafka/Flink/Iceberg/Trino；保存全省流水副本 |
| Backend | 管理端/权限/业务编排/**本地业务库（逃费/稽核/收入/预警）** | `TrafficApiClient`；本地业务库 | 消费车辆 Kafka、写 ODS/轨迹、写车辆 ES、维护车辆分区 |
| API | 在线流水/轨迹/ODS、GaussDB/ES/Redis、导出、指标 API | GaussDB/ES/Redis/Gold | 直连 Iceberg/Trino；暴露 DB；运行 Backend 业务 ETL |
| 湖仓 | Kafka 归档、Bronze/Silver/Gold、重算、分析 | Kafka/OBS/Catalog | 在线 OLTP；被 Portal/Backend 直连 |

**现状差距**：Portal 与 API **零集成**（只读 Redis+外部 TrafficFlow/BrainFlowRank）；Backend 除 `TrafficApiClient` 外还有第二采集/第二 ES，且 `orgCode` 非空或 api-first 关闭时直查本地 MySQL（`BE/.../BigScreenStatsService.java:73-79,94-116`）；API 默认 `engine=legacy`、`sync=false`、`reconcile=false`（`API/.../application.yml:323,351,364-365`），27 个 `@Scheduled` 无锁；湖仓代码为空（`grep -rl Iceberg --include='*.java'`=0）。

**Backend 去写化顺序**：① 冻结（确认 consumer 是否启用，记录 24h 差异）→ ② 迁读（`/base/fitting/*`、`/base/trailtracks/*`、`/manager/cartrackinfo`）→ ③ 迁写（月分表/报表）→ ④ 退役（consumer/ES/月任务）→ ⑤ 证明（单写入者、`snapshot-flow` 30 天无新增）。

---

## 4. 数据流、故障域与权威

| 链路 | 路径 | 故障域 | offset/checkpoint | 权威 | 回放 |
|---|---|---|---|---|---|
| L1 在线 | 设备→`device-raw-data`→Flink→GaussDB ODS/轨迹+Outbox→ES/Redis | Flink/DB/ES | Kafka offset+checkpoint | GaussDB | Kafka offset 重放；Outbox 重投 |
| L2 归档 | Kafka→独立 Archive Consumer→OBS/Iceberg Bronze | Archive/OBS/Catalog | 独立 group/checkpoint/watermark | Iceberg（切换后） | Kafka offset |
| L3 湖仓 | Bronze→Flink/Spark→Silver→Gold | 湖仓计算/Catalog | snapshot+checkpoint | Iceberg | snapshot 重算 |
| L4 Portal | Portal→BFF→API→GaussDB/ES/Redis/Gold | API/存储 | 无 offset；`asOf` | 各存储 | 读模型重建 |

硬约束：L1/L2 不同 group/checkpoint/资源池；L2 滞后不改变 L1 提交；L4 不允许 Portal 拼接多存储裸结果。

---

## 5. ADR-ARCH-01：归档权威与 Bronze

| 层 | 角色 | 权威 | 保留 | 切换条件 |
|---|---|---|---|---|
| Kafka | 实时缓冲/短期重放 | 否 | 168h/24h，生产待定 | 不作历史依据 |
| `ods_raw_event_archive` | 在线排查副本 | 否 | 待定，需 TTL | 改造后仅运维副本 |
| Iceberg Bronze | 长期原始历史 | **是（切换后）** | 待签 | 三路对账+双写观察 |

**为什么不能直接作 Bronze**：同事务（`RawOdsJdbcSink.java:238-241,319-353`）；`event_id` 主键+`ON CONFLICT DO NOTHING` 丢 UPDATE（`02-trail-tables.sql:78`；`:126-130`）；DELETE 到不了归档（`EnvelopeParser.java:111-115`）；无 `source_version/payload_hash`（`:77-92`）；无分区/保留（`og/12-archive-table.sql:4-6`）；`plate_raw` 明文（`:81-82`，绑定 `:426`）。

**Bronze 契约**：append-only；物理键 `ingest_id`（ULID）；合并键 `(event_id, source_version, operation)`，空版本用 `(event_id, operation, payload_hash)`；`payload_hash=SHA-256(JCS(payload))`；UPDATE 新行、DELETE tombstone；按 `days(event_time)` 分区；PII 加密/裁剪；异步写、独立 checkpoint。MVE-1/2。

**切换与对账**：Phase0 双写→Phase1 按 `eventId/payloadHash` 对账（缺失/重复/迟到/删除/修订/维度未命中/系统故障，未知=失败）→Phase2 Bronze 权威、DB 归档降级→Phase3 停写。RPO：`retention ≥ 停机(≤4h)+追平(≤2h)`。

---

## 6. 身份与权限（ADR-ARCH-02）

```
UUM opaque token → Portal BFF 校验 → 查全量可授权机构 → 短期 JWT → API 验签/求交
```

- Portal `SsoController` 不透明 token（`PT/.../SsoController.java:102`）；权限缓存 `userSelect-<token>`（`PT/.../PermissionServiceImpl.java:57,62`）；`PermissionDto` 单机构（`PT/.../PermissionDto.java:19-32`）。
- BFF 必须查全量机构，不能只用当前单 org；JWT claims `iss=portal-bff`、`aud=car-monit-api`、`sub`、`tenantId`、`orgScopes[]`、`sectionScopes[]`、`roles[]`、`permVersion`、`exp≤5min`、`jti`。
- API 专用过滤器 JWKS 验签、默认拒绝；`orgCodes` 只求交，越界 403。
- 保护：`/base/**`、`/api/v1/portal/**`、`/api/v1/large/**`、`/api/v1/large/sync/**`（现无保护，`LargeScaleQueryController.java:507-551`）；`/api/v3/**` 内部 token+mTLS。
- Backend 代用户查询用 OBO（RFC 8693 或签名短令牌），不复用共享 `X-Internal-Token`。
- 缓存键：`dbp:{env}:{tenant}:{domain}:{metricVersion}:{scopeHash}:{permVersion}:{grain}:{timezone}:{from}:{to}:{cutoff}:{queryHash}`。
- 导出：用户身份+审批；全字段导出高权限；任务持久化+对象存储+签名 URL+审计；共享 token 不得用于用户导出。

---

## 7. 存储与 Gold 服务层

| 存储 | 定位 | 可重建 | 禁止 |
|---|---|---|---|
| GaussDB | 在线 SoR | 否 | 前端直连；多系统写 |
| ES | 查询投影 | 是 | 唯一事实源；多写者无版本 |
| Redis | 缓存/读模型 | 是 | 历史全集；跨权限复用 |
| Iceberg | 历史/重算/分析 | 是（从 Bronze） | 在线 OLTP；Portal 直查 |

**单一写入者**：车辆指标域以 Iceberg Gold 为权威，湖仓 Gold 作业写；在线读 `ads_*`/Redis 由单物化器写。逃费/稽核/收入/预警 `dws_*` 归 Backend 本地业务域（源 `car_except_record/car_confim_free/car_aduit_free/car_warning_info`，`DwsEtlService.java:98-128`），一期保留、不迁湖仓；退出另立 ADR。禁止 Gold/`dws_*` 双写。

**plateKey/cid**：在线 `plateKey` 规范化车牌（`PlateNormalizer.java:69`），`cid=md5(plateKey|firstPointUuid)`（`Hashing.java:83-84`），ES `_id=trail:<cid>`（`BulkRequestBuilder.java:21-23`），Redis `trail:live:<plate>:<cid>`；湖仓新增 `plateToken=HMAC(KMS keyVersion, plateGroupKey)`，只分析、不回写 cid；cid 依赖首点顺序（`TrailAggregateFunction.java:225-233,268-290`），不作可重建主键。

---

## 8. 部署、HA、容量

- 部署域：设备/接入、在线业务、湖仓存储计算、应用消费、运维安全；新增调度域与导出域。
- **API 多实例与 27 个无锁 `@Scheduled`**：`TrackTask`（每 3 分钟）、`CarTask`（十余日任务）、`DwsEtlService`、`TrafficReconciliationService` 等；无 ShedLock/leader。决策：拆 `car-monit-scheduler`（2 副本+DB lock）+ `metrics-materializer`；API 变无状态；未拆前只允许单副本。
- **Flink**：现状 `hashmap`+本地 `file://` checkpoint（`PipelineOptions.java:45`；`docker-compose.full.yml:108-111,137-140`）；生产 BOM 强制 RocksDB+对象存储/HDFS。
- **ES 门禁**：`legacy`→bootstrap→backfill→verify→activate→reconcile；基线 `engine=legacy`、`auto-bootstrap=false`、`sync=false`、`reconcile=false`、`attach-ilm=false`（`application.yml:218,222,323,351,364-365`）；回灌版本域独立，禁止 1e14 压死 CDC（`docs/flink/10:1243`）；activate+对账前不得承诺 P95。
- **容量三档**：日均 800–1,000 万/日（≈93–116 条/s）；高峰 2,000–3,000 万/日（≈231–347 条/s）；突发待测；单组件 5,000–10,000 条/s 只是压测上限（是日均 43–86 倍，不是业务峰值）。既有实测 600–1,000 ev/s（`docs/flink/17:124-126`）、5,546–6,400 ev/s（`docs/flink/23:18-24`）。
- SLO 需带 QPS/并发/数据集；RTO/RPO/成本待定（S04:110,221,93）。

---

## 9. 实施顺序与退出条件

① As-Is 与冻结（写者=1）；② 归档分区/异步化+冻结 `archiveColdData`（MVE-1/2/9）；③ 身份桥（5 类越权）；④ ES 门禁（MVE-3/8）；⑤ Portal 单域灰度（30 天无未解释差异）；⑥ 湖仓 Bronze/Silver/Gold POC（三路对账）。步骤 6 不作为步骤 5 硬前置。

---

## 10. C-P0 关闭映射

| P0 | 章节 | 验收 |
|---|---|---|
| C-P0-1 鉴权 | §6 | `/base`、`/sync`、`/portal` 401/403；越权/伪造/过期/缓存 |
| C-P0-2 归档/Bronze | §5 | MVE-1/2/9；Kafka↔Bronze 对账 |
| C-P0-3 Backend 第二面 | §2/§3 | 矩阵签字；写路径逐条；`snapshot-flow` 30 天无新增 |
| C-P0-4 plateKey/cid | §7 | 30 天重放一致；HMAC 只在湖仓 |
| C-P0-5 452/契约 | §3/§9 | 452 行 100% 处置码；OpenAPI；旧路由冻结 |
| C-P0-6 指标字典 | §7 | 每展示数字一个 metricId；阈值+样本 |
| C-P0-7 ES | §8 | MVE-3/8；五步 Runbook |
| C-P0-8 可运维性 | §8 | 2 副本无重复；导出持久化/审批；开关/回退 |

---

## 11. 未决与最易被攻击点

未决：生产基线、GaussDB CDC/复制槽、OBS/Catalog/Trino、保留/PII、RTO/RPO/成本、452/OpenAPI/Metric Registry。

最易被攻击：① Backend 去写化依赖未知生产开关；② “单一写入者”需部署约束；③ Bronze `plate_raw` 加密成本；④ `dws_*` 例外与“API 唯一入口”张力；⑤ ES activate 后回退窗口未量化。

---

## 12. 结论

核心不是加组件，而是把三条隐含假设改成可验收决定：① 归档不是 Bronze（append-only、复合键、异步写）；② Backend 不是只读（先列所有权、再去写化）；③ API 多实例不是默认（先拆调度/加锁）。三者落地前，湖仓/Gold/全量迁移不具备生产条件；单域 Portal 灰度、身份桥、归档分区可先做，且不依赖湖仓 POC。
