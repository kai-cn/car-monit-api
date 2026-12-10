# 数字大脑 Portal 接口迁移与数据契约 Spec v0.2.2

> 环境重置后重建（等价版）。保留 2026-12-10 前 v0.2.2 的结论、契约与决定；未改动源码，事实引用仍指向三仓当前快照。

- 版本：v0.2.2（对 C R3-1～R3-6 的修订稿，Round 4 被 B 投 CONDITIONAL）
- 一致性：与 `architecture-v0.2.2` 的共享决定一致；文本层 5 处差异见 Round 4 投票条件（B4 claims、B6 DDL、B3 缓存键、B1 gap、B2 plateToken）。
- 图例：`API/`=`/workspace/audit/repos/car-monit-api`；`BE/`=`/workspace/audit/repos/car-monit-backend`；`PT/`=`/workspace`；`02/03/04/05`=Spec v0.1 文档；`EP`=Portal 端点 CSV。

## 0. 本版定位

v0.2.2 逐条关闭 C 的 R3-1～R3-6，并保留 B1–B8 的契约；仍不宣称任何 P0 已实现关闭。只有 §11 的 MVE、D-01～D-06 产物与业务签字通过后，才能逐项关闭。

### 0.1 对 C R3-1～R3-6 的逐条回应

| ID | 判定 | 修订 |
|---|---|---|
| **R3-1** Bronze 重复 | 接受 | 每次投递写一行；`ingest_id` 物理键；`is_duplicate/duplicate_of`；`ingest_audit` DDL；空版本统一 `SOURCE_VERSION_UNKNOWN`；MVE-1 扩展（§6.2/§11） |
| **R3-2** 轨迹端点 | 接受（body） | 唯一 `POST /api/v1/portal/vehicles/trajectory`；body `vehicleRef`；删除 path 版本；`plateToken` 仅响应可选输出/湖仓字段；MVE-2（§3.2/§5.3） |
| **R3-3** fail-closed | 接受 | 不使用上次成功 scope 回退；仅 30s 成功响应缓存且 `uum_healthy=true`；UUM 不可用即使缓存未过期也 503；`orgScopes=[]`→403；5 类测试（§4） |
| **R3-4** approvalId 验真 | 接受 | `approvalToken`（Backend RS256 JWT）+ API 验签 + introspection；无 token/approvalId→403；`export_task` DDL/对象存储/TTL/审计；MVE-3b（§8.4） |
| **R3-5** dws-worker/选主 | 接受 | `dws-worker` 入部署清单/Owner；选主唯一 DB `pg_try_advisory_lock`；`leader_epoch` DDL/锁 key/租约/fencing；MVE-5B（§8.0/§8.5） |
| **R3-6** Bronze 起点/缺口 | 接受 | `bronze_start_at`+`pre_bronze_gap`；权威只从起点起；业务 Owner 签字；禁止 DB 回填；MVE-1/11（§6.1/§6.3） |

### 0.2 对 B1–B8 的保留

| B | 决定 |
|---|---|
| B1 | `ods_raw_event_archive` 仅在线排查，禁止 Bronze 回填；无 `archive_fidelity`；架构 §4 L2 的“DB 批量导入”须删除 |
| B2 | 在线只接受 legacy `vehicleRef`；token 只输出/湖仓；不在线反查 |
| B3 | UUM 全量 org 契约 + JWKS + fail-closed；`orgScopes=[]` 拒绝 |
| B4 | 导出用户 JWT+审批；`X-Internal-Token` 不得用于用户导出；Backend 唯一审批入口 |
| B5 | 车辆指标域 vs Backend 本地 `dws_*` 域分离；M5 只约束车辆域 |
| B6 | scheduler/materializer/dws-worker leader+fencing；DB 锁 |
| B7 | Bronze append-only、复合 `dedupe_key`、空版本 `SOURCE_VERSION_UNKNOWN` |
| B8 | ES 五步命令；`REBUILD`/payloadHash 为实施前产物 |

## 1. 范围与边界

- Portal 门户/大屏/视频/业务管理；Backend 管理端/权限/业务编排/本地业务库；API 在线流水/轨迹/GaussDB/ES/Redis/查询导出；湖仓 Kafka 原始归档/Bronze/Silver/Gold/历史重算。
- **“API 唯一入口”仅指车辆事实数据**；Backend 本地逃费/稽核/收入/预警不经过 API（§8.0）。
- `01:145-155` 是目标边界，不代表现状已合规；As-Is 以 §1.1 为准。

### 1.1 As-Is 数据所有权（C-P0-3）

事实（必须入矩阵）：
- Backend 是第二数据面：`SnapshotFlowKafkaConsumerV2` 为 `@Component`+`@KafkaListener`，消费 `ods-rt-szdn-snapshot-flow`，写 MySQL 月分表，降级写 `ods_rt_szdn_snapshot_flow_addcode`，并写独立 ES（`BE/ruoyi-system/.../SnapshotFlowKafkaConsumerV2.java:43,88-91,225-251`；`BE/ruoyi-admin/src/main/resources/application.yml:310-359`）。
- Backend `PartitionMaintenanceTask` 用 PG 方言维护月分区，而 API Flink 用日分区（`BE/ruoyi-quartz/.../PartitionMaintenanceTask.java:34-48,60-100`；`API/car-monit-flink/deploy/sql/02-trail-tables.sql:53-70`）；MySQL 数据源下大概率失败（`BE/ruoyi-admin/.../application-druid.yml:10`）。
- Backend 读侧 `BigScreenStatsService` 在 `orgCode` 非空或 api-first 关闭时直查本地 MySQL 业务库（`BE/.../BigScreenStatsService.java:73-116`）；`01:149` 与 `03:214` 必须改为“本地业务库可只读，禁止 API 事实库”。
- `zdata_trail_fitting` 软删 Mapper 无调用方，且 API DDL 无 `del_flag`（`BE/.../ZdataTrailFittingMapper.xml:85-94`；`02-trail-tables.sql:18-39`），只作 P1 死代码。

契约：矩阵列固定 `对象|类型|库|写入者|读取者|DDL维护者|分区/保留|Owner|现状证据|目标处置`；同一表/索引只允许一个写入者；Backend 新增写路径先冻结，去写化进 M1 退出条件。两套 ES（API `search-sync` 与 Backend `snapshot-flow`）合并或对账前不得宣称“ES 可重建”。

## 2. 端点处置矩阵（C-P0-5a）

`EP` 现有 452 条、66 个 Controller 文件、64 个类名。模板字段：

`controller|method|path|category|riskClass|currentSource|disposition|targetApiOrGold|phase|owner|switch|contractTest|rollback`

- `riskClass`：`DATA_METRIC/DATA_DETAIL/CONFIG/AUTH/HEALTH`。
- `disposition`：`MIGRATE/ADAPT/KEEP/DEPRECATE/OUT_OF_SCOPE`。
- **门禁：100% 有处置码，不是 100% 迁移**；配置/健康/AUTH 可批量 KEEP/OUT_OF_SCOPE，但写理由与 Owner；`DATA_*` 逐条。CI 空值=0；`MIGRATE/ADAPT` 必须有目标与契约测试。
- 已知缺口：v0.1 只有约 150 条可映射、约 301 条无结论（启发式）；大屏 180 条中约 111 条无结论。`MaintainCloud 39`、`Dispatch 47`、`AssetCloud/InControl 14`、养护/移动/门户配置/SSO 必须显式处置。

## 3. Portal Metrics API 契约（C-P0-5b）

### 3.1 统一约定

- 路径 `/api/v1/portal/metrics/*`；旧 `/api/v1/bigscreen/stats/*` 冻结。
- 查询 `POST` 无副作用、安全可重试；仅导出提交用 `Idempotency-Key`。
- 时间 RFC3339 UTC；`businessDate` 按 Asia/Shanghai；字段统一 `orgCodes/roadCodes/sectionCodes/facilityCodes/grain/filters/page`。
- `orgCodes` 只作筛选，必须与 claims 求交；越界 403，不静默收窄。

### 3.2 OpenAPI 3.1 骨架（10 端点）

```yaml
openapi: 3.1.0
info: { title: Digital Brain Portal Metrics API, version: 1.0.0 }
servers: [{ url: https://api.internal/car-monit }]
security: [{ bearerAuth: [] }]
paths:
  /api/v1/portal/metrics/highway/overview:
    post: { operationId: portalHighwayOverview, requestBody: { required: true, content: { application/json: { schema: { $ref: '#/components/schemas/MetricsQuery' } } } }, responses: { '200': { description: OK, content: { application/json: { schema: { $ref: '#/components/schemas/HighwayOverviewResponse' } } } }, '400': { $ref: '#/components/responses/BadRequest' }, '403': { $ref: '#/components/responses/Forbidden' } } }
  /api/v1/portal/metrics/traffic/flow:
    post: { operationId: portalTrafficFlow, requestBody: { required: true, content: { application/json: { schema: { $ref: '#/components/schemas/MetricsQuery' } } } }, responses: { '200': { description: OK, content: { application/json: { schema: { $ref: '#/components/schemas/TrafficFlowResponse' } } } } } }
  /api/v1/portal/metrics/traffic/rank:
    post: { operationId: portalTrafficRank, requestBody: { required: true, content: { application/json: { schema: { $ref: '#/components/schemas/RankQuery' } } } }, responses: { '200': { description: OK, content: { application/json: { schema: { $ref: '#/components/schemas/RankResponse' } } } } } }
  /api/v1/portal/metrics/toll/summary:
    post: { operationId: portalTollSummary, requestBody: { required: true, content: { application/json: { schema: { $ref: '#/components/schemas/TollQuery' } } } }, responses: { '200': { description: OK, content: { application/json: { schema: { $ref: '#/components/schemas/TollResponse' } } } } } }
  /api/v1/portal/metrics/boundary/summary:
    post: { operationId: portalBoundarySummary, requestBody: { required: true, content: { application/json: { schema: { $ref: '#/components/schemas/BoundaryQuery' } } } }, responses: { '200': { description: OK, content: { application/json: { schema: { $ref: '#/components/schemas/BoundaryResponse' } } } } } }
  /api/v1/portal/metrics/service-area/summary:
    post: { operationId: portalServiceAreaSummary, requestBody: { required: true, content: { application/json: { schema: { $ref: '#/components/schemas/ServiceAreaQuery' } } } }, responses: { '200': { description: OK, content: { application/json: { schema: { $ref: '#/components/schemas/ServiceAreaResponse' } } } } } }
  /api/v1/portal/metrics/traffic/incidents:
    post: { operationId: portalTrafficIncidents, requestBody: { required: true, content: { application/json: { schema: { $ref: '#/components/schemas/IncidentQuery' } } } }, responses: { '200': { description: OK, content: { application/json: { schema: { $ref: '#/components/schemas/IncidentResponse' } } } } } }
  /api/v1/portal/metrics/equipment/availability:
    post: { operationId: portalEquipmentAvailability, requestBody: { required: true, content: { application/json: { schema: { $ref: '#/components/schemas/EquipmentQuery' } } } }, responses: { '200': { description: OK, content: { application/json: { schema: { $ref: '#/components/schemas/EquipmentResponse' } } } } } }
  /api/v1/portal/events/search:
    post: { operationId: portalEventSearch, requestBody: { required: true, content: { application/json: { schema: { $ref: '#/components/schemas/EventSearchQuery' } } } }, responses: { '200': { description: OK, content: { application/json: { schema: { $ref: '#/components/schemas/EventSearchResponse' } } } }, '429': { $ref: '#/components/responses/RateLimited' } } }
  /api/v1/portal/vehicles/trajectory:
    post: { operationId: portalVehicleTrajectory, requestBody: { required: true, content: { application/json: { schema: { $ref: '#/components/schemas/TrajectoryQuery' } } } }, responses: { '200': { description: OK, content: { application/json: { schema: { $ref: '#/components/schemas/TrajectoryResponse' } } } }, '400': { $ref: '#/components/responses/BadRequest' } } }
components:
  securitySchemes: { bearerAuth: { type: http, scheme: bearer, bearerFormat: JWT } }
  schemas:
    Page: { type: object, properties: { limit: { type: integer, minimum: 1, maximum: 1000, default: 50 }, cursor: { type: [string, 'null'] } } }
    VehicleRef: { type: object, required: [scheme, value], properties: { scheme: { type: string, enum: [LEGACY_PLATE] }, value: { type: string, minLength: 2 }, partialPlate: { type: boolean, default: false }, plateColor: { type: [string, 'null'] } } }
    MetricsQuery: { type: object, required: [startTime, endTime, grain], properties: { startTime: { type: string, format: date-time }, endTime: { type: string, format: date-time }, grain: { type: string, enum: [FIVE_MIN, HOUR, DAY] }, orgCodes: { type: array, items: { type: string } }, roadCodes: { type: array, items: { type: string } }, sectionCodes: { type: array, items: { type: string } }, facilityCodes: { type: array, items: { type: string } }, filters: { type: object }, page: { $ref: '#/components/schemas/Page' } } }
    RankQuery: { allOf: [{ $ref: '#/components/schemas/MetricsQuery' }, { type: object, properties: { rankType: { type: string, enum: [GANTRY, TOLL, BOUNDARY, SERVICE_AREA, SECTION] }, limit: { type: integer, maximum: 200 } } }] }
    TollQuery: { allOf: [{ $ref: '#/components/schemas/MetricsQuery' }, { type: object, properties: { amountBasis: { type: string, enum: [RECEIVED, TRANSACTION] } } }] }
    BoundaryQuery: { allOf: [{ $ref: '#/components/schemas/MetricsQuery' }, { type: object, properties: { neighborProvinces: { type: array, items: { type: string } } } }] }
    ServiceAreaQuery: { allOf: [{ $ref: '#/components/schemas/MetricsQuery' }, { type: object, properties: { serviceAreaCodes: { type: array, items: { type: string } } } }] }
    IncidentQuery: { allOf: [{ $ref: '#/components/schemas/MetricsQuery' }, { type: object, properties: { incidentTypes: { type: array, items: { type: string } }, status: { type: string } } }] }
    EquipmentQuery: { allOf: [{ $ref: '#/components/schemas/MetricsQuery' }, { type: object, properties: { deviceTypes: { type: array, items: { type: string } }, facilityTypes: { type: array, items: { type: string } } } }] }
    EventSearchQuery: { allOf: [{ $ref: '#/components/schemas/MetricsQuery' }, { type: object, properties: { eventTypes: { type: array, items: { type: string } }, vehicleRef: { $ref: '#/components/schemas/VehicleRef' } } }] }
    TrajectoryQuery: { type: object, required: [vehicleRef, startTime, endTime], properties: { vehicleRef: { $ref: '#/components/schemas/VehicleRef' }, startTime: { type: string, format: date-time }, endTime: { type: string, format: date-time }, states: { type: array, items: { type: string } }, fields: { type: array, items: { type: string } }, page: { $ref: '#/components/schemas/Page' } } }
    Meta: { type: object, required: [requestId, asOf, source, freshnessTier, dataCutoff, isPartial, stale], properties: { requestId: { type: string }, asOf: { type: string, format: date-time }, source: { type: string, enum: [GOLD_DWS, ONLINE_DB, ES, REDIS] }, freshnessTier: { type: string, enum: [REALTIME, FIVE_MIN, HOURLY, DAILY] }, dataCutoff: { type: string, format: date-time }, isPartial: { type: boolean }, stale: { type: boolean }, degraded: { type: boolean }, quality: { type: object } } }
    ErrorBody: { type: object, required: [requestId, code, message, retryable, details], properties: { requestId: { type: string }, code: { type: string }, message: { type: string }, retryable: { type: boolean }, details: { type: object } } }
    HighwayOverviewResponse: { allOf: [{ $ref: '#/components/schemas/Meta' }, { type: object, properties: { data: { type: object, properties: { totalFlow: { type: integer }, receivedFeeFen: { type: integer }, incidentCount: { type: integer }, equipmentOnlineRate: { type: number }, byVehicleClass: { type: object } } } } }] }
    TrafficFlowResponse: { allOf: [{ $ref: '#/components/schemas/Meta' }, { type: object, properties: { data: { type: object, properties: { series: { type: array, items: { type: object, properties: { bucketStart: { type: string, format: date-time }, direction: { type: string }, passenger: { type: integer }, truck: { type: integer }, total: { type: integer }, unit: { type: string } } } } } } } }] }
    RankResponse: { allOf: [{ $ref: '#/components/schemas/Meta' }, { type: object, properties: { data: { type: object, properties: { items: { type: array, items: { type: object, properties: { rank: { type: integer }, facilityType: { type: string }, facilityCode: { type: string }, value: { type: number }, unit: { type: string }, changePct: { type: number } } } }, totalCount: { type: integer } } } } }] }
    TollResponse: { allOf: [{ $ref: '#/components/schemas/Meta' }, { type: object, properties: { data: { type: object, properties: { receivedFeeFen: { type: integer }, transactionCount: { type: integer }, passengerFlow: { type: integer }, truckFlow: { type: integer }, yoyPct: { type: number }, momPct: { type: number } } } } }] }
    BoundaryResponse: { allOf: [{ $ref: '#/components/schemas/Meta' }, { type: object, properties: { data: { type: object, properties: { crossProvinceFlow: { type: integer }, neighborBreakdown: { type: array, items: { type: object } }, weightKg: { type: integer } } } } }] }
    ServiceAreaResponse: { allOf: [{ $ref: '#/components/schemas/Meta' }, { type: object, properties: { data: { type: object, properties: { inFlow: { type: integer }, outFlow: { type: integer }, onSiteEstimate: { type: integer }, avgStayMinutes: { type: number }, revenueFen: { type: integer }, alerts: { type: integer } } } } }] }
    IncidentResponse: { allOf: [{ $ref: '#/components/schemas/Meta' }, { type: object, properties: { data: { type: object, properties: { total: { type: integer }, byType: { type: object }, byStatus: { type: object }, avgHandleMinutes: { type: number } } } } }] }
    EquipmentResponse: { allOf: [{ $ref: '#/components/schemas/Meta' }, { type: object, properties: { data: { type: object, properties: { onlineRate: { type: number }, onlineMinutes: { type: integer }, expectedMinutes: { type: integer }, faultCount: { type: integer }, collectionCompleteness: { type: number } } } } }] }
    EventSearchResponse: { allOf: [{ $ref: '#/components/schemas/Meta' }, { type: object, properties: { data: { type: object, properties: { items: { type: array, items: { type: object, properties: { eventId: { type: string }, eventTime: { type: string, format: date-time }, facilityCode: { type: string }, plateMasked: { type: string }, plateToken: { type: [string, 'null'] }, operation: { type: string }, qualityFlags: { type: array, items: { type: string } } } } }, nextCursor: { type: [string, 'null'] }, hasMore: { type: boolean }, limit: { type: integer } } } } }] }
    TrajectoryResponse: { allOf: [{ $ref: '#/components/schemas/Meta' }, { type: object, properties: { data: { type: object, properties: { vehicleRefMasked: { type: string }, plateToken: { type: [string, 'null'] }, trajectoryVersion: { type: string }, points: { type: array, items: { type: object, properties: { eventTime: { type: string, format: date-time }, lon: { type: number }, lat: { type: number }, coordinateSystem: { type: string }, facilityCode: { type: string }, speed: { type: number } } } }, nextCursor: { type: [string, 'null'] }, hasMore: { type: boolean } } } } }] }
  responses:
    BadRequest: { description: 400, content: { application/json: { schema: { $ref: '#/components/schemas/ErrorBody' } } } }
    Forbidden: { description: 403, content: { application/json: { schema: { $ref: '#/components/schemas/ErrorBody' } } } }
    RateLimited: { description: 429, content: { application/json: { schema: { $ref: '#/components/schemas/ErrorBody' } } } }
```

### 3.3 错误体、分页、幂等

- 错误体 `{requestId,code,message,retryable,details}`；错误码 `INVALID_ARGUMENT/UNAUTHENTICATED/FORBIDDEN_SCOPE/NOT_FOUND/CONFLICT/UNPROCESSABLE_QUERY/RATE_LIMITED/DATA_UNAVAILABLE/UPSTREAM_TIMEOUT/INTERNAL`。
- 分页仅 `events/search` 与 `trajectory`：默认 50；事件最大 500、轨迹点最大 1000；游标不透明；排序 `(eventTime,eventId)`；`hasMore/nextCursor`；不返回不可靠 total。
- 读 `POST` 安全可重试；导出提交必须 `Idempotency-Key`。

### 3.4 缓存键与新鲜度

缓存键（v0.2.2 原版，Round 4 待统一）：

`dbp:{env}:{domain}:{metricVersion}:{tenant}:{orgScopeHash}:{sectionScopeHash}:{permVersion}:{grain}:{tz}:{cutoff}:{queryHash}`

- `orgScopeHash=SHA256(sorted(orgCodes))`；`sectionScopeHash=SHA256(sorted(sectionCodes))`；`queryHash=SHA256(canonical JSON(from,to,filters,roadCodes,facilityCodes,vehicleClasses,travelDirection,rankType,amountBasis))`。
- `permVersion` 缺失绕过缓存；401/403 不缓存。
- freshness：`freshnessTier/dataCutoff/isPartial/stale` 必填；SLO：REALTIME≤60s、FIVE_MIN≤6min、HOURLY≤70min、DAILY≤26h。撤销 v0.1 “所有指标 60s”。

### 3.5 旧路由冻结

`/api/v1/bigscreen/stats/*` body 不变（`BigScreenStatsV3Controller.java:36-88`；Backend 直接反序列化 `List/VO`，`TrafficApiClient.java:56-64,358-420`）；元数据只走 Header：`X-Request-Id/X-Data-Source/X-Data-As-Of/X-Data-Age-Ms/X-Degrade/X-Cache`。新能力只进 `/portal/*`。

## 4. AuthN/AuthZ（C-P0-1）

### 4.1 身份桥与 UUM 契约

1. Portal UUM 不透明 token（`PT/.../SsoController.java:102`），权限缓存 `userSelect-<token>`（`PT/.../PermissionServiceImpl.java:57,62,212`），`PermissionDto` 只有单 org（`PT/.../PermissionDto.java:19-32`）。
2. BFF 必须调用全量 org 接口，不能用当前单 org 签发。接口（UUM Owner 确认/实现）：`GET /api/uum/v1/users/{sub}/org-scopes?tenantId={tenant}&includeSections=true`，服务 mTLS/OAuth2，返回 `userId,tenantId,permVersion,generatedAt,sourceVersion,orgScopes[{orgCode,orgLevel,sectionCodes[],roles[],validFrom,validTo}]`。SLA：缓存 P95≤100ms、回源≤500ms、可用性≥99.9%、超时 300ms。

### 4.2 fail-closed 与缓存（R3-3）

- 只缓存 **UUM 成功响应 30s**（BFF 本地，key `uum:orgscope:{tenant}:{sub}:{permVersion}`）；无 Redis 长 TTL、无负缓存。
- 命中缓存时必须 `uum_healthy=true`（断路器 closed）；UUM 超时/5xx/断路器 open 时，**即使缓存未过期也 503** `AUTHZ_UPSTREAM_UNAVAILABLE`。
- 禁止“上次成功”回退、单 org、空 org、全省放行；`orgScopes=[]`→403；`orgCodes` 越界→403。
- UUM Owner+安全 Owner 必须签字段/SLA/降级；未签按“接口不存在”fail-closed。

### 4.3 Claims 与 JWKS

Claims：`sub,tenantId,orgScopes,sectionScopes,roles,permVersion,aud,iss,exp(≤300s),jti`；示例结构：
`{"iss":"portal-bff","aud":"car-monit-api","sub":"u-1001","tenantId":"jx","orgScopes":["ORG001"],"roles":["PORTAL_METRICS_READ"],"permVersion":"pv-2026...","exp":1765340000,"jti":"9f1c..."}`

JWKS：`GET https://bff.internal/.well-known/jwks.json`；仅 RS256；轮换 90 天、新 key 提前 7 天、旧 key 停签后保留 7 天；吊销=移除 key + `jti` denylist（TTL=exp）；API 缓存 300s、未知 `kid` 单次刷新、失败 401/503；时钟 ±30s，校验 `nbf/iat/exp/aud/iss`。

### 4.4 保护范围与 5 类测试

| 路径 | 规则 |
|---|---|
| `/api/v1/portal/**` | 用户 JWT；org scope |
| `/base/**` | 用户 JWT 或 Backend OBO；禁止匿名/仅内部 token |
| `/api/v1/large/sync/**` | 运维服务身份+内网 ACL+审计 |
| `/api/v1/large/export/**`、`/api/v3/export/**` | 用户 JWT+审批/OBO；内部 token 单独不可导出（§8.4） |

测试：1 跨机构 403；2 `orgScopes=[]` 403；3 伪造/过期/错 aud/iss/未知 kid/重放 401；4 permVersion 变更缓存不命中；5 UUM down（含缓存未过期）、JWKS down、`X-Forwarded-For` 伪造、回环 → 503/拒绝。

## 5. 字段映射与轨迹身份（C-P0-4）

### 5.1 8 类来源

| sourceEventType | 业务时间 | 车牌 | sourceKey | pointUuid | 方向 |
|---|---|---|---|---|---|
| BorderWeighingCapture | checkTime | plateNo | datauuid,big_id | datauuid,big_id | 道路/未知 |
| GantryCapture | snapshottime | platenumber | big_id,datauuid | datauuid,big_id | 道路/未知 |
| ProvCapture | headcapturetime | platenumber | big_id,guid,datauuid | guid,datauuid,big_id | 道路/未知 |
| ServiceAreaCapture | crosstime | plateno | datauuid,big_id | datauuid,big_id | 进出 |
| StationCapture | snapshottime | platenumber | big_id,datauuid | datauuid,big_id | maindirection/cardirectioncode |
| FeeRecord | transtime | vehicleplate | big_id,datauuid | big_id,tradeid,passid | 交易 |
| FeeStationEnter | entime | identifyvehicleid | **id,passid** | **id,passid** | ENTRY |
| FeeStationExit | extime | envehicleid | **id,passid** | **id,passid** | EXIT |

事实：Enter/Exit 的 `sourceKey/pointUuid` 是 `id/passid`（`EnvelopeParser.java:267-296`）；v0.1 `02:163-164` 写 `big_id` 错误。`operationType` 仅 INSERT/UPDATE/DELETE；DELETE 抛 `UNSUPPORTED_DELETE`，UPDATE 为 `LEGACY_UPDATE`（`:111-115,169-173`）。

### 5.2 模型映射

| 现有 | v1 | 类型 | 必填 | 转换/兼容 |
|---|---|---|---|---|
| `eventId` | `eventId` | string | 是 | IoTDA 继续 `IOTDA:{stateType.code()}:{sourceKey}`（`:153`）；新源 `{sourceSystem}:{sourceEventType}:{sourceKey}`；`sourceSystem` 注册值 `HUAWEI_IOTDA`，`IOTDA` 为历史别名 |
| `pointUuid` | `pointUuid` | string | 轨迹必填 | 缺失回退 sourceKey（`:144-151`） |
| `stateType` | `sourceEventType` | string | 是 | `StateType.code()`；`ZdTrails:` 前缀单独映射 |
| `sourceKey` | `sourcePrimaryKey` | string | 是 | 保留 `sourceKey` 别名 |
| `operationType` | `operation` | enum | 是 | INSERT/UPDATE/DELETE/SNAPSHOT/REPAIR |
| `eventTime` | `eventTime` | Instant UTC | 是 | 无时区按 Asia/Shanghai（`TimeSupport.java:20-23`） |
| `captureTime` | `eventTime` | Instant | 是 | 保留 `captureTime` 别名 |
| 无 | `sourceVersion` | string? | 否 | 无版本 null + `SOURCE_VERSION_UNKNOWN`；CDC 用 LSN/Outbox |
| 无 | `payloadHash` | string | 是 | RFC8785 canonical SHA-256 |
| `plateKey` | `plateGroupKey` | string | 是 | 在线规范化车牌不变（`PlateNormalizer.java:69`） |
| `direction` | `travelDirection/passageDirection` | enum | 是 | Enter→ENTRY、Exit→EXIT、Station→maindirection/cardirectioncode（`:340-356`） |
| 无 | `businessDate/sourceTimeZone` | date/string | 是 | Asia/Shanghai；Registry 声明 |
| `trailtype` | 旧 `trailtype` + `completionStatus/routeScope` | int/string | 是 | 旧字段保留；新字段在 `dwd_vehicle_trajectory`（`TrailTypePolicy.java:32-60`） |

### 5.3 plateKey/cid 双键（R3-2）

- 在线不变：`plateGroupKey` 规范化车牌；`cid=md5(plateKey|firstPointUuid)`（`Hashing.java:82-85`），进入 ES `_id`（`BulkRequestBuilder.java:20-23`）、Redis key（`RedisLiveTrailSink.java:110`）、轨迹去重（`TrailFittingJdbcSink.java:109`）。
- 湖仓 `plateToken=HMAC-SHA-256(KMS keyVersion,plateGroupKey)`；是否含 tenant 另立 ADR；不回写在线 cid。
- 在线端点：`POST /api/v1/portal/vehicles/trajectory`，body `vehicleRef{scheme=LEGACY_PLATE,value,partialPlate,plateColor}`；删除 path 版本；token 入参→400。响应 `plateMasked`；`plateToken` **仅 `plate:token` 权限可选输出**（Round 4 待按架构“仅湖仓”统一）。
- `cid` 不可批量复现（首事件 pointUuid；`TrailAggregateFunction.java:225-233`；无唯一约束 `03-indexes.sql:91-94`）；湖仓 `trajectoryId=SHA256(plateToken|entryStation|entryTime|exitStation|exitTime|UNKNOWN markers)`，保存 `cid/cidAlgorithmVersion`。

## 6. 归档/Bronze（C-P0-2）

### 6.1 三层权威与起点

| 层 | 定位 | 可否权威 |
|---|---|---|
| Kafka | 传输/短期缓冲（168h/24h，`docker-compose.full.yml:72`；`upgrade-stack.sh:99`） | 否 |
| `ods_raw_event_archive` | 仅在线排查副本，不参与 Bronze 回填 | 否：`event_id` 主键+DO NOTHING（`RawOdsJdbcSink.java:127-130`）、DELETE 被解析器拒（`EnvelopeParser.java:111-115`）、与 ODS 同事务（`:238-241,340-352`）、无 `source_version/payload_hash`、`plate_raw` 明文（`02-trail-tables.sql:81-82`） |
| Iceberg Bronze | append-only、异步、分区、加密 | 是，从 `bronze_start_at` 起 |

`bronze_start_at`：Archive Consumer 首次成功提交 Bronze 的 `ingest_time`（按 topic/partition）；Bronze 权威只从该时刻起。`pre_bronze_gap` 逐 topic/partition 记 `{gap_id,topic,partition,gap_from,gap_to,reason,estimated_rows,business_owner,signed_at,status}`；业务 Owner 必须 `SIGNED/REJECTED`，无签字不得称完整历史。**禁止 DB 回填**；`pre_bronze_gap` 只登记，不导入。

### 6.2 Bronze schema 与重复（R3-1）

```text
bronze_raw_event:
  ingest_id ULID PK; event_id; source_key; source_version?; operation;
  payload_hash; dedupe_key; is_duplicate; duplicate_of?;
  version_quality ORDERED|SOURCE_VERSION_UNKNOWN; source_system; source_event_type;
  event_time; ingest_time; kafka_topic/partition/offset; raw_ref;
  schema_version; payload_cipher; plate_key_token; plate_raw_cipher?;
  tombstone; archive_source KAFKA|REPAIR; ingested_at
```

规则：
- **每次投递写一行**；`ingest_id` 只作物理键；`dedupe_key`：有版本=`event_id|source_version|operation`；空版本有 offset=`event_id|offset:topic:partition:offset`；都无=`event_id|operation|payload_hash` + `SOURCE_VERSION_UNKNOWN`。
- 完全相同 `(dedupe_key,payload_hash)`：仍写一行，`is_duplicate=true`、`duplicate_of=<首个 ingest_id>`；`bronze_duplicate_total=count(is_duplicate=true)`。
- 同 dedupe_key 不同 hash：新行，`is_duplicate=false`，`ingest_audit` 写 `PAYLOAD_CONFLICT`；DELETE 重放写 `DELETE_TOMBSTONE`。
- `payload_hash`：`{source_system,source_event_type,source_key,operation,payload}` RFC8785，排除 `ingest_time/kafka_offset/ingested_at/raw_ref`；golden `{"a":1,"b":"x"}` SHA-256=`ecf9e98ec0641e23113ff3ce8bdc78d0ddd249886517fd4a7f68cc83d4e65667`。

`ingest_audit` DDL：

```sql
CREATE TABLE ingest_audit (
  audit_id varchar(26) PRIMARY KEY,
  ingest_id varchar(26) NOT NULL,
  duplicate_of varchar(26) NOT NULL,
  dedupe_key varchar(512) NOT NULL,
  payload_hash varchar(64) NOT NULL,
  event_id varchar(128) NOT NULL,
  source_system varchar(64) NOT NULL,
  reason varchar(32) NOT NULL, -- EXACT_DUPLICATE/PAYLOAD_CONFLICT/DELETE_TOMBSTONE
  detected_at timestamptz NOT NULL DEFAULT now(),
  detail jsonb
);
CREATE INDEX idx_ingest_audit_dedupe ON ingest_audit(dedupe_key,detected_at);
```

行数规则：

| 场景 | Bronze | is_duplicate | ingest_audit |
|---|---:|---:|---:|
| 相同 INSERT×3 | 3 | 2 | 2 |
| INSERT(v1)+UPDATE(v2) | 2 | 0 | 0 |
| 空版本不同 payload×2 | 2 | 0（UNKNOWN） | 0 |
| 同 sourceVersion 不同 payload | 2 | 0（CONFLICT） | 1 |
| DELETE 重放 | 1 tombstone | 0 | 1（本版 MVE 待补） |

### 6.3 异步、分区、PII、对账

- 独立 Archive Consumer Group，独立 checkpoint/OBS 故障域；不与在线 ODS 共 JDBC 事务；lag 告警，失败不反压在线。
- 分区 `days(event_time)`；不按 plate；文件 256–512MB；compaction/snapshot expiry；保留按 OPEN-009。
- Bronze 不存通用明文 `plate_raw`；payload/车牌加密或 token；KMS+审计+keyVersion。
- 对账：Kafka↔Bronze 主对账（topic/partition/offset、eventId、payloadHash）；DB 归档仅旁路核验，不作权威/回填。未知差异=失败。

## 7. Metric Registry 与双跑（C-P0-6）

Registry 列：`metricId|中文名|endpoint|旧实现(文件:行)|旧公式|单位|分子|分母|去重键|时区|近似|阈值|Owner|version|status`。每个页面数字必须有 metricId；`status=DRAFT/APPROVED/BLOCKED_BUSINESS/DEPRECATED`。

| metricId | 旧实现/公式 | 单位/分母 | 阈值 |
|---|---|---|---|
| `toll.fee_profile.cur_month_income` | `TollCloudServiceImpl.java:60-63`：日缓存万元求和÷10000 | 亿元；2 位 | 原始万元 0 差 |
| `toll.fee_profile.cur_month_ratio` | `:65-72`：本月×100÷本年 | %；分母本年 | ≤0.01pp |
| `toll.car_truck_flow` | `TollCloudController.java:72,78`：占比×总流量×0.01×0.0001 | 万辆 | 原始换算 0 差 |
| `bigscreen.toll.yd_percentage` | `BigScreenController.java:856-874`：count×100÷288 | %；分母 288 | 已废弃，建议退役 |
| `service_area.customer_average_price` | `ServiceCloudServiceImpl.java:70` 硬编码 31.04 | 单位待确认 | **BLOCKED_BUSINESS** |
| `service_area.cash_consume_ratio` | `:71` 硬编码 1.84 | 待确认 | 同上 |
| `service_area.electronic_payment_ratio` | `:72` 硬编码 3.06 | 待确认 | 同上 |
| `traffic.flow.total` | Redis 流量缓存（`TollCloudServiceImpl.java:55-58`） | 辆 | 计数精确 |
| `boundary.cross_province_flow` | 省界 distinct plateToken | 辆 | HLL≤1%，标 approximate |
| `equipment.online_rate` | 在线分钟/应在线分钟 | 0–1；采样窗口 | ≤0.01pp |
| `incident.count` | distinct incidentId | 起 | 0 差 |

双跑阈值：精确计数 0 差异；金额 0 分；比例≤0.01pp；distinct 精确 0；近似≤1%；Top-N 顺序/集合≥99%；key 覆盖 100% 可解释；样本 1h/1d/7d/31d/365d + 月末/年末。每个 metricId 3 组 fixture（`fixtureId/window/scope/expectedRaw/expectedDisplay/sha256`）；无 fixture 不得 M3。页面清单 `metric-page-inventory.csv` 覆盖所有展示数字；服务区三项 `BLOCKED_BUSINESS` 未签字不得 M3。

## 8. 迁移阶段/开关/Runbook（C-P0-8）

### 8.0 指标域与 dws-worker（R3-5）

| 域 | 权威/写入 | Owner | M5 |
|---|---|---|---|
| 车辆指标 | Gold+API 物化，`metrics-materializer` | API/湖仓 | 是 |
| Backend 本地业务（逃费/稽核/收入/预警） | MySQL+`dws_*`，`dws-worker`（1–2 副本，DB `car-monit:dws-worker` 锁） | Backend 业务 | 否，`M5-B` |
| 轨迹 | GaussDB，Flink | API | 是（读模型） |

`dws_escape_daily/dws_income_daily/dws_warning_section_daily` 源 MySQL，`DwsEtlService.java:98-128`；一期保留不迁湖仓，`DwsEtlService` 迁出 API 到 `dws-worker`，修正硬编码 `jl_data01.`（`:26`）；当前 `etl.enabled=false/stats-enabled=false`（`application.yml:378,382`）。`M5-B` 独立签字，不混入车辆域 `LEGACY_DB=0`。

### 8.1 复用与开关注册表

复用 `FeatureSwitchService`（`BE/.../FeatureSwitchService.java:36-148`）、`GraySwitchProperties`（`:16-60`）、`ops-runbook-v3.md:27-52`。关键开关：

| 开关 | 默认 | 作用域 | 回滚 |
|---|---|---|---|
| `stats-api-first` | true | Backend 大屏 | 置 false |
| `export-approval` | 现状 false；目标 full=true | 导出 | 置 true；未 true 关闭 full |
| `traffic.query.engine` | legacy | API 查询 | 回 legacy |
| `traffic.bigscreen.stats-enabled` | false | API 统计 | false |
| `traffic.sync.enabled` | false | ES Outbox | false |
| `traffic.reconcile.enabled` | false | ES 对账 | false |
| `traffic.es.auto-bootstrap/attach-ilm` | false | ES | 保持 false |
| `portal.metrics.<domain>.mode` | off | API 指标 | off |
| `portal.adapter.<domain>.mode` | off | Portal | off |
| `scheduler.mode` | single | 调度 | single |
| `dws.worker.mode` | legacy-in-api | Backend ETL | legacy-in-api |

### 8.2 M0–M5

M0：452 矩阵 100%、所有权矩阵、生产基线；M1：OpenAPI+golden 100%、BFF→API 鉴权、Portal 无直连；M2：shadow ≥7 天，差异达标；M3：5/25/50/100% 灰度，每级≥3 天，回滚演练；M4：主读≥30 天+月结；M5（仅车辆域）：30 天 `LEGACY_DB=0`、旧 Redis 读=0 且 Key 删除/TTL、旧外部统计=0、消费者=0、无未解释差异；`M5-B` 单列。

### 8.3 导出（R3-4）

唯一入口：用户→Backend 审批→`approvalToken`→API 验签+introspection。Claims：`iss=car-monit-backend,aud=car-monit-api,sub,approvalId,orgScopes,mode,type,timeRange,fields,exp≤900s,jti`。API 用 Backend JWKS 验签，并调 `GET /internal/approvals/{approvalId}`（mTLS）确认 `APPROVED/CONSUMED/REVOKED/EXPIRED` 与绑定；无 token/approvalId→403，introspection 失败→503。`X-Internal-Token` 只能运维重跑已存在 task，不能新建/下载用户导出。`export-approval` 未 true 前 full 不得开放。

`export_task` DDL：

```sql
CREATE TABLE export_task (
 task_id varchar(32) PRIMARY KEY, user_id varchar(64) NOT NULL,
 tenant_id varchar(64) NOT NULL, org_scope text NOT NULL,
 mode varchar(16) NOT NULL, export_type varchar(32) NOT NULL,
 time_from timestamptz NOT NULL, time_to timestamptz NOT NULL,
 fields_hash varchar(64) NOT NULL, status varchar(16) NOT NULL,
 object_key varchar(512), expires_at timestamptz,
 approval_id varchar(64), approval_jti varchar(64),
 row_count bigint, purpose varchar(256), requested_by varchar(64) NOT NULL,
 created_at timestamptz NOT NULL DEFAULT now(), error text
);
```

文件写对象存储，签名 URL≤7 天；`Idempotency-Key` 必填；审计申请人/审批人/字段/行数/下载/过期。

### 8.4 调度/物化（R3-5）

27 个 `@Scheduled` 无锁；`CarTask 11/TrackTask 3/DataReliability 2/DataFlow 2/TrafficReconciliation 1/PlateColor 1/OutboxRelay 1/GaussEs 1/ExportTask 1/DwsEtl 1/Delay 1/DataLoss 1/CarWarning 1`。`car-monit-scheduler`、`metrics-materializer`、`dws-worker` 单 leader；**只用 DB advisory lock**，锁 key `car-monit:scheduler`、`car-monit:metrics-materializer`、`car-monit:dws-worker`。

```sql
CREATE TABLE leader_epoch (
 lock_name varchar(64) PRIMARY KEY, epoch bigint NOT NULL DEFAULT 0,
 owner_id varchar(128) NOT NULL, lease_until timestamptz NOT NULL,
 updated_at timestamptz NOT NULL DEFAULT now()
);
```

30s 租约/10s 续租；`epoch+1` 接管；写前校验 `epoch>=current AND lease_until>now()`；旧 leader 0 写。MVE-5B：2 副本 24h、kill -9、≤60s 接管、无重复。

## 9. ES 门禁（C-P0-7/B8）

基线：`engine=legacy`（`application.yml:323`）、`sync=false`（`:351`）、`reconcile=false`（`:365`）、`auto-bootstrap=false`（`:332`）、`attach-ilm=false`（`:222`）。

| 步骤 | 命令 | 判据 |
|---|---|---|
| 0 | `GET /api/v3/es/status`、`/readiness` | available |
| 1 | `POST /api/v3/es/bootstrap?monthsBack=13&monthsForward=1` | 模板/ILM/别名 |
| 2 | `POST /api/v3/sync/backfill?table=snapshot&startTime=...&endTime=...`（fee/trail 同形） | 行数覆盖 |
| 3 | `POST /api/v3/sync/reconcile?...` + payloadHash 抽样 | count 0，内容一致 |
| 4 | `POST /api/v3/es/activate?engine=es` | activeEngine=es |
| 5 | 开 sync/reconcile，`POST /api/v3/sync/outbox/relay` | lag/409=0 |
| R | `POST /api/v3/es/activate?engine=legacy` | 回旧索引 |

版本域 `CDC_LSN/OUTBOX_SEQ/REBUILD` 不得混用；禁止 1e14 回灌（`docs/flink/10:1243`）。**实施前产物**：当前 `EsBackfillService:120`→`EsBulkIndexer:93,157` 无 external version，`REBUILD` 仅文本；`TrafficReconciliationService.java:305-338` count-only；实现前不得称 ES 可重建。

## 10. MVE

| MVE | 验证 |
|---|---|
| MVE-1 | Bronze 行数/重复/更新/DELETE（§6.2）；同时验 `pre_bronze_gap` 清单/签字 |
| MVE-2b | `POST /vehicles/trajectory`：legacy 全牌/部分牌 200，token 入参 400，`plateMasked` |
| MVE-3b | 导出：共享 token 403、无 approvalToken 403、APPROVED 200、CONSUMED/REVOKED 403、重启恢复 |
| MVE-4 | `dws-worker`/`M5-B` 域拆分与重复检查 |
| MVE-5A/5B | 现有端点鉴权；leader/fencing/2 副本/kill -9 |
| MVE-6 | ES 重建/内容漂移 |
| MVE-11 | `bronze_start_at`/`pre_bronze_gap` 签字，无 DB 回填 |

## 11. P0 关闭映射

| P0 | 章节 | 验收 |
|---|---|---|
| C-P0-1 Auth | §4 | MVE-5A |
| C-P0-2 归档/Bronze | §6 | MVE-1/11 |
| C-P0-3 Backend 第二面 | §1.1 | 所有权矩阵 |
| C-P0-4 plateKey/cid | §5.3 | MVE-2b |
| C-P0-5 覆盖/契约 | §2/§3 | D-02/D-03 |
| C-P0-6 指标 | §7 | fixture/签字 |
| C-P0-7 ES | §9 | MVE-6 |
| C-P0-8 可运维 | §8 | MVE-3b/5B |

## 12. 仍待签字/POC/落盘

1. Portal 生产基线/Redis 生产者；2. UUM 实际接口/Owner 签字；3. KMS/JWKS 托管；4. GaussDB CDC/WAL；5. Iceberg/Catalog/Trino 版本；6. 保留/PII/导出政策；7. `dws_*` 替代与 `M5-B`；8. 服务区 31.04/1.84/3.06 业务签字；9. metric-page-inventory/metric-fixtures；10. RTO/RPO/容量；11. 未来 token 入参 ADR；12. `export-approval` 代码默认值/审批对接。

## 附录 A. 实施前必须落盘的产物（D-01～D-06）

| # | 产物 | 负责 | 验收 |
|---|---|---|---|
| D-01 | `metric-page-inventory.csv`（每页面数字一行）、`metric-fixtures.csv`（每 metricId 3 组期望值） | 指标 Owner | M1 前；无 fixture 不得 M3 |
| D-02 | 452 行矩阵 CSV（Controller/method/path/source/disposition/target/phase/owner/switch/test/rollback） | Portal+API | 100% 处置码；CI 无空值 |
| D-03 | 10 端点完整 OpenAPI（examples、错误样例、5min grain、partialPlate） | API | 契约测试通过 |
| D-04 | `ingest_audit`、`leader_epoch`、`export_task`、`bronze_start_at`、`pre_bronze_gap` DDL | 湖仓/API/Backend | 与 §6/§8 DDL 一致 |
| D-05 | `REBUILD` 版本域（新索引/别名）与 `payloadHash` 对账实现 | API/搜索 | 当前 `EsBackfillService:120`/`EsBulkIndexer:93,157` 无 external version，未实现前不得称 ES 可重建 |
| D-06 | UUM org 接口、Backend approvalToken+introspection、JWKS 托管 | UUM/Backend/安全 | 签字+联调；未签按 503/403 拒绝 |

> D-01～D-06 未完成时，本 Spec 只能作为设计契约（CONDITIONAL），不能作为生产实施“已关闭”证据。
