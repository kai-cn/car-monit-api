# 数字大脑 × 车辆监测 × 湖仓：总体架构 v0.2.1

> 环境重置后重建（等价版本）：结论、B1–B8 决定、证据与验收口径不变；行号以当前基线 commit 为准。

- 版本：v0.2.1（Round 3 修订，回应 C 的 B1–B8）
- 日期：2026-12-10
- 上游：`round3/architecture-v0.2.md`、`round3/redteam-review-v0.2.md`、`round3/spec-v0.2.md`、`round2/consensus-map.md`
- 状态：**架构可转 CONDITIONAL**；Spec 需同步修订 B2/B4/B5/B7/B8
- 路径缩写：`API/`=`/workspace/audit/repos/car-monit-api`；`BE/`=`/workspace/audit/repos/car-monit-backend`；`PT/`=`/workspace`

---

## 1. 对 C 的逐条回应（B1–B8）

| ID | 判定 | 决定（唯一） | Spec 必改 |
|---|---|---|---|
| **B1** 归档权威 | **接受（更严格“禁止”）** | **Bronze 权威=独立 Kafka Archive Consumer（append-only）**；`ods_raw_event_archive` 永不是 Bronze 权威/回补源；**v1 禁止 DB 回填，不设 `archive_fidelity`**；未来若坚持 bootstrap 须另立 ADR-ARCH-01b。 | §7.2 L2、§7.3 第 2 条 |
| **B2** token 查询 | **接受** | **v1 不做 HMAC token 在线查询**；在线用受用户鉴权保护的 legacy 车牌/`vehicleRef`；`plateToken` 只作湖仓输出，不建反查库。 | §4.2 `^hmac:`、§4.2 `plateToken` 入参、§6.3 边界 |
| **B3** Auth 依赖 | **部分接受** | UUM 契约化（`GET /api/uum/v1/users/{sub}/org-scopes`，SLA/缓存/fail-closed）；JWKS 90 天/7 天重叠/±30s；5 类越权测试；UUM 接口 Owner 待确认。 | §5.1 第 2 条 |
| **B4** 导出身份 | **接受** | **API 导出必须用户 JWT+审批**；Backend 是审批唯一入口，API 是执行/下载唯一入口；共享 `X-Internal-Token` 不得用于用户导出，仅运维重跑。 | §5.4、§9.4 |
| **B5** `dws_*` | **接受** | **M5 只针对车辆指标域**；逃费/稽核/收入/预警 `dws_*` 归 Backend 本地业务域，单列 `M5-B`；`DwsEtlService` 迁出 API 到 **`dws-worker`**（Owner=Backend）。 | M5、§9.3 加范围限定 |
| **B6** 调度/物化 HA | **接受** | `car-monit-scheduler`、`metrics-materializer` 各 2 副本；**唯一 DB advisory lock + `leader_epoch` fencing**；30s 租约/10s 续租/≤60s 切换；旧 leader 写被拒。 | §9.5 |
| **B7** Bronze 键 | **接受** | `ingest_id` 仅物理键；`dedupe_key` 三分支；**每次投递物理追加一行**，`is_duplicate/duplicate_of`；空版本 `SOURCE_VERSION_UNKNOWN`；`payload_hash` 按 JCS 五字段。 | §7.2 规则 |
| **B8** ES 门禁 | **接受** | 五步 Runbook（bootstrap→backfill→verify→activate→sync/reconcile）+ 命令/Owner/预算/版本域/回退。 | §10 |

**结论**：B1/B4/B5/B6/B7/B8 完全接受；B2 接受推荐边界；B3 只接受“契约化”，UUM 实际接口未在仓库中可验证，列为待确认项。

---

## 2. As-Is 数据所有权矩阵（要点）

| 对象 | 现状写入者 | 现状读取者 | DDL/分区 | 目标 Owner | 证据 |
|---|---|---|---|---|---|
| `zdata_trail_fitting`（日分区） | Flink `TrailFittingJdbcSink` | API `/base/sysutil/*`；Backend `/base/fitting/*` | API 日分区；Backend 月任务（PG 方言对 MySQL，大概率失败） | API | `API/car-monit-flink/deploy/sql/02-trail-tables.sql:17-42,53-70`；`BE/.../ZdataTrailFittingMapper.xml:54,80,101`；`BE/.../PartitionMaintenanceTask.java:34-37,48` |
| `zdata_trail_tracks`（`enter_time` 月分区） | 无活跃写入者被证实；API `SysUtilServiceImpl:215` 标“作废” | Backend `/base/trailtracks/*`、`/manager/cartrackinfo` 部分 | 现网 DDL 分区父表 | API（迁移后退役） | `API/.../domain/ZdataTrailTracks.java:28`；`BE/.../ZdataTrailTracksController.java:23,32,44`；`BE/.../ZdataTrailTracksMapper.xml:74,92`；`docs/jl_data01-26-11-30.sql:20920-20946` |
| 8 张 ODS | Flink `RawOdsJdbcSink`；Backend `SnapshotFlowKafkaConsumerV2` 月分表/降级 `..._addcode` | API；Backend 管理页 | Flink 建表/API 日分区；Backend 月任务 | API | `API/.../enumtype/StateType.java:26-70`；`API/.../sink/RawOdsJdbcSink.java:319-353`；`BE/.../SnapshotFlowKafkaConsumerV2.java:227,241`；`BE/ruoyi-admin/.../application.yml:315-317,357-359` |
| `ods_raw_event_archive`（无分区） | Flink `RawOdsJdbcSink`（同事务） | `TrailVerifier` 计数 | 无 `PARTITION BY` | API 运维副本 | `API/.../02-trail-tables.sql:77-92`；`API/.../og/12-archive-table.sql:4-6`；`API/.../RawOdsJdbcSink.java:123-135,238-241` |
| `search_sync_outbox_v2` | Flink `TrailFittingJdbcSink`（同事务） | Flink `OutboxRelay`、API `SearchSyncConsumer`（默认关） | 无清理 | API | `API/.../05-outbox-v2.sql:49-64`；`API/.../TrailFittingJdbcSink.java:124,429`；`API/.../application.yml:351` |
| ES `snapshot_flow`/`fee_records`/`trail_fitting` | Flink `search-sync`；API Outbox relay（默认关） | API（仅 `engine=es`；默认 legacy） | `auto-create=false`、`attach-ilm=false` | API | `API/.../application.yml:206-222,323`；`API/.../sync/EsBulkSink.java:174-195`；`API/.../sync/BulkRequestBuilder.java:21-32` |
| ES `snapshot-flow` | Backend `SnapshotFlowElasticsearchService` | Backend 自身 | Backend 启动/模板 | 退役/合并 | `BE/ruoyi-admin/.../application.yml:342-346`；`BE/.../SnapshotFlowElasticsearchService.java:50,64,119` |
| Kafka `device-raw-data` | IoTDA/适配器 | Flink | — | API | `API/.../PipelineOptions.java:32`；`API/.../docker-compose.full.yml:72`；`API/.../upgrade-stack.sh:99` |
| Kafka `ods-rt-szdn-snapshot-flow` | 外部生产者 | Backend 消费组 | — | API | `BE/ruoyi-admin/.../application.yml:315-319` |
| Redis `trail:live:*` | Flink `RedisLiveTrailSink` | API | TTL | API | `API/.../RedisLiveTrailSink.java:110-111` |
| Redis 门户 Key | 旧任务（生产者未证） | Portal | 未证 | Portal 兼容模型 | `PT/.../ElectromechanicalConstant.java:14-18,479` |
| `dws_escape_daily`/`dws_income_daily`/`dws_warning_section_daily` | API `DwsEtlService`（默认关） | API `BigScreenStatsService`（默认关） | — | Backend 业务域 | `API/.../007_dws_tables.sql:49,65,81`；`API/.../DwsEtlService.java:26,47,98-128`；`API/.../application.yml:378,382` |

**三条硬结论**：① 双采集（`device-raw-data` vs `ods-rt-szdn-snapshot-flow`；Backend 主库 MySQL `carmonitdb`，`BE/.../application-druid.yml:10`）；② 双 ES（`snapshot_flow` vs `snapshot-flow`，`cid` 进入前者 `_id`，`BulkRequestBuilder.java:21-23`）；③ 双分区（API 日 vs Backend 月，Backend 任务方言不匹配，是否执行待核验）。

---

## 3. 目标职责与 Backend 去写化

| 系统 | 拥有 | 可读 | 禁止 |
|---|---|---|---|
| Portal | 门户/大屏/视频/业务管理 | BFF→API；专业适配器 | 直连 GaussDB/ES/Kafka/Flink/Iceberg/Trino |
| Backend | 管理端/权限/业务编排/**本地业务库**/审批 | `TrafficApiClient`；本地业务库 | 消费车辆 Kafka、写 ODS/轨迹、写车辆 ES、维护车辆分区 |
| API | 在线流水/轨迹/GaussDB/ES/Redis/导出/指标 API | GaussDB/ES/Redis/Gold | 直连 Iceberg/Trino；暴露 DB；运行 Backend 业务 ETL |
| 湖仓 | Kafka 归档、Bronze/Silver/Gold、重算、分析 | Kafka/OBS/Catalog | 在线 OLTP；被 Portal/Backend 直连 |

**去写化顺序**：① 盘点/冻结（确认 `SnapshotFlowKafkaConsumerV2` 是否启用）→ ② 迁读（`/base/fitting/*`、`/base/trailtracks/*`、`/manager/cartrackinfo` 逐子路径）→ ③ 迁写（月分表/ES）→ ④ 退役（consumer/ES/月任务/`zdata_trail_tracks`）→ ⑤ 证明（单写入者、`snapshot-flow` 30 天无新增）。`/manager/cartrackinfo/listByCarId` 注释已写“在线列表统一走 api；不再回写本地 `zdata_trail_tracks`”（`BE/.../CarTrackInfoController.java:105`），但 `/list`/`/export` 仍混合 HTTP+本地 Mapper，须逐项核对。

---

## 4. 数据流

| 链路 | 路径 | 故障域 | offset/checkpoint | 权威 | 回放 |
|---|---|---|---|---|---|
| L1 在线 | 设备→`device-raw-data`→Flink→GaussDB+Outbox→ES/Redis | Flink/DB/ES | Kafka offset+checkpoint | GaussDB | Kafka 重放/Outbox 重投 |
| L2 归档 | Kafka→独立 Archive Consumer→OBS/Iceberg Bronze | Archive/OBS/Catalog | 独立 group/checkpoint/watermark | Iceberg（切换后） | Kafka offset |
| L3 湖仓 | Bronze→Flink/Spark→Silver→Gold | 湖仓计算/Catalog | snapshot+checkpoint | Iceberg | snapshot 重算 |
| L4 Portal | Portal→BFF→API→GaussDB/ES/Redis/Gold | API/存储 | 无 offset；`asOf` | 各存储 | 读模型重建 |

硬约束：L1/L2 不同 group/checkpoint/资源池；L2 滞后不改变 L1 提交；L4 不允许 Portal 拼接多存储裸结果。

---

## 5. 归档权威与 Bronze（B1/B7）

| 层 | 角色 | 权威 | 保留 | 说明 |
|---|---|---|---|---|
| Kafka | 实时缓冲 | 否 | 168h/24h，生产待定 | 非历史依据 |
| `ods_raw_event_archive` | 在线排查副本 | **否** | 需加 TTL | 永不作 Bronze 权威/回填源 |
| Iceberg Bronze | 长期原始历史 | **是（切换后）** | 待签 | 仅 Kafka Archive Consumer 写 |

**v1 禁止回填**：不设 `archive_fidelity`，不承诺从 DB 归档恢复完整历史；若未来坚持 bootstrap，另立 ADR-ARCH-01b + MVE-A。

**为什么现有归档不能作 Bronze**：① 与 ODS 同事务（`RawOdsJdbcSink.java:238-241,319-353`）；② `event_id` 单主键+`ON CONFLICT DO NOTHING`（`02-trail-tables.sql:78`；`RawOdsJdbcSink.java:126-130`）→ UPDATE 丢失；③ DELETE 在解析器被拒（`EnvelopeParser.java:111-115`）；④ 无 `source_version`/`payload_hash`（`02-trail-tables.sql:77-92`）；⑤ 无分区/保留（`og/12-archive-table.sql:4-6`）；⑥ `plate_raw` 明文（`02-trail-tables.sql:81-82`）。

**Bronze 键（B7）**：物理键 `ingest_id`；`dedupe_key`：有版本 `event_id|source_version|operation`；无版本有 offset `event_id|offset:{topic}:{partition}:{offset}`；都无 `event_id|operation|payload_hash` 并标 `SOURCE_VERSION_UNKNOWN`。每次投递写一行；重复标 `is_duplicate=true`/`duplicate_of`；空版本不猜测、不覆盖，Silver 保留多版本告警；`payload_hash=SHA-256(JCS({source_system,source_event_type,source_key,operation,payload}))`，排除 `ingest_time/kafka_offset/ingested_at/raw_ref`；DELETE 写 tombstone。MVE-1 按 Spec §7.2.2 golden 行数执行。

**对账**：Kafka↔Bronze 按 `topic/partition/offset`、`eventId`、`payloadHash`；七类差异；DB 归档只作旁路核对，不参与权威合并。RPO：`retention ≥ 停机(≤4h)+追平(≤2h)`。

---

## 6. 身份、权限与导出（B2/B3/B4）

- 身份桥：UUM 不透明 token（`PT/.../SsoController.java:102`）→ BFF 校验→查全部可授权机构→RS256 JWT→API JWKS 验签；claims `iss/aud/sub/tenantId/orgScopes/sectionScopes/roles/permVersion/exp≤300s/jti`。
- UUM 契约：`GET /api/uum/v1/users/{sub}/org-scopes?tenantId=...&includeSections=true`；缓存命中 P95≤100ms、回源≤500ms、可用性≥99.9%、BFF 超时 300ms；Redis `uum:orgscope:{tenant}:{sub}:{permVersion}` TTL 300s、本地 30s、负缓存 30s；**fail-closed**：UUM 超时/5xx/不完整→503 `AUTHZ_UPSTREAM_UNAVAILABLE`，禁止单 org/空 org/“上次成功”放行；`orgScopes=[]`→403。
- JWKS：RS256、90 天轮换、7 天重叠、7 天旧 key 保留；吊销=移除 key+`jti` denylist；API 缓存 300s、未知 `kid` 单次刷新；时钟 ±30s。
- 在线查询：统一 `POST /api/v1/portal/vehicles/trajectory`，body `vehicleRef{scheme,value,partialPlate,plateColor}`；不接受 `hmac:v...`；响应 `plateMasked`；`plateToken` 仅湖仓输出。
- 缓存键：`dbp:{env}:{tenant}:{domain}:{metricVersion}:{scopeHash}:{permVersion}:{grain}:{timezone}:{from}:{to}:{cutoff}:{queryHash}`；`grain` 含 `FIVE_MIN|HOUR|DAY`。
- 保护范围：`/base/**`、`/api/v1/portal/**`、`/api/v1/large/**`、`/api/v1/large/sync/**`；`/api/v3/export/**` 用户 JWT+审批；其余 `/api/v3/**` 内部 token+mTLS+allowlist。
- 导出：API 必须用户 JWT+审批；Backend 审批唯一入口（审批 UI/记录/`approvalId`），API 执行/下载；全字段默认审批；共享 token 只运维重跑；`export_task` 持久化+对象存储+签名 URL（TTL≤7 天）+审计。MVE-6。

---

## 7. 存储与 Gold（B5）

- GaussDB=在线 SoR；ES=可重建投影；Redis=缓存/读模型；Iceberg=历史/重算/分析；Trino 只分析。
- 单一写入者：车辆指标域以 Iceberg Gold 为权威，由湖仓 Gold 作业写；在线读 `ads_*`/Redis 由单物化器写。逃费/稽核/收入/预警 `dws_*` 归 Backend 本地业务域，写者 `dws-worker`，`X-Data-Source=BACKEND_LEGACY_DB` 是预期值；M5 仅车辆域，`M5-B` 单列；退出条件另立 ADR-ARCH-08（MySQL CDC/增量→DWD→Gold）。MVE-4。
- `dws-worker` 部署：1–2 副本+DB lock，Owner=Backend；`DwsEtlService` 硬编码 `jl_data01.`（`:26`）随迁出修正。
- plateKey/cid：在线 `plateKey` 规范化车牌（`PlateNormalizer.java:69`），`cid=md5(plateKey|firstPointUuid)`（`Hashing.java:83-84`），ES `_id=trail:<cid>`（`BulkRequestBuilder.java:21-23`），Redis `trail:live:*`；湖仓 `plateToken=HMAC(KMS keyVersion, plateGroupKey)` 只分析、不回写 cid；cid 依赖首点顺序（`TrailAggregateFunction.java:225-233,268-290`），不作可重建主键。

---

## 8. 部署、HA 与 ES 门禁

- 部署单元：Portal/Backend/API/`car-monit-scheduler`（2 副本+DB lock）/`metrics-materializer`（2 副本+DB lock）/`dws-worker`（1–2 副本+DB lock，Backend）/`export-worker`（2 副本，API）/Kafka/Flink/GaussDB/ES/Redis/OBS/Catalog/Trino。
- 选主（B6）：`pg_try_advisory_lock`；`leader_epoch(lock_name, epoch, owner, updated_at)`；锁 key `car-monit-scheduler`/`metrics-materializer`/`dws-worker`；30s 租约、10s 续租、≤60s 切换；写带 epoch，旧 leader 被拒。MVE-5。
- Flink：现状 `hashmap`+本地 `file://` checkpoint（`PipelineOptions.java:45`；`docker-compose.full.yml:108-111,137-140`）；生产 BOM 强制 RocksDB+对象存储/HDFS。
- ES 五步（B8）：基线 `engine=legacy`（`:323`）、`auto-bootstrap=false`（`:332`）、`sync=false`（`:351`）、`reconcile=false`（`:365`）、`attach-ilm=false`（`:222`）。步骤：`POST /api/v3/es/bootstrap?monthsBack=13&monthsForward=1`（≤10min）→ `POST /api/v3/sync/backfill?table=...`（≤4h/表）→ `GET /api/v3/es/readiness`+`POST /api/v3/sync/reconcile`（≤30min）→ `POST /api/v3/es/activate?engine=es`（≤5min）→ 开 sync/reconcile（观察 1h）→ 回退 `activate?engine=legacy`（≤5min，旧索引保留 ≥7 天）。版本域：`CDC_LSN`/`OUTBOX_SEQ`/`REBUILD` 不混用；禁止 1e14 回灌（`docs/flink/10:1243`）；`REBUILD`/`payloadHash` 对账为实施前产物。

---

## 9. 实施顺序

① As-Is 矩阵+Backend 冻结；② 归档分区/异步化+冻结 `archiveColdData`（MVE-1/2/9）；③ 身份桥+UUM 契约+导出（5 类越权+MVE-6）；④ ES 门禁（MVE-3/8）；⑤ Portal 单域灰度（30 天无差异）；⑥ 湖仓 Bronze/Silver/Gold POC（三路对账）。步骤 6 不作为步骤 5 硬前置。

---

## 10. C-P0 关闭映射

| P0 | 章节 | 验收 |
|---|---|---|
| C-P0-1 鉴权 | §6 | `/base`、`/sync`、`/portal` 401/403；UUM down 拒绝；JWKS 轮换/时钟 |
| C-P0-2 归档/Bronze | §5 | MVE-1/2/4/9；Kafka↔Bronze 对账 |
| C-P0-3 Backend 第二面 | §2/§3 | 矩阵签字；写路径逐条；`snapshot-flow` 30 天无新增 |
| C-P0-4 plateKey/cid | §7 | 30 天重放一致；token 不查询在线 |
| C-P0-5 452/契约 | §3/§9 | 452 行 100% 处置码；OpenAPI；旧路由冻结 |
| C-P0-6 指标字典 | §7 | 每展示数字一个 metricId；5 时间窗阈值；5min grain |
| C-P0-7 ES | §8 | MVE-3/8；五步 Runbook；内容对账 |
| C-P0-8 可运维性 | §8/§6 | 2 副本 24h 无重复；导出持久化/审批；开关/回退 |

---

## 11. 仍待签字/POC

UUM 接口/SLA、生产基线、GaussDB CDC/复制槽与 retention、OBS/Catalog/Trino 版本、数据保留/PII、RTO/RPO/成本、`zdata_trail_tracks` 写入者、Backend 月分区任务是否执行、导出审批接口、`REBUILD`/`payloadHash` 实现。

---

## 12. 结论

B1–B8 已收敛为可验收决定：归档权威唯一（禁止 DB 回填）、在线查询用 `vehicleRef`、UUM/JWKS 契约、导出用户身份、`dws_*` 归 Backend、DB 选主+fencing、Bronze 追加语义、ES 五步门禁。**架构可转 CONDITIONAL**，前提是 Spec 同步 B2/B4/B5/B7/B8，且 UUM 与 `REBUILD` 实现落地。
