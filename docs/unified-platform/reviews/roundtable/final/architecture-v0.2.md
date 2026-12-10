# 数字大脑 × 车辆监测 × 湖仓：总体架构 v0.2.2

- 版本：v0.2.2（Round 3 修订，回应 C 的 R3-1～R3-6）
- 日期：2026-12-10
- 上游：`round3/architecture-v0.2.1.md`、`round3/redteam-review-v0.2.1.md`、`round3/spec-v0.2.1.md`、`round2/consensus-map.md`
- 状态：**架构 CONDITIONAL**；本版目标是把文本层阻断清零，使 Spec v0.2.2 可逐字复制 §1 的共享块
- 规则：事实引用给文件:行；不修改源码；不复述密钥值

路径缩写：`API/`=`/workspace/audit/repos/car-monit-api`；`BE/`=`/workspace/audit/repos/car-monit-backend`；`PT/`=`/workspace`；`S02..S05`=Spec v0.1 对应文档。

---

## 0. 对 C R3-1～R3-6 的逐条回应

| ID | 判定 | 修订决定 | 修订位置 |
|---|---|---|---|
| **R3-1** B7 重复语义 | **接受** | **append-only：每次投递仍写一行**；物理键 `ingest_id`；逻辑重复标 `is_duplicate=true`/`duplicate_of=<首个 ingest_id>`；同时写 **`ingest_audit`** 审计行。删除“完全重复跳过物理行 / 只计 `bronze_duplicate_total`”的表述；`bronze_duplicate_total` 仅作指标，不是行数口径。空 `sourceVersion` 统一用 **`SOURCE_VERSION_UNKNOWN`**，不再使用旧枚举名。 | §1.1、§5.3、§12 |
| **R3-2** B2 轨迹端点 | **接受** | 在线轨迹统一为 **`POST /api/v1/portal/vehicles/trajectory`**，`vehicleRef` 放 **body**；删除 path 参数版本。`vehicleRef` schema 固定 `scheme=LEGACY_PLATE`，并含 `partialPlate`/`plateColor` 兼容标志。`plateToken` 仅湖仓输出，在线 API 不接受。 | §1.2、§6.2、§12 |
| **R3-3** B3 fail-closed | **接受** | **不缓存“上次成功的授权 scope”作为降级依据**。30s 本地缓存**只允许缓存 UUM 成功响应**，且命中时必须 `uum_healthy=true`；UUM 超时/5xx/断路器 open 时**即使缓存未过期也直接 503** `AUTHZ_UPSTREAM_UNAVAILABLE`。`orgScopes=[]` → 403。UUM 接口 Owner/签字列为条件。JWKS 90 天/7 天重叠/±30s。 | §1.3、§6.3、§11 |
| **R3-4** B4 导出审批 | **接受** | 定义 **`approvalToken`**（Backend 签名 JWT：`approvalId/userId/orgScopes/mode/type/timeRange/fields/exp/jti`）；API **验签 + 调 Backend introspection** 校验状态；无有效 token/approvalId → **403**；共享 `X-Internal-Token` 不得用于用户导出。 | §1.4、§6.4、§12 |
| **R3-5** B5/B6 | **接受** | `dws-worker` 进入部署清单与 Owner（Backend 业务域）；选主**统一为 DB advisory lock**，删除 Redis 二选一；给出 `leader_epoch(lock_name, epoch, owner, updated_at)` DDL、锁 key、30s 租约/10s 续租/≤60s 切换、旧 leader fencing 验证。 | §1.5、§8.2、§8.3 |
| **R3-6** B1 历史缺口 | **接受** | 定义 **`bronze_start_at`** 与 **`pre_bronze_gap`** 清单；Bronze 权威**只从 `bronze_start_at` 起**；缺口范围/可接受性由业务 Owner 签字；**禁止 DB 回填**；架构术语与 Spec 统一。 | §1.6、§5.1、§11 |

> 结论：R3-1～R3-6 全部接受，无“部分接受”。B8 不新增阻断，但 `REBUILD` 域与 `payloadHash` 对账列为实施前产物（§8.4）。

---

## 1. 与 Spec v0.2.2 的共享文本块（必须逐字复制）

> 以下 6 块是架构与 Spec 的唯一文本源；Spec v0.2.2 不得改写字段名、路径、枚举值或行数规则。

### 1.1 Bronze 追加、重复与审计（R3-1）

- **append-only**：每次投递都写一行 `bronze_raw_event`，物理键 `ingest_id`（ULID，Archive Consumer 生成，全局唯一）。
- **`dedupe_key`**：
  1. `source_version` 非空：`event_id|source_version|operation`；
  2. `source_version` 为空且 Kafka 位点存在：`event_id|offset:{topic}:{partition}:{offset}`；
  3. 两者都无：`event_id|operation|payload_hash`，并标 `version_quality=SOURCE_VERSION_UNKNOWN`。
- **重复**：若 `(dedupe_key,payload_hash)` 已存在，仍写一行，标 `is_duplicate=true`、`duplicate_of=<首个 ingest_id>`；`bronze_duplicate_total=count(is_duplicate=true)`。
- **空 `source_version`**：不猜测版本、不覆盖旧行；同 `event_id` 不同 payload 且无版本时标 `version_quality=SOURCE_VERSION_UNKNOWN`；Silver 不自动选“最新”，保留多版本并告警，等待源补版本或人工修复。
- **`payload_hash`**：对 `{source_system, source_event_type, source_key, operation, payload}` 做 RFC 8785（JCS）规范化，UTF-8，SHA-256 小写 hex；**排除** `ingest_time/kafka_offset/ingested_at/raw_ref`；DELETE 的 `payload` 为空对象，但业务键仍参与。
- **`ingest_audit`**：只对 `EXACT_DUPLICATE`/`PAYLOAD_CONFLICT`/`DELETE_TOMBSTONE` 写审计行，不参与 Bronze/Silver 合并；不是每次投递 1:1。
- **`archive_source`** 仅 `KAFKA`/`REPAIR`；不存在 `DB_BACKFILL`。

**`ingest_audit` DDL（唯一版本，与 spec-v0.2.2 §7.2.3 逐字一致）**：

```sql
CREATE TABLE ingest_audit (
  audit_id        varchar(26) PRIMARY KEY,      -- ULID
  ingest_id       varchar(26) NOT NULL,         -- 本次重复行
  duplicate_of    varchar(26) NOT NULL,         -- 首个 ingest_id
  dedupe_key      varchar(512) NOT NULL,
  payload_hash    varchar(64) NOT NULL,
  event_id        varchar(128) NOT NULL,
  source_system   varchar(64) NOT NULL,
  reason          varchar(32) NOT NULL,         -- EXACT_DUPLICATE / PAYLOAD_CONFLICT / DELETE_TOMBSTONE
  detected_at     timestamptz NOT NULL DEFAULT now(),
  detail          jsonb
);
CREATE INDEX idx_ingest_audit_dedupe ON ingest_audit(dedupe_key, detected_at);
```

- 每次检测到 `(dedupe_key,payload_hash)` 已存在：Bronze 仍写一行（`is_duplicate=true`、`duplicate_of`），并在 `ingest_audit` 写 **一条** `EXACT_DUPLICATE`；`bronze_duplicate_total=count(is_duplicate=true)`（指标别名 `duplicate_count`）。
- 同 `dedupe_key` 但 `payload_hash` 不同：Bronze 写新行，`is_duplicate=false`，`ingest_audit` 写 `PAYLOAD_CONFLICT`（不覆盖、不静默）；DELETE 的重放写 `DELETE_TOMBSTONE`。
- `ingest_audit` 只审计，不参与 Silver 合并；保留期与 Bronze 一致，可单独导出。

**行数规则（MVE-6 期望值，与 spec-v0.2.2 §7.2.2 一致）**：

| 场景 | Bronze 行数 | `is_duplicate` | `ingest_audit` 行数 |
|---|---:|---:|---:|
| 相同 INSERT ×3 | 3 | 2 | 2（EXACT_DUPLICATE） |
| INSERT(v1)+UPDATE(v2) | 2 | 0 | 0 |
| 空版本、不同 payload ×2 | 2 | 0（`SOURCE_VERSION_UNKNOWN`） | 0 |
| 同 eventId 不同 payload、无版本/无 offset | 2 | 0（`SOURCE_VERSION_UNKNOWN`） | 0 |
| 同 sourceVersion、payload 不同 | 2 | 0（`PAYLOAD_CONFLICT`） | 1（PAYLOAD_CONFLICT） |
| DELETE 重放 | 1（tombstone） | 0 | 1（DELETE_TOMBSTONE） |

> 注：`bronze_duplicate_total` 是 Prometheus 指标，不是表行数；不得用它替代 `is_duplicate` 计数。

### 1.2 在线轨迹端点与 `VehicleRef`（R3-2）

**唯一端点**：`POST /api/v1/portal/vehicles/trajectory`（body 含 `vehicleRef`；无 path 参数）。

```json
{
  "vehicleRef": {
    "scheme": "LEGACY_PLATE",
    "value": "赣B21E85",
    "partialPlate": false,
    "plateColor": "BLUE"
  },
  "startTime": "2026-12-09T00:00:00Z",
  "endTime": "2026-12-10T00:00:00Z",
  "states": ["COMPLETE"],
  "fields": ["eventTime", "lon", "lat"],
  "page": { "limit": 50, "cursor": null }
}
```

`VehicleRef` schema：

| 字段 | 必填 | 规则 |
|---|---|---|
| `scheme` | 是 | 固定 `LEGACY_PLATE`；其他值 400 |
| `value` | 是 | 规范化车牌/车辆标识；`partialPlate=true` 时允许前缀/片段，长度≥2（`application.yml:328` `min-plate-fuzzy-length=2`） |
| `partialPlate` | 否 | 默认 `false`；`true` 时启用 partial-plate 兼容 |
| `plateColor` | 否 | 车牌颜色码；仅用于消歧，不参与授权 |

规则：

- 路径中**不接受** `hmac:v...` token；传 token → 400 `INVALID_VEHICLE_REF`。
- 响应只回 `plateMasked`，不回明文；`plateToken` 仅湖仓分析输出。
- 必须用户 JWT + `plate:read` 权限 + 审计；`orgScopes` 与查询范围求交。
- MVE-2：token → 400；legacy `vehicleRef` → 200；`partialPlate=true` 的片段查询按兼容规则返回。

### 1.3 UUM 授权与 JWKS（R3-3）

**唯一 UUM 契约**（现有 UUM 是否有同形接口待 Owner 确认）：

- 路由：`GET /api/uum/v1/users/{sub}/org-scopes?tenantId={tenant}&includeSections=true`。
- 认证：BFF 服务身份（mTLS/OAuth2 Client Credentials）+ `X-Client-Id: portal-bff`、`X-Request-Id`。
- 响应：`userId, tenantId, permVersion, generatedAt, sourceVersion, orgScopes[{orgCode, orgLevel, sectionCodes[], roles[], validFrom, validTo}]`。
- SLA：缓存命中 P95≤100ms、回源 P95≤500ms、可用性≥99.9%、BFF 超时 300ms。

**fail-closed 唯一规则**：

1. BFF 只允许缓存 **UUM 成功响应** 30s（本地）；缓存键 `uum:orgscope:{tenant}:{sub}:{permVersion}`。
2. 命中缓存时必须 `uum_healthy=true`（断路器 closed）；UUM 超时/5xx/断路器 open 时，**即使缓存未过期也直接 503** `AUTHZ_UPSTREAM_UNAVAILABLE`。
3. **禁止**把“上次成功的授权 scope”作为降级依据；禁止单 org、空 org、全省放行。
4. `orgScopes=[]` → 403；`sectionScopes` 同理；`orgCodes` 只是筛选，越界 403。
5. UUM 接口 Owner/签字是 CONDITIONAL 条件；未签字前按“接口不存在”实现 fail-closed。

**JWKS**：BFF `/.well-known/jwks.json`，仅 RS256；轮换 90 天、新 key 提前 7 天、旧 key 停签后保留 7 天；吊销=移除 key + `jti` denylist（TTL=exp）；API 缓存 300s、未知 `kid` 单次强制刷新、刷新失败 401/503；时钟偏差 ±30s，校验 `nbf/iat/exp/aud/iss`。

### 1.4 导出 `approvalToken`（R3-4）

**唯一流程**：Backend 审批唯一入口 → 签发 `approvalToken` → API 验签 + introspection → 执行/下载。

`approvalToken` claims（Backend 签名 JWT，RS256）：

| claim | 必填 | 说明 |
|---|---|---|
| `iss` | 是 | `car-monit-backend` |
| `aud` | 是 | `car-monit-api` |
| `sub` | 是 | 申请用户 userId |
| `approvalId` | 是 | 审批单号 |
| `orgScopes` | 是 | 审批通过的机构范围 |
| `mode` | 是 | `DISPLAY`/`FULL` |
| `type` | 是 | `SYNC`/`ASYNC` |
| `timeRange` | 是 | `{from,to}` |
| `fields` | 是 | 允许导出的字段集合 |
| `exp` | 是 | ≤600s |
| `jti` | 是 | 重放/审计 |

**API 校验（缺一不可）**：

1. 验签（Backend JWKS，RS256，`kid`）。
2. `claims.sub` == 用户 JWT `sub`；`claims.orgScopes ⊆ 用户 JWT orgScopes`；`mode/type/timeRange/fields` == 请求。
3. 调 **Backend introspection**：`POST /api/backend/v1/approvals/{approvalId}/verify`（mTLS/服务身份），body 含 `approvalToken`；返回 `{status: APPROVED/REVOKED/EXPIRED/USED_UP, approvedBy, remainingUses, boundUserId, boundOrgScopes, boundFields, boundTimeRange}`。
4. `status != APPROVED` 或绑定不一致 → **403** `APPROVAL_INVALID`；introspection 不可用 → **503**，不得放行。
5. 共享 `X-Internal-Token` **不得**用于用户导出；它只允许对已存在的 taskId 做运维重跑（不新建、不下载）。
6. 全字段导出默认审批；`export-approval` 现状 false（`BE/.../FeatureSwitchService.java:83`）必须改为 true 或由 API 强制覆盖。

### 1.5 调度选主 `leader_epoch`（R3-5）

**唯一选主**：DB advisory lock（PostgreSQL `pg_try_advisory_lock`），**不使用 Redis 锁**。

```sql
CREATE TABLE leader_epoch (
  lock_name   varchar(64) PRIMARY KEY,
  epoch       bigint NOT NULL DEFAULT 0,
  owner       varchar(128) NOT NULL,
  updated_at  timestamptz NOT NULL DEFAULT now()
);
```

- 锁 key：`car-monit-scheduler`、`metrics-materializer`、`dws-worker`（各自独立）。
- 获取：`SELECT pg_try_advisory_lock(hashtext(:lock_name))`；成功后
  `UPDATE leader_epoch SET epoch=epoch+1, owner=:pod, updated_at=now() WHERE lock_name=:lock_name RETURNING epoch`。
- 租约 30s、续租 10s；故障切换 ≤60s；旧 leader 的写必须带 `epoch`，写入端校验 `epoch >= current_epoch`，否则拒绝。
- 旧 leader 恢复后若 epoch 落后，只允许只读；不得写 ES/DWS/轨迹/分区。
- 验收（MVE-5）：2 副本 24h；`kill -9` leader；≤60s 接管；旧 leader 恢复后 0 写；ES/DWS/轨迹无重复。

### 1.6 Bronze 起点与历史缺口（R3-6）

- **`bronze_start_at`**：Archive Consumer 首次成功提交 Bronze 的 `ingest_time`（按 topic 记录）；Bronze 权威**只从该时刻起**。
- **`pre_bronze_gap`**：启动晚于 Kafka retention 时，逐 topic/partition 记录
  `{topic, partition, from_offset, to_offset, event_count_estimate, cause, signed_by, signed_at}`。
- 缺口范围与可接受性由**业务 Owner 签字**；未签字前，Bronze 不得称为“完整历史/长期权威”，只能称“自 `bronze_start_at` 起权威”。
- **禁止 DB 回填**；`ods_raw_event_archive` 只作在线排查副本（§5.1）。
- 术语统一：架构与 Spec 只用 `bronze_start_at` 与 `pre_bronze_gap`，不再使用 `bronze_gap`。

### 1.7 Spec v0.2.2 待同步差异（必须由 B 合入后才是“逐字一致”）

| # | Spec v0.2.2 现状 | 本架构 §1 的唯一文本 | 动作 |
|---|---|---|---|
| 1 | `VehicleRef` OpenAPI 仅 `scheme/value`（`spec-v0.2.2:204`） | §1.2 含 `partialPlate`/`plateColor` | Spec 补两字段，否则 R3-2 未闭合 |
| 2 | UUM 降级仍写“只允许 30s 本地缓存”（`:298`），与 fail-closed 有歧义 | §1.3：UUM 不可用即使缓存未过期也 503 | Spec 改为“缓存仅 UUM 健康时有效” |
| 3 | 导出仅 `approvalId`（`:647,657`），无 `approvalToken`/introspection | §1.4 `approvalToken` + introspection | Spec 补 claims/验签/introspection/403 |
| 4 | 选主写“DB advisory lock 或 Redis 锁”（`:683`） | §1.5 仅 DB advisory lock + `leader_epoch` DDL | Spec 删 Redis、补 DDL/锁 key |
| 5 | 部署清单未见 `dws-worker` 与 Owner | §8.1 有 `dws-worker`/Owner | Spec 补部署单元与 Owner |
| 6 | 只有 `pre_bronze_gap`（`:524`），无 `bronze_start_at` 定义 | §1.6 定义起点与权威范围 | Spec 补 `bronze_start_at` 术语 |

> 其余块（`ingest_audit` DDL/行数、`dedupe_key`、`payload_hash`、缓存键、ES 五步命令）已与 spec-v0.2.2 对齐，无需改动。

---

## 2. As-Is 数据所有权矩阵（与 v0.2.1 一致，修正项保留）

> `写入者`=当前代码/配置实际写；`读取者`=业务读；`DDL`=建表/分区/索引；**不是目标态**。

| 对象 | 现状写入者 | 现状读取者 | DDL/分区 | 保留 | 目标 Owner | 证据 |
|---|---|---|---|---|---|---|
| `zdata_trail_fitting`（GaussDB，日分区） | Flink `TrailFittingJdbcSink` | API `/base/sysutil/*`；Backend `/base/fitting/list`、`/base/fitting/{cid}` | API `ensure_trail_partition`（日）；Backend 月任务（PG 方言对 MySQL，大概率失败） | 无显式 TTL | API | `API/car-monit-flink/deploy/sql/02-trail-tables.sql:17-42,53-70`；`BE/.../ZdataTrailFittingMapper.xml:54,80,101`；`BE/.../PartitionMaintenanceTask.java:34-37,48` |
| `zdata_trail_tracks`（GaussDB，按 `enter_time` 月分区） | **无活跃写入者被证实**；API `SysUtilServiceImpl` 相关代码标“作废”（`:215`） | Backend `/base/trailtracks/list`、`/{uuid}`；`/manager/cartrackinfo` 部分子路径 | 现网 DDL 分区父表（`docs/jl_data01-26-11-30.sql:20920-20946`） | 无 | API（迁移后退役） | `API/.../domain/ZdataTrailTracks.java:28`；`BE/.../ZdataTrailTracksController.java:23,32,44`；`BE/.../ZdataTrailTracksMapper.xml:74,92` |
| 8 张 ODS | Flink `RawOdsJdbcSink`；Backend `SnapshotFlowKafkaConsumerV2` 写月分表，降级写 `..._addcode` | API 查询；Backend 管理页 | Flink 建表/API 日分区；Backend 月任务 | 无表级 TTL | API | `API/.../enumtype/StateType.java:26-70`；`API/.../sink/RawOdsJdbcSink.java:319-353`；`BE/.../SnapshotFlowKafkaConsumerV2.java:227,241`；`BE/ruoyi-admin/.../application.yml:315-317,357-359` |
| `ods_raw_event_archive`（无分区） | Flink `RawOdsJdbcSink`（与 ODS 同事务） | 仅 `TrailVerifier` 计数 | Flink 建表；无 `PARTITION BY` | 无；需加 TTL | API 运维副本（永不入 Bronze） | `API/car-monit-flink/deploy/sql/02-trail-tables.sql:77-92`；`API/.../og/12-archive-table.sql:4-6`；`API/.../sink/RawOdsJdbcSink.java:123-135,238-241` |
| `search_sync_outbox_v2` | Flink `TrailFittingJdbcSink`（同事务） | Flink `OutboxRelay`、API `SearchSyncConsumer`（默认关） | DDL；无清理 | 无上限（只改 SENT） | API | `API/car-monit-flink/deploy/sql/05-outbox-v2.sql:49-64`；`API/.../sink/TrailFittingJdbcSink.java:124,429`；`API/.../cdc/OutboxRelay.java:90,163`；`API/.../application.yml:351` |
| ES `snapshot_flow`/`fee_records`/`trail_fitting`（+`trail-fitting-v2-read`） | Flink `flink-trail-search-sync`；API Outbox relay（默认关） | API 查询（仅 `engine=es`；默认 `legacy`） | API `EsIndexManageService`（`auto-create=false`、`attach-ilm=false`） | ILM 已定义未挂载 | API | `API/.../application.yml:206-222,323`；`API/.../sync/EsBulkSink.java:174-195`；`API/.../sync/BulkRequestBuilder.java:21-32` |
| ES `snapshot-flow`（连字符） | **Backend** `SnapshotFlowElasticsearchService` | Backend 自身 Search | Backend 启动/模板 | 无 | 目标退役/合并 | `BE/ruoyi-admin/.../application.yml:342-346`；`BE/.../SnapshotFlowElasticsearchService.java:50,64,119` |
| Kafka `device-raw-data` | IoTDA/适配器 | Flink 在线 Job | — | 168h/24h | API | `API/.../config/PipelineOptions.java:32`；`API/.../docker-compose.full.yml:72`；`API/.../upgrade-stack.sh:99` |
| Kafka `ods-rt-szdn-snapshot-flow`（+DLQ） | 外部生产者 | **Backend** 消费组 | — | 168h | 目标 API | `BE/ruoyi-admin/.../application.yml:315-319` |
| Redis `trail:live:<plateKey>:<cid>` | Flink `RedisLiveTrailSink` | API 实时查询 | — | TTL | API | `API/.../sink/RedisLiveTrailSink.java:110-111` |
| Redis `GANTRY_CACHE`/`TOLL_CACHE`/`SERVICE_AREA_CACHE`/`LOCATION_PLATFORM_CACHE` | 旧任务（生产者未证） | Portal | — | 未证 | Portal 兼容读模型 | `PT/.../ElectromechanicalConstant.java:14-18,479`；`PT/.../LocationPlatformCache.java:16` |
| `dws_escape_daily`/`dws_income_daily`/`dws_warning_section_daily` | API `DwsEtlService`（默认关） | API `BigScreenStatsService`（默认关） | DDL | 无 | **Backend 业务域** | `API/.../sql/v3/007_dws_tables.sql:49,65,81`；`API/.../DwsEtlService.java:26,47,98-128`；`API/.../application.yml:378,382` |

**8 张 ODS**（`StateType.java:26-70`）：`ods_szdn_province_border_vehicle_weight_newstructure`、`ods_rt_szdn_snapshot_flow_addcode`、`ods_rt_szdn_snapshot_flow_provcapture_addcode`、`ods_cxzt_fwqclls`、`ods_rt_szdn_snapshot_flow_stationcapture_addcode`、`ods_lwzxsfsj_fee_records_01`、`ods_lwzxsfsj_fee_station_enter_01`、`ods_lwzxsfsj_fee_station_exit_01`。Enter/Exit 的 `sourceKey` 是 `id`（`:63-70`）。

---

## 3. 目标职责与 Backend 去写化

### 3.1 目标职责

| 系统 | 拥有 | 可读 | 禁止 |
|---|---|---|---|
| Portal | 门户/大屏/布局/分组/菜单/收藏；视频与业务管理入口 | BFF→API 获取车辆/收费/事件/指标；专业适配器获取视频/救援/天气/地图 | 直连 GaussDB/ES/Kafka/Flink/Iceberg/Trino；保存全省流水副本 |
| Backend | 管理端用户/角色/权限、业务配置、业务编排、**本地业务库（逃费/稽核/收入/预警）**、审批工作流 | `TrafficApiClient` 调 API；本地业务库 | 消费车辆事实 Kafka、写 ODS/轨迹、写车辆 ES、维护车辆事实分区 |
| API | 在线流水/轨迹/ODS、GaussDB、ES、Redis、导出、Portal 指标 API、导出执行与审批校验 | GaussDB/ES/Redis/Gold 读模型 | 直连 Iceberg/Trino；向 Portal 暴露 DB；运行 Backend 业务 ETL |
| 湖仓 | Kafka 原始归档、Bronze/Silver/Gold、历史重算、跨主题分析 | Kafka/OBS/Catalog；向 API 发布 Gold 物化 | 在线 OLTP；被 Portal/Backend 直连 |

### 3.2 Backend 去写化顺序

| 步 | 动作 | 覆盖对象 | 退出条件 | Owner |
|---|---|---|---|---|
| 1 盘点/冻结 | 出 §2 矩阵；确认 `SnapshotFlowKafkaConsumerV2` 是否生产启用；冻结新增写路径 | Kafka 消费、月分表、ES `snapshot-flow`、月分区 | 矩阵签字；写路径清单完整 | Backend+API |
| 2 迁读 | `/base/fitting/*`→API `/base/sysutil/*`；`/base/trailtracks/*`→API 轨迹服务；`/manager/cartrackinfo` 逐子路径核对 | 三个 Controller | Backend 无本地事实读；30 天只读兜底 | Backend |
| 3 迁写 | 月分表/ES 仍有报表则先切报表到 API，再停写 | 月分表、ES | 报表 0 调用；ES 无新增 | Backend |
| 4 退役 | 删 Kafka consumer、ES 索引、月分区任务；`zdata_trail_tracks` 在 API 迁移后退役 | 全部第二面 | 30 天无写入；索引可删 | Backend+API |
| 5 证明 | 单写入者验证 SQL；`snapshot-flow` 30 天无新增 | — | 证明报告 | API |

> `/manager/cartrackinfo/listByCarId` 注释已写“在线列表统一走 api；不再回写本地 `zdata_trail_tracks`”（`BE/.../CarTrackInfoController.java:105`），但 `/list`/`/export` 仍经 `CarTrackInfoService` 混合 HTTP+本地 Mapper，必须逐子路径核对。

---

## 4. 数据流与故障域

| 链路 | 路径 | 故障域 | offset/checkpoint | 权威 | 回放 |
|---|---|---|---|---|---|
| L1 在线事实 | 设备→Kafka `device-raw-data`→Flink→GaussDB ODS/轨迹+Outbox→ES/Redis | Flink、GaussDB、ES | Kafka offset + Flink checkpoint | GaussDB | Kafka offset 重放；Outbox 重投 |
| L2 原始归档 | Kafka→**独立 Archive Consumer**→OBS/Iceberg Bronze | Archive Job、OBS、Catalog | 独立 group + 独立 checkpoint + commit watermark | Iceberg Bronze（自 `bronze_start_at`） | Kafka offset（保留窗口内） |
| L3 Bronze→Silver→Gold | Bronze→Flink/Spark→Silver→Gold | 湖仓计算、Catalog | Iceberg snapshot + checkpoint | Iceberg | snapshot/时间旅行重算 |
| L4 Portal 查询 | Portal→BFF→API→GaussDB/ES/Redis/Gold | API、GaussDB、ES、Redis、Gold | 无 offset；按 `asOf`/缓存版本 | 各存储按 §7 | 读模型从权威重建 |

**硬约束**：L1/L2 不同 consumer group、不同 checkpoint、不同资源池；L2 滞后不改变 L1 提交；L4 不允许 Portal 拼接多存储裸结果。

---

## 5. 归档权威与 Bronze（R3-1/R3-6）

### 5.1 唯一权威策略

| 层 | 角色 | 权威 | 保留 | 说明 |
|---|---|---|---|---|
| Kafka | 实时缓冲/短期重放 | 否 | 168h（开发）/24h（升级脚本），生产待定 | 不作为历史依据 |
| `ods_raw_event_archive` | 在线排查副本 | **否** | 必须加 TTL | **永不作 Bronze 权威/回填源** |
| Iceberg Bronze | 长期原始历史 | **是（自 `bronze_start_at`）** | 按保留矩阵（待签） | 仅由独立 Kafka Archive Consumer 写 |

- **v1 禁止 DB 回填**：不设 `archive_fidelity`，不承诺“从 DB 归档恢复完整历史”。
- **缺口**：若 Archive 启动晚于 Kafka retention，按 §1.6 生成 `pre_bronze_gap`；业务 Owner 未签字前，Bronze 只能称“自 `bronze_start_at` 起权威”。
- **RPO**：`retention ≥ 最大计划停机(≤4h) + 追平时间(≤2h)`，建议生产 retention ≥72h；不满足不得启用 Bronze 权威。

### 5.2 现有归档为什么不能作 Bronze（事实）

1. 与在线 ODS 同事务/同连接（`RawOdsJdbcSink.java:238-241,319-353`）。
2. `event_id` 单主键 + `ON CONFLICT DO NOTHING`（`02-trail-tables.sql:78`；`RawOdsJdbcSink.java:126-130`）→ UPDATE 丢失。
3. DELETE 在解析器被拒（`EnvelopeParser.java:111-115`），到不了归档。
4. 无 `source_version`/`payload_hash`/`schema_version`（DDL `02-trail-tables.sql:77-92`）。
5. 无分区/保留/清理；`og` 版自述“普通行存表”（`og/12-archive-table.sql:4-6`）。
6. `plate_raw` 明文列（`02-trail-tables.sql:81-82`；绑定 `RawOdsJdbcSink.java:426`）。

### 5.3 Bronze 规则

完全采用 §1.1：每次投递写一行；`ingest_id` 物理键；`is_duplicate/duplicate_of`；`ingest_audit` 只在 `EXACT_DUPLICATE`/`PAYLOAD_CONFLICT`/`DELETE_TOMBSTONE` 写行；空版本 `SOURCE_VERSION_UNKNOWN`；`payload_hash` JCS 五字段。

**MVE-6**：按 §1.1 行数规则执行；`ingest_audit` 不是投递 1:1，只在重复/冲突/墓碑写行；`bronze_duplicate_total` 只作指标。

### 5.4 对账

- 权威对账：Kafka ↔ Bronze，按 `topic/partition/offset`、`eventId`、`payloadHash`；七类差异，未知差异=失败。
- DB 归档只作覆盖核对，不参与权威合并，不进入写入路径。
- 抽样：全量 offset + 1% `payloadHash`；不足按域补全。

---

## 6. 身份、权限与导出（R3-2/R3-3/R3-4）

### 6.1 身份桥

```
UUM opaque token → Portal BFF 校验 → UUM 查全部可授权机构 → 签 RS256 JWT → API JWKS 验签/求交
```

- Portal 现状：`SsoController` 不透明 token（`PT/.../SsoController.java:102`）；权限缓存 `userSelect-<token>`（`PT/.../PermissionServiceImpl.java:57,62`）；`PermissionDto` 仅单机构（`PT/.../PermissionDto.java:19-32`）。
- UUM 契约与 fail-closed 完全采用 §1.3；UUM Owner/签字为 CONDITIONAL 条件。
- JWT claims：`iss=portal-bff`、`aud=car-monit-api`、`sub`、`tenantId`、`orgScopes[]`、`sectionScopes[]`、`roles[]`、`permVersion`、`exp≤300s`、`jti`。

### 6.2 在线轨迹（R3-2）

- 唯一端点 `POST /api/v1/portal/vehicles/trajectory`，body `vehicleRef`；schema 按 §1.2。
- 不接受 path `{vehicleRef}`、不接受 `hmac:v...`；token 仅湖仓输出。
- 响应 `plateMasked`；必须用户 JWT + `plate:read` + 审计。
- `events/search` 同样用 `vehicleRef`，删除 `plateToken` 入参。

### 6.3 保护范围与缓存键（R3-3）

- 必须保护：`/base/**`、`/api/v1/portal/**`、`/api/v1/large/**`、`/api/v1/large/sync/**`；`/api/v3/export/**` 走用户 JWT+审批；除 export 外的 `/api/v3/**` 运维端点=内部 token+mTLS+allowlist。
- 缓存键（与 spec-v0.2.2 §4.5 逐字一致）：`dbp:{env}:{tenant}:{domain}:{metricVersion}:{scopeHash}:{permVersion}:{grain}:{timezone}:{from}:{to}:{cutoff}:{queryHash}`；`tenant` 独立成段；`scopeHash=SHA256(sorted(orgCodes)+sorted(sectionCodes)+sorted(roadCodes)+sorted(facilityCodes))`；`queryHash=SHA256(canonical JSON(filters, vehicleClasses, travelDirection, rankType, amountBasis))`（不含 cursor/limit）；`grain` 含 `FIVE_MIN|HOUR|DAY`。
- 越权测试（5 类）：① `orgCodes` 越界；② `orgScopes=[]`；③ 伪造/过期/错 `aud/iss`；④ 权限变更后旧 `permVersion` 缓存；⑤ 代理回环/伪造 `X-Forwarded-For`。另加 UUM down（fail-closed）与 JWKS 轮换/时钟偏差。
- MVE-B：用 `plateToken` 调 `/vehicles/{ref}/trajectory` 必须 400/403；用 legacy `vehicleRef` + 授权应 200，证明在线不走 token。
- 旧路由冻结：`/api/v1/bigscreen/stats/*` **body 不变**，元数据只走 Header（`X-Data-Source/As-Of/Age-Ms/Degrade/Cache`）；新能力只进 `/api/v1/portal/*`；任何 body 变更需 v2 + Backend DTO 双版本 + ADR。

### 6.4 导出（R3-4）

- 流程与 `approvalToken` 完全采用 §1.4；无有效 token/approvalId → 403；introspection 不可用 → 503。
- Backend：审批唯一入口，签 `approvalToken`，提供 introspection；不做下载代理。
- API：验签 + introspection + `export_task` 持久化 + 对象存储 + 签名 URL（TTL≤7 天）+ 审计/撤销。
- 共享 `X-Internal-Token` 只用于运维重跑，不得新建/下载用户导出。
- MVE-3：共享 token full → 403；用户 JWT 无 approvalId → 403；有效 approvalToken → 200；重启任务可恢复。

---

## 7. 存储与 Gold（B5）

### 7.1 定位

| 存储 | 定位 | 可重建 | 禁止 |
|---|---|---|---|
| GaussDB | 在线 SoR | 否 | 前端直连；多系统写 |
| ES | 查询投影 | 是 | 唯一事实源；多写者无版本 |
| Redis | 缓存/读模型 | 是 | 历史全集；跨权限复用 |
| Iceberg | 历史/重算/分析 | 是（从 Bronze） | 在线 OLTP；Portal 直查 |

### 7.2 单一写入者

| 指标域 | 权威 | 唯一写入者 | 在线读模型 |
|---|---|---|---|
| 门架/收费站/省界/服务区/事件/设备 | Iceberg Gold | 湖仓 Gold 作业 | API 读 `ads_*`/Redis（单物化器） |
| 逃费/稽核/收入/预警 | **Backend 本地 MySQL + `dws_*`** | Backend `dws-worker` | Backend 接口，标 `BACKEND_LEGACY_DB` |
| 轨迹 | GaussDB `zdata_trail_fitting` | Flink 在线 Job | API 读 SoR/ES |

### 7.3 `dws_*`（B5）

- **一期保留，不迁湖仓**：源表 `car_except_record/car_confim_free/car_aduit_free/car_warning_info`（`DwsEtlService.java:98-128`）不是 8 类车辆流水，Spec Gold 9 主题不覆盖。
- **Owner=Backend**；`DwsEtlService` 迁出 API 到独立 **`dws-worker`**（Backend 业务域，见 §8.1），API 只保留只读视图；硬编码 `jl_data01.`（`:26`）随迁出修正。
- **M5 范围**：只针对车辆指标域（`M5`）；Backend 本地业务域单列 `M5-B`。`LEGACY_DB=0` 不适用于逃费/稽核/收入/预警；`X-Data-Source=BACKEND_LEGACY_DB` 是预期值。
- **退出条件**：若业务要求统一分析，另立 ADR-ARCH-08：MySQL CDC/增量抽取 → DWD → Gold，并补 Metric Registry；在此之前不得宣称 Gold 已覆盖这四类。
- **MVE-4**：关闭 Backend legacy SQL 与 API `stats-enabled`，跑目标页，列出 `M5` 与 `M5-B` 失败页，证明边界。

### 7.4 plateKey / cid

- 在线 `plateKey` 仍是规范化车牌（`PlateNormalizer.java:69`），`cid=md5(plateKey|firstPointUuid)`（`Hashing.java:83-84`），ES `_id=trail:<cid>`（`BulkRequestBuilder.java:21-23`），Redis `trail:live:<plate>:<cid>`（`RedisLiveTrailSink.java:110`）。
- 湖仓 `plateToken=HMAC(KMS keyVersion, plateGroupKey)` 只用于分析；不回写 `cid`。
- `cid` 依赖首点到达顺序（`TrailAggregateFunction.java:225-233,268-290`），湖仓不得以其为可重建主键；新增 `trajectoryId+version` 或声明 Silver 只从事件流重建。

---

## 8. 部署、HA 与 ES 门禁（R3-5/B8）

### 8.1 部署单元（含 `dws-worker`）

| 单元 | 副本 | Owner | 说明 |
|---|---|---|---|
| `digital-brain-portal` | 水平扩展 | Portal | 无状态；媒体外置 |
| `car-monit-backend` | 水平扩展 | Backend | 管理端；不写车辆事实 |
| `car-monit-api` | 多副本（拆分后） | API | 查询/写入服务；无定时任务 |
| `car-monit-scheduler` | 2 副本 + DB lock | API | 在线定时任务；leader |
| `metrics-materializer` | 2 副本 + DB lock | 湖仓/API | Gold→在线读模型；leader |
| **`dws-worker`** | 1–2 副本 + DB lock | **Backend** | `DwsEtlService` 迁出；写 `dws_*`；M5-B |
| `export-worker` | 2 副本 | API | 导出任务；对象存储 |
| Kafka/Flink/GaussDB/ES/Redis/OBS/Catalog/Trino | 按平台 | 平台/运维 | 见 v0.2.1 部署域 |

> `dws-worker` 的 DDL/Owner/部署清单必须随 Spec v0.2.2 落盘，不能只写“Backend 离线 ETL”。

### 8.2 调度/物化 HA（R3-5）

完全采用 §1.5：DB advisory lock、`leader_epoch`、锁 key、30s/10s/≤60s、旧 leader fencing。任务清单：`TrackTask`、`CarTask`、`DwsEtlService`（迁出后归 `dws-worker`）、`TrafficReconciliationService`、`ExportTaskService` 清理；每项有 Owner。验收 MVE-5。

### 8.3 Flink 状态

- 现状默认 `hashmap` + 本地 `file://` checkpoint（`PipelineOptions.java:45`；`docker-compose.full.yml:108-111,137-140`）。
- 生产 BOM 强制 RocksDB + 对象存储/HDFS checkpoint + savepoint；状态丢失后的 `cid`/轨迹重建规则入契约。

### 8.4 ES 五步门禁（B8）

**基线**：`engine=legacy`（`application.yml:323`）、`auto-bootstrap=false`（`:332`）、`sync.enabled=false`（`:351`）、`reconcile=false`（`:365`）、`attach-ilm=false`（`:222`）。

| 步 | 命令/动作 | Owner | 时间预算 | 失败动作 |
|---|---|---|---|---|
| 0 基线 | `GET /api/v3/es/status`；记录 count、alias、`max(search_sync_outbox_v2.id)` | API/ES 运维 | 30min | 中止 |
| 1 bootstrap | `POST /api/v3/es/bootstrap?monthsBack=13&monthsForward=1` | ES 运维 | ≤10min | 保持 legacy |
| 2 backfill | `POST /api/v3/sync/backfill?table=snapshot&startTime=...&endTime=...`（fee/trail 同形）；轮询 status | API 数据 | 13 个月/表 ≤4h（初值） | 不切别名；连续失败 2 次停止 |
| 3 verify | `GET /api/v3/es/readiness`；`POST /api/v3/sync/reconcile?...&bucketMinutes=1`；`payloadHash` 抽样 | API 数据 | 1 天窗口 ≤30min | 不 activate |
| 4 activate | `POST /api/v3/es/activate?engine=es`（就绪检测失败保持 legacy，`TrafficAdminV3Controller.java:111-126`） | API 值班 | ≤5min | 见回退 |
| 5 开同步/对账 | `traffic.sync.enabled=true`、`traffic.reconcile.enabled=true` 并重启；按需 `POST /api/v3/sync/outbox/relay` | API 值班 | 观察 1h | 置 false |
| 6 回退 | `POST /api/v3/es/activate?engine=legacy`；关 sync/reconcile；别名指回旧索引；旧索引保留 ≥7 天 | API 值班 | ≤5min | 完成 |

**版本域（实施前产物，不是文本）**：`CDC_LSN`、`OUTBOX_SEQ`（1e14 起，`05-outbox-v2.sql:37`）、`REBUILD` 三域不得混用；同一读别名同一时刻只允许一个域；回灌必须写新物理索引 + 别名切换，或使用 `REBUILD` 专用域；**禁止**用 1e14 回灌（`docs/flink/10:1243`）。当前回灌走 `EsBackfillService.java:120`/`EsBulkIndexer` 的内部版本，**尚未实现 `REBUILD` 域**，必须在 activate 前补齐代码与报告。
**`payloadHash` 对账（实施前产物）**：当前 `TrafficReconciliationService.java:305-338` 仍 count-only；必须实现 `payloadHash` 抽样 + per-key 内容比对，并产出报告后才可 activate。

---

## 9. 实施顺序

| 步 | 内容 | 退出条件 |
|---|---|---|
| 1 | As-Is 矩阵 + Backend 冻结 | 写者=1（或登记例外）；生产基线签字 |
| 2 | 归档分区/异步化 + 冻结 `archiveColdData` + `bronze_start_at` 登记 | MVE-1/2/6/9；`pre_bronze_gap` 清单；业务签字 |
| 3 | 身份桥 + UUM 契约 + 导出 `approvalToken` | 5 类越权 + UUM down + MVE-3 |
| 4 | ES 门禁（含 `REBUILD`/`payloadHash` 实现） | MVE-7；activate 报告；回退演练 |
| 5 | Portal 单域灰度（收费或综合大屏） | 30 天无未解释差异；回滚成功 |
| 6 | 湖仓 Bronze/Silver/Gold POC | 三路对账 100% 可解释；Catalog/HA POC |

步骤 6 不作为步骤 5 的硬前置；两条轨道共享契约与身份，发布解耦。

---

## 10. R3/C-P0 关闭映射

| 项 | 章节 | 验收 |
|---|---|---|
| R3-1 B7 | §1.1、§5.3 | MVE-6：Bronze 行数/`is_duplicate`/`ingest_audit` 与 §1.1 一致 |
| R3-2 B2 | §1.2、§6.2 | MVE-2：同一 `POST /vehicles/trajectory`；token→400；legacy→200 |
| R3-3 B3 | §1.3、§6.3 | UUM down→503（即使缓存未过期）；`orgScopes=[]`→403；JWKS 轮换/时钟 |
| R3-4 B4 | §1.4、§6.4 | MVE-3：无 approvalToken/审批→403；有效→200；重启可恢复 |
| R3-5 B5/B6 | §1.5、§8.1、§8.2 | MVE-5：2 副本/杀 leader/旧 leader 0 写；`dws-worker` 清单签字 |
| R3-6 B1 | §1.6、§5.1 | MVE-1：`pre_bronze_gap` 清单 + 业务签字；未签不得称完整历史 |
| B8 | §8.4 | MVE-7：`REBUILD` + `payloadHash` 报告；回退 ≤5min |
| C-P0-1..8 | §2–§8 | 沿用 v0.2.1 §12，并以本版 R3 映射为准 |

---

## 11. 仍待签字/POC

1. **UUM**：`/api/uum/v1/users/{sub}/org-scopes` 是否存在、Owner 签字、SLA 实测；未签前 fail-closed 占位。
2. **业务 Owner**：`pre_bronze_gap` 的可接受范围与签字；未签前 Bronze 只能称“自 `bronze_start_at` 起权威”。
3. **Backend**：`approvalToken` 签名密钥/JWKS、introspection 接口、审批单表结构；未落盘前全字段导出默认拒绝。
4. **生产基线**：Portal 版本、Backend Kafka consumer 是否启用、Redis Key 生产者。
5. **GaussDB CDC/复制槽**：`wal_status=lost` 恢复预算（`docs/flink/08:387-392`）；retention 生产值。
6. **OBS/Catalog/Trino/Spark**：版本、HA、备份、互操作。
7. **数据保留/PII**：保留期、车牌明文范围、跨域共享（S05 OPEN-008/009）。
8. **RTO/RPO/成本**：分资产数值与演练（S04:110,221,93）。
9. **`zdata_trail_tracks` 写入者**：现无活跃写者被证实，需生产库确认。
10. **Backend `PartitionMaintenanceTask`**：MySQL 数据源 + PG 方言（`BE/.../application-druid.yml:10`；`PartitionMaintenanceTask.java:60-100`），确认无效则删除。
11. **ES `REBUILD`/`payloadHash`**：代码与报告未落地，属实施前产物。
12. **452 矩阵/Metric Registry**：由 Spec v0.2.2 落盘，未落盘 C-P0-5/6 不关闭。

---

## 12. 结论

v0.2.2 对 R3-1～R3-6 全部给出唯一文本决定：

- **R3-1**：每次投递写一行 + `is_duplicate/duplicate_of` + `ingest_audit`（DDL/行数规则固定）。
- **R3-2**：统一 `POST /api/v1/portal/vehicles/trajectory`，body `vehicleRef`，含 `partialPlate/plateColor`。
- **R3-3**：fail-closed；缓存只用于 UUM 健康时的成功响应；UUM 不可用直接 503。
- **R3-4**：`approvalToken` + Backend introspection；无有效审批 403。
- **R3-5**：`dws-worker` 入部署；DB advisory lock + `leader_epoch` DDL。
- **R3-6**：`bronze_start_at`/`pre_bronze_gap`，业务签字；禁止 DB 回填。
- **B8**：五步命令保留；`REBUILD`/`payloadHash` 为实施前产物。

**架构可转 CONDITIONAL**，条件是 Spec v0.2.2 逐字采用 §1 的 6 个共享块，且 §11 的签字/POC 项按清单推进。文本关闭不等于实现关闭；MVE-1～7 未通过前不得进入 APPROVE。
