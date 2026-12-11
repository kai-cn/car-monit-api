# 03. digital-brain-portal 接口迁移与兼容 Spec（v1.0）

> **谱系声明（v1.3）**：本文属 2026-12-10 的 `spec` 谱系（v1.0-spec），仅作为接口矩阵、契约与工具链的来源保留。架构、保留期、容量与成本口径**一律以 [v1.3 基线](../README.md) 与 [v1.0/](../v1.0/00-README.md) 为准**；本文架构结论不再维护。


- 版本：v1.0（替代 v0.1）
- 日期：2026-12-11
- 状态：**迁移契约基线**；452 端点处置矩阵、OpenAPI、指标注册表已落盘为附录，可作为开发排期依据
- 目标系统：`digital-brain-portal`、`car-monit-backend`、`car-monit-api`
- 关联：[附录 A 全量接口迁移矩阵](../appendix/A-Portal接口迁移矩阵说明.md)、[附录 C 指标注册表](../appendix/C-指标注册表.csv)、[附录 F OpenAPI](../appendix/F-portal-metrics-openapi.yaml)、[05 ADR](./05-ADR与待决事项.md)（ADR-009/010/012/013/014）

---

## 1. 目的与边界

本 Spec 规定 Portal 与 Backend 如何消费新的在线数据、服务层指标和湖仓 Gold，同时保留现有页面、权限、视频、业务流程与 API 兼容性。

**强制边界**：

1. Portal 与 Backend **不得**直连 GaussDB、ES、Kafka、Flink、Iceberg、Trino、StarRocks 或 OBS。
2. `car-monit-api` 是车辆流水、轨迹、检索、导出和在线事件服务的**唯一入口**（仅指车辆事实域；Backend 本地逃费/稽核/收入/预警见 §7.4）。
3. 新增 Portal 指标 API 部署在 `car-monit-api` 的独立模块（`controller/v1/portal`），不得把 SQL/Trino 连接写入 Portal。
4. Backend 维持 `vehicleMonitor.baseUrl` 与 `TrafficApiClient`，不因新 API 另开湖仓通道。
5. 既有 API 在灰度窗口内保持兼容；切换由开关控制；新旧对账与回滚验证通过后才可下线旧依赖。
6. **旧响应体不改**：`/api/v1/bigscreen/stats/*` 保持裸 JSON；元数据只走 Header。任何 body 变更需 v2 路由 + Backend DTO 双版本 + ADR。

---

## 2. 现状能力与缺口

### 2.1 car-monit-api 可复用能力

| 能力 | 路径 | 用途 | 迁移判断 |
|---|---|---|---|
| 门架流水列表 | `GET /base/snapshotflow/list` | 分页/过滤 | 保留，补权限与游标 |
| 收费流水列表 | `GET /base/feerecords/list` | 分页/过滤 | 保留 |
| 轨迹查询 | `GET /base/sysutil/carTrackQueryByCarNo`、`/carTrackQueryByTime` | 车牌/时间轨迹 | 保留 `TrailInfo` 契约 |
| 扩展流水 | `/base/provcapture/list`、`/stationcapture/list`、`/vehicleweight/list`、`/feeGantry/list`、`/feeStationEnter/list`、`/feestationexit/list`、`/manager/fwqclls/list` | 省界/站/称重/交易/出入口/服务区 | 保留，统一分页语义 |
| 大表查询 | `GET /api/v1/large/snapshot`、`/fee`、`/trail` | 大范围查询 | 保留；推荐新接口 |
| 统一查询 | `GET /api/v1/unified/{ds}/list` | snapshot/fee/trail | 兼容；深分页走 V3 |
| V3 组合检索 | `POST /api/v3/traffic/list` | PIT + `search_after` | 保留；补 `REBUILD` 域 |
| 分组统计 | `GET /api/v1/large/stats/group` | 字段聚合 | 受控分析，不替代指标字典 |
| 异步导出 | `/api/v1/large/export/submit`、`/status/{taskId}`、`/download/{taskId}` | 展示/全字段 | 保留；补审批与对象存储 |
| BigScreen 统计 | `/api/v1/bigscreen/stats/escape`、`/audit`、`/income`、`/warning-top` | 逃费/稽核/收入/预警 | **冻结 body**，元数据走 Header |
| 实时预警 | `GET /api/v1/bigscreen/warning/list` | 预警列表 | 保留；ES 不可达 503 |
| 运维/对账 | `/api/v3/es/*`、`/sync/*` | ES 初始化/回灌/对账 | 仅运维身份 + 内网 |

> 路由以目标发布 commit 的运行清单为准；本表是 `iot-flink-deepseek` 基线可读接口。

### 2.2 必须承认的缺口

| # | 缺口 | 证据 | 影响 |
|---|---|---|---|
| 1 | 只有 `X-Internal-Token`，无用户级 AuthN/AuthZ | `InternalEndpointGuardConfig` 仅拦 `/api/v3/**` 与 `/api/v1/large/export/**` | 新 `/api/v1/portal/**` 会“无鉴权” |
| 2 | `/base/**` 无用户鉴权 | 同上 | 越权查看全省数据 |
| 3 | 导出无审批 | 共享 token 可提交导出 | 数据外泄 |
| 4 | ES 默认 `legacy` | `traffic.query.engine=legacy` | 宽查询走 DB，P95 不可控 |
| 5 | 27 个无锁 `@Scheduled` | 多实例重复执行 | 重复物化/重复导出 |
| 6 | Backend 第二数据面 | `SnapshotFlowKafkaConsumerV2` 写 MySQL/ES | 双写者、口径分裂 |
| 7 | 452 端点仅约 151 条有处置 | v0.1 矩阵 | 无法排期/验收 |

### 2.3 处置矩阵方法学

- 全量 **452** 条，字段：`controller|method|path|category|riskClass|currentSource|disposition|targetApiOrGold|phase|owner|switch|contractTest|rollback`。
- `riskClass`：`DATA_METRIC/DATA_DETAIL/CONFIG/AUTH/HEALTH`。
- `disposition`：`MIGRATE/ADAPT/KEEP/DEPRECATE/OUT_OF_SCOPE`。
- **门禁：100% 有处置码，不是 100% 迁移**；配置/健康/认证可批量 `KEEP`，但必须写理由与 Owner；`DATA_*` 逐条。
- CI 校验：空值 = 0；`MIGRATE/ADAPT` 必须有目标与契约测试；`DEPRECATE` 必须有下线日期。
- 统计与逐条清单见 [附录 A](../appendix/A-Portal接口迁移矩阵说明.md)。

---

## 3. 目标分层与代码改造

```mermaid
flowchart TB
  C[Controller] --> F[Application Facade]
  F --> D[Domain Service]
  D --> P[Data Provider Interface]
  P --> OLD[Legacy Redis / MySQL Adapter]
  P --> API[car-monit-api Client]
  P --> EXT[Video / Rescue / Weather / Map Adapter]
  API --> ROUTE[car-monit-api]
  ROUTE --> DB[GaussDB / ES / Redis]
  ROUTE --> SR[StarRocks Gold]
```

- Controller：HTTP DTO、校验、鉴权注解、调用 Facade；不直接 `HGETALL`/复杂聚合。
- Facade：组合页面数据，设置 `asOf/source/degraded`。
- Domain Service：指标口径、权限范围、业务规则；不依赖具体 Redis Key/ES DSL。
- Provider：隔离 Legacy Redis、API、专业系统。
- 每个模块小步改造；**同一 PR 不得同时改接口、口径和底层数据**。

---

## 4. 身份、授权与缓存隔离

### 4.1 身份桥

```text
UUM opaque token → Portal BFF 校验 → UUM 查全量可授权机构 → 签 RS256 JWT → API JWKS 验签/求交
```

- Portal 现状：`SsoController` 不透明 token；权限缓存 `userSelect-<token>`；`PermissionDto` 只有单机构。
- BFF 必须调用 **全量机构接口**，不能用当前单机构签发。

**UUM 契约（待 UUM Owner 确认/实现）**：

```http
GET /api/uum/v1/users/{sub}/org-scopes?tenantId=jx&includeSections=true
Authorization: mTLS / OAuth2 Client Credentials
X-Client-Id: portal-bff
```

响应：

```json
{
  "userId": "u-1001",
  "tenantId": "jx",
  "permVersion": "pv-20261211-01",
  "generatedAt": "2026-12-11T02:00:00Z",
  "sourceVersion": "uum-8842",
  "orgScopes": [
    { "orgCode": "ORG-3601", "orgLevel": 2, "sectionCodes": ["SEC-3601-01"], "roles": ["PORTAL_METRICS_READ"], "validFrom": "2026-01-01", "validTo": null }
  ]
}
```

SLA：缓存命中 P95 ≤100ms、回源 P95 ≤500ms、可用性 ≥99.9%、BFF 超时 300ms。

### 4.2 fail-closed（唯一规则）

1. BFF 只缓存 **UUM 成功响应 30s**，键 `uum:orgscope:{tenant}:{sub}:{permVersion}`。
2. 命中缓存时必须 `uum_healthy=true`（断路器 closed）。
3. UUM 超时/5xx/断路器 open → **即使缓存未过期也 503** `AUTHZ_UPSTREAM_UNAVAILABLE`。
4. **禁止**用“上次成功的 scope”降级；禁止单 org/空 org/全省放行。
5. `orgScopes=[]` → 403；`sectionScopes` 同理；`orgCodes` 越界 → 403，不静默收窄。
6. UUM 未签字前按“接口不存在”实现 fail-closed。

### 4.3 JWT 与 JWKS

Claims：`iss=portal-bff`、`aud=car-monit-api`、`sub`、`tenantId`、`orgScopes[]`、`sectionScopes[]`、`roles[]`、`permVersion`、`exp≤300s`、`jti`、`nbf/iat`。

JWKS：`GET https://bff.internal/.well-known/jwks.json`；仅 RS256；轮换 90 天、新 key 提前 7 天、旧 key 停签后保留 7 天；吊销 = 移除 key + `jti` denylist（TTL=exp）；API 缓存 300s、未知 `kid` 单次刷新、失败 401/503；时钟偏差 ±30s。

### 4.4 保护范围

| 路径 | 规则 |
|---|---|
| `/api/v1/portal/**` | 用户 JWT + org scope |
| `/base/**` | 用户 JWT 或 Backend OBO；禁止匿名/仅内部 token |
| `/api/v1/large/sync/**` | 运维服务身份 + 内网 ACL + 审计 |
| `/api/v1/large/export/**`、`/api/v3/export/**` | 用户 JWT + `approvalToken`；共享 token 不可导出 |
| `/api/v3/es/**`、`/sync/**` | 内部 token + mTLS + allowlist |

### 4.5 缓存键与失效

```text
dbp:{env}:{tenant}:{domain}:{metricVersion}:{scopeHash}:{permVersion}:{grain}:{tz}:{from}:{to}:{cutoff}:{queryHash}
```

- `scopeHash=SHA256(sorted(orgCodes)+sorted(sectionCodes)+sorted(roadCodes)+sorted(facilityCodes))`
- `queryHash=SHA256(canonical JSON(filters, vehicleClasses, travelDirection, rankType, amountBasis))`（不含 cursor/limit）
- `permVersion` 缺失 → 绕过缓存；401/403 不缓存。
- 权限变更 → 按 `tenant+sub` 主动失效；无法定位时按 `permVersion` 自然过期（≤30s）。

### 4.6 越权测试矩阵（必须全过）

| # | 场景 | 期望 |
|---|---|---|
| 1 | `orgCodes` 越界 | 403 `FORBIDDEN_SCOPE` |
| 2 | `orgScopes=[]` | 403 |
| 3 | 伪造/过期/错 `aud/iss`/未知 `kid`/重放 `jti` | 401 |
| 4 | 权限变更后旧 `permVersion` 缓存 | 不命中 |
| 5 | UUM down（含缓存未过期） | 503 |
| 6 | JWKS down | 503 |
| 7 | 伪造 `X-Forwarded-For` / 回环代理 | 拒绝 |
| 8 | 用 `plateToken` 调轨迹接口 | 400 `INVALID_VEHICLE_REF` |

---

## 5. Portal Metrics API

### 5.1 统一约定

- 路径 `/api/v1/portal/metrics/*`、`/api/v1/portal/events/search`、`/api/v1/portal/vehicles/trajectory`。
- 查询用 `POST` 无副作用、可安全重试；仅导出提交用 `Idempotency-Key`。
- 时间 RFC3339 UTC；`businessDate` 按 `Asia/Shanghai`；字段统一 `orgCodes/roadCodes/sectionCodes/facilityCodes/grain/filters/page`。
- 响应必带 `Meta`：`requestId/asOf/source/freshnessTier/dataCutoff/isPartial/stale/degraded/quality`。

### 5.2 端点清单（10 个）

> 下表省略公共前缀 `/api/v1/portal`；完整路径与 schema 见附录 F。

| 端点 | 用途 | 数据源 |
|---|---|---|
| `POST /metrics/highway/overview` | 全省/机构总览 | Gold + StarRocks |
| `POST /metrics/traffic/flow` | 流量时序 | Gold |
| `POST /metrics/traffic/rank` | 门架/站/省界/服务区/路段排名 | Gold |
| `POST /metrics/toll/summary` | 收费汇总 | Gold |
| `POST /metrics/boundary/summary` | 省界过境 | Gold |
| `POST /metrics/service-area/summary` | 服务区 | Gold |
| `POST /metrics/traffic/incidents` | 交通事件 | Gold |
| `POST /metrics/equipment/availability` | 设备在线率 | Gold |
| `POST /events/search` | 事件检索（游标） | StarRocks（≤90d）/ES（模糊） |
| `POST /vehicles/trajectory` | 车辆轨迹（body `vehicleRef`） | GaussDB（≤90d）/Iceberg（冷） |

完整 OpenAPI 3.1（含示例、错误样例、`partialPlate`、5min grain）见 [附录 F](../appendix/F-portal-metrics-openapi.yaml)。

### 5.3 轨迹端点（唯一形态）

```http
POST /api/v1/portal/vehicles/trajectory
```

```json
{
  "vehicleRef": { "scheme": "LEGACY_PLATE", "value": "赣B21E85", "partialPlate": false, "plateColor": "BLUE" },
  "startTime": "2026-12-10T00:00:00Z",
  "endTime": "2026-12-11T00:00:00Z",
  "states": ["COMPLETE"],
  "fields": ["eventTime", "lon", "lat"],
  "page": { "limit": 50, "cursor": null }
}
```

- `scheme` 固定 `LEGACY_PLATE`；其他值 400。
- `partialPlate=true` 时允许前缀/片段，长度 ≥2。
- 路径中不接受 `hmac:v…` token；传 token → 400。
- 响应只回 `plateMasked`；**不返回 `plateToken`**（token 仅湖仓内部）。
- 必须用户 JWT + `plate:read` + 审计；`orgScopes` 与查询范围求交。

### 5.4 错误语义

| HTTP | code | 处理 |
|---:|---|---|
| 400 | `INVALID_ARGUMENT` | 参数/日期/分页/维度错误 |
| 400 | `INVALID_VEHICLE_REF` | token 或非法 scheme |
| 401 | `UNAUTHENTICATED` | 无有效身份 |
| 403 | `FORBIDDEN_SCOPE` | 越权/空 scope |
| 403 | `APPROVAL_INVALID` | 导出审批无效 |
| 404 | `NOT_FOUND` | 资源不存在；不计熔断 |
| 409 | `CONFLICT` | 任务状态/版本冲突 |
| 422 | `UNPROCESSABLE_QUERY` | 范围/字段超规则 |
| 429 | `RATE_LIMITED` | 超限额 |
| 503 | `DATA_UNAVAILABLE` | 数据源不可用，不假装空 |
| 503 | `AUTHZ_UPSTREAM_UNAVAILABLE` | UUM 不可用 |
| 504 | `UPSTREAM_TIMEOUT` | 依赖超预算 |

禁止 `200 + code=500` 静默失败。

### 5.5 分页与幂等

- 仅 `events/search`、`trajectory` 分页；默认 50，事件最大 500，轨迹点最大 1000。
- 游标不透明；排序 `(eventTime, eventId)`；返回 `hasMore/nextCursor`；不返回不可靠 `total`。
- 读 POST 安全可重试；导出提交必须 `Idempotency-Key`（24h 去重）。

---

## 6. 旧路由冻结与 Header 元数据

`/api/v1/bigscreen/stats/*`：

- **body 完全不变**（Backend 直接反序列化 `List`/`VO`）。
- 元数据只走 Header：`X-Request-Id`、`X-Data-Source`、`X-Data-As-Of`、`X-Data-Age-Ms`、`X-Degrade`、`X-Cache`、`X-Metric-Version`。
- 新能力（分页、筛选、口径版本）只进 `/api/v1/portal/*`。
- 冻结清单在附录 A 标 `KEEP`，并记录 owner 与复核日期。

---

## 7. Backend 迁移要求

### 7.1 复用而非另造

扩展 `TrafficApiClient`/`TrafficApiHttpClient`/`ResilientApiExecutor`：

- 新 DTO、场景分类、连接/读超时、错误码映射、可观测指标。
- GET 仅对幂等请求按场景重试；POST 指标查询需显式幂等键；导出提交不重试。
- 404/契约未实现不计熔断；超时/网络/5xx 按调用域隔离熔断。
- `hybrid` 可保留 legacy/Redis 兜底，但必须标 `X-Degrade`/`X-Data-Source`；强制 `api` 模式不得静默回退本地 SQL。
- 超时预算：Backend > API 查询超时 + 传输缓冲（建议 +30%）。

### 7.2 超时预算（建议）

| 场景 | API 超时 | Backend 超时 |
|---|---:|---:|
| 指标查询 | 2s | 3s |
| 列表查询 | 3s | 4s |
| 轨迹详情 | 3s | 4s |
| 导出提交 | 2s | 3s |
| 导出下载 | 30s（流式） | 60s |

### 7.3 开关

复用 `FeatureSwitchService` 与 `GraySwitchProperties`；关键开关见 §9.2。

### 7.4 指标域边界

| 域 | 权威 | 出口 | M5 |
|---|---|---|---|
| 车辆指标（流量/收费/省界/服务区/事件/设备） | Iceberg Gold | API `/portal/metrics/*` | 是 |
| 逃费/稽核/收入/预警 | Backend MySQL + `dws_*` | Backend 接口，标 `BACKEND_LEGACY_DB` | `M5-B`，不在本期 |
| 轨迹 | GaussDB | API 轨迹接口 | 是（读模型） |

`dws_*` 由 `dws-worker` 维护，`DwsEtlService` 迁出 API；不得宣称 Gold 已覆盖这四类。

---

## 8. Redis 兼容策略

| 旧 Key | 兼容生产者 | 原则 | 期限 |
|---|---|---|---|
| `GANTRY_CACHE` | `dim_gantry` 投影 | 字段/序列化不变 | 至 M5 |
| `TOLL_CACHE`/`CACHE_TOLL_INFO` | `dim_toll_station` + 状态 Provider | 基础资料与动态状态分开 | 至 M5 |
| `SERVICE_AREA_CACHE` | `dim_service_area` 投影 | 保留 `serviceCode/orgCode/sectionCode` | 至 M5 |
| `CACHE_TOLL_DAY_FLOW`/`CACHE_TOLLAGE_DAY_FLOW` | Gold 小时/日 Cache Adapter | 定义统计时点/客货/去重 | 至 M4 |
| `CACHE_FLOW_RANK`/Top Flow | Gold Rank Cache Adapter | Key 加范围/版本/权限 | 至 M4 |
| `CACHE_EQUIPMENT_ONLINE` | Equipment API | 保留别名 + `asOf` + 完整率 | 至 M5 |
| `LOCATION_PLATFORM_CACHE` | Location latest projection | 只服务当前定位 | 长期（明确例外） |
| `CACHE_GD_YD`/`CACHE_GD_CON` | 外部地图/事件适配器 | 区分外部路况与内部事实 | 长期 |

**允许直读 Redis 的兼容清单**（白名单，需 Portal Owner 签字）：

- 仅上表 Key；新增 Key 必须登记 owner、TTL、schemaVersion、消费方。
- 禁止 `HGETALL`/`LRANGE 0 -1` 扫描大集合；改为按 key/分页/版本读取。
- 缓存必须带 `schemaVersion/generatedAt/asOf/source/metricVersion`。
- Redis 故障只能回退到标 `stale` 的读模型，禁止空数组伪装。

---

## 9. 迁移阶段、开关与回滚

### 9.1 阶段

| 阶段 | 读路径 | 写/计算 | 放量要求 | 回退 |
|---|---|---|---|---|
| M0 | 现状 | 现状 | 452 矩阵 100%、所有权矩阵、生产基线 | 不变 |
| M1 | Portal 经 Adapter 调现有 API | 不变 | DTO/权限/延迟契约 100% | Adapter flag off |
| M2 | 主读旧、新 API shadow | Gold 影子 | ≥7 天，差异记录 | 保持旧主读 |
| M3 | 按组织/页面灰度 | Gold 持续 | 5%→25%→50%→100%，每级 ≥3 天 | 按域开关 |
| M4 | 新 API 主读，旧 Redis 降级 | 稳定 | 30 天 + 月结 | 按域回滚 |
| M5 | 只保留批准接口 | 停旧统计 | `LEGACY_DB=0`、旧 Redis 读=0、旧外部统计=0、消费者=0 | 发布回滚窗口 |

### 9.2 开关注册表

| 开关 | 默认 | 作用域 | 回滚 |
|---|---|---|---|
| `stats-api-first` | true | Backend 大屏 | false |
| `export-approval` | **false → 目标 true** | 导出 | true；未 true 关闭 full |
| `traffic.query.engine` | legacy | API 查询 | legacy |
| `traffic.bigscreen.stats-enabled` | false | API 统计 | false |
| `traffic.sync.enabled` | false | ES Outbox | false |
| `traffic.reconcile.enabled` | false | ES 对账 | false |
| `traffic.es.auto-bootstrap` | false | ES | 保持 false |
| `portal.metrics.<domain>.mode` | off | API 指标 | off |
| `portal.adapter.<domain>.mode` | off | Portal | off |
| `scheduler.mode` | single | 调度 | single |
| `dws.worker.mode` | legacy-in-api | Backend ETL | legacy-in-api |
| `traffic.revision.apply-online` | false | 在线修订 | false |

### 9.3 回滚条件（量化）

出现任一，立即停扩量并按域回滚：

- 指标差异：精确计数 >0；金额 >0 分；比例 >0.01pp；Top-N 集合一致率 <99%。
- P95 超 SLO 20% 持续 15min，或错误率 >1%。
- 越权/敏感数据暴露 1 例。
- freshness 超 SLA 2 倍。
- 导出任务失败率 >5%，或单任务 >30min 未完成。
- 页面出现“错误空结果”。

---

## 10. 验收指标

| 类别 | 条件 |
|---|---|
| 契约兼容 | 旧字段名/空值/日期/金额单位/排序/分页/错误响应有 golden |
| 数据正确 | 同窗口、同权限、同筛选、同截止时间；阈值见 §9.3 |
| 权限 | 8 类越权测试全过 |
| 延迟 | 按 §5 与 04 §5 的 QPS/数据集 |
| 新鲜度 | 页面显示 `asOf/age`；超 SLA 标 stale |
| 降级 | ES/GaussDB/Redis/Gold/StarRocks 故障各有明确行为 |
| 导出 | 展示/全字段分路径；审批、限流、保留、审计通过 |
| 回滚 | 单域可关，不需回滚全平台 |

---

## 11. 禁止事项

- Portal/Backend 直接访问 ES DSL、Trino SQL、StarRocks、Iceberg。
- 把 `LOCATION_PLATFORM_CACHE` 的最新/上次位置当连续轨迹。
- 把服务区当前快照当进出场历史。
- 把收费、门架、站、省界、称重相加当“车辆总数”。
- 大屏请求同步触发 backfill/compaction。
- 失败返回空数组且无 `degraded/source/asOf`。
- 新旧链路同时写同一 ES 索引且无统一外部版本。
- 用 `plateToken` 作为在线查询入参或响应字段。

---

## 12. 联调顺序

1. API 发布 OpenAPI/DTO 与 mock；Portal/Backend 接 mock 做契约测试。
2. API 接 StarRocks/Gold，输出 `asOf/source/quality`。
3. Portal Adapter 接一个域，先 shadow read。
4. Backend 扩展 `TrafficApiClient`，不开直连。
5. 固定脱敏样本做接口/指标/页面一致性报告。
6. 单管理中心或单页面灰度，观察 ≥1 业务周期再扩。

---

## 13. 代码落点

| 仓库 | 目录 | 说明 |
|---|---|---|
| `digital-brain-portal` | `brainui/application/`、`provider/`、`client/portaldata/` | 先抽 Facade/Provider |
| `car-monit-backend` | `ruoyi-system/.../integration/api/` | 扩 DTO/client scenario/开关 |
| `car-monit-api` | `controller/v1/portal`、`service/v1/portal` | 指标 Facade、权限下推、缓存 |
| `car-monit-flink` | 新增 `flink-lake-archive`、`flink-lake-silver` | 与在线作业分离部署 |
| 湖仓 IaC | Catalog/桶/StarRocks/Trino | 平台 Owner 指定仓库 |

---

## 14. 参考

- [附录 A 接口迁移矩阵说明](../appendix/A-Portal接口迁移矩阵说明.md)
- [附录 C 指标注册表](../appendix/C-指标注册表.csv)
- [附录 F OpenAPI](../appendix/F-portal-metrics-openapi.yaml)
- [Portal dev](https://github.com/kai-cn/digital-brain-portal/tree/dev)
- [Backend V3 决策](https://github.com/kai-cn/car-monit-backend/blob/master/docs/decisions-v3.md)
