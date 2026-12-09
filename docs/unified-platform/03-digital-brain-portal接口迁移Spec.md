# 03. digital-brain-portal 接口迁移与兼容 Spec

- 版本：v0.1
- 日期：2026-12-10
- 状态：接口迁移设计稿；逐接口字段、权限、样例响应须由三仓联调冻结
- 目标系统：`digital-brain-portal`、`car-monit-backend`、`car-monit-api`

## 1. 目的与边界

本 Spec 规定 Portal 与 Backend 如何消费新的在线数据和湖仓 Gold 指标，同时保留现有页面、权限、视频、业务流程和 API 兼容性。

强制边界：

1. Portal 和 Backend 均不得直连 GaussDB、ES、Kafka、Flink、Iceberg、Trino 或 OBS。
2. `car-monit-api` 继续作为车辆流水、轨迹、检索、导出和在线事件服务入口。
3. 新增 Portal 指标 API 可以部署在 `car-monit-api` 的独立模块，或经 API Gateway 转发到独立 Metrics Service；不得直接把 SQL/Trino 连接写入 Portal。
4. Backend 维持 `vehicleMonitor.baseUrl` 和已实现的 `TrafficApiClient` 调用方式；不因新增 Portal API 让 Backend 另行访问湖仓。
5. 既有 API 在灰度窗口内保持兼容；切换由配置开关控制；只有新旧数据核对与回滚验证通过后才可下线旧依赖。

## 2. 现有接口能力与待补缺口

### 2.1 car-monit-api 已存在、可复用接口

| API 能力 | 已有路径 | 当前用途 | 迁移判断 |
|---|---|---|---|
| 门架流水列表 | `GET /base/snapshotflow/list` | 门架抓拍分页/过滤 | 继续作为 Portal/Backend 需要明细时的在线入口 |
| 收费流水列表 | `GET /base/feerecords/list` | 收费交易分页/过滤 | 继续复用 |
| 轨迹查询 | `GET /base/sysutil/carTrackQueryByCarNo`、`/carTrackQueryByTime` | 车牌/时间查询历史轨迹 | 继续作为在线轨迹兼容入口；响应结构需保持 `TrailInfo` 契约 |
| 扩展流水 | `/base/provcapture/list`、`/base/stationcapture/list`、`/base/vehicleweight/list`、`/base/feeGantry/list`、`/base/feeStationEnter/list`、`/base/feestationexit/list`、`/manager/fwqclls/list` | 省界抓拍、收费站抓拍、称重、交易、出入口、服务区车辆 | 继续作为在线明细入口；各端点需明确分页/权限和数据源 |
| 统一大表查询 | `GET /api/v1/large/snapshot`、`/fee`、`/trail` | 大范围三类数据查询 | 保留兼容；逐步推荐统一查询接口 |
| 统一查询 | `GET /api/v1/unified/{ds}/list` | snapshot/fee/trail 统一分页 | 可作为旧页兼容路径；深分页使用 V3 |
| V3 组合检索 | `POST /api/v3/traffic/list` | PIT + `search_after` 深分页 | 新版列表/导出客户端优先评估该能力，需先完成 API Client 契约和分页语义确认 |
| 分组统计 | `GET /api/v1/large/stats/group` | 大表字段聚合 | 适用于受控明细分析，不替代 Gold 指标字典 |
| 异步导出 | `/api/v1/large/export/submit`、`/export/status/{taskId}`、`/export/download/{taskId}` | 展示/全字段异步导出 | 继续复用；明确展示字段与全字段权限、文件保留和审批 |
| BigScreen 统计 | `/api/v1/bigscreen/stats/escape`、`/audit`、`/income`、`/warning-top` | 追缴、逃费、收入和预警 Top | 复用已实现能力；统一响应元数据和指标字典 |
| 实时预警 | `GET /api/v1/bigscreen/warning/list` | 车辆预警列表 | 复用，ES 不可达应明确 503/降级来源 |
| 运维/对账 | `/api/v3/es/status`、`/readiness`、`/sync/backfill`、`/sync/reconcile`、`/sync/outbox/relay` 等 | ES 初始化、回灌、对账和同步运维 | 仅内部网络和运维身份；Portal 普通用户禁止访问 |

实际 API 路由应以目标发布 commit 的运行路由清单为最终依据；本表为当前 `iot-flink-deepseek` 基线可读取的代码接口。

### 2.2 Portal 当前数据依赖

| Portal 当前代码/接口 | 当前数据来源特征 | 新架构处理 |
|---|---|---|
| `TrafficFlowService` | 外部 `trafficFlowUrl`：cross resource/detail、org statistics、flow/fee resource、date/history、bulletin | Gold 指标 API 的首批替代对象；过渡期保留原服务并进行同条件核对 |
| `BrainFlowRankClient` / `BrainFlowRankServiceImpl` | 外部 `brainFlowRankUrl` 和 service URL；section/boundary/toll/service 排名、变化、OD、拥堵 | 迁移到统一指标字典和 Gold 主题；外部 API 只作基线/兜底，不作为湖仓原始来源 |
| `NewBigScreenServiceImpl` | Redis 读模型、外部视频/救援/天气/广播/地图、数据库 Mapper | 抽出 `BigScreenFacade`；车辆/流量/收费统计走统一 API；视频/救援/天气继续由专业系统提供 |
| `TollageServiceImpl` / `TollageController` | Redis统计缓存、流量 API、权限、导出 | 车辆流量/收费指标走 Gold API；收费明细走 car-monit-api；Excel 改异步导出 |
| `ServiceAreaServiceImpl` / `ServiceAreaVehicleServiceImpl` | `SERVICE_AREA_CACHE`、车辆快照、收入/能源/评价缓存、BrainFlowRank | 基础维度映射 dim_service_area；车辆事实须源事件/增量接口；收入/能源/评价由各源主数据所有者供数 |
| `BridgeServiceImpl` / `IDigitalApi` | 数字平台的省界称重查询接口 | 首期通过适配器提取称重源记录；称重历史进入 Silver；不要把已有查询 API 当作完整 CDC 事件流 |
| `RealTimeTrafficController` / `TrafficIncidentServiceImpl` / `TrafficPoliceServiceImpl` | Redis拥堵/事件/救援缓存，地图和专业系统 | 交通事件与救援状态事件标准化；实时列表 API + Gold 统计 API 分离 |
| `VideoServiceImpl` / `VideoController` | 海康 Artemis/视频资源/播放 URL | 继续对接视频平台；Iceberg只存摄像机维度、AI事件与媒体引用元数据 |
| `LocationPlatformCache` | 以车牌为键保存设备和当前/上次位置 | Redis继续提供 latest view；历史定位需从位置平台历史接口/消息订阅单独采集 |
| `DailyServiceImpl` / `DailyTask` | 读取当日缓存、TrafficFlow 简报 API、写 Portal MySQL 日报 | 日报统计改读 Gold 日主题；日报审批/文档内容仍由 Portal 管理 |

Redis Key 如 `GANTRY_CACHE`、`TOLL_CACHE`、`SERVICE_AREA_CACHE`、`CACHE_TOLL_DAY_FLOW`、`CACHE_TOLL_INFO`、`CACHE_FLOW_RANK`、`CACHE_EQUIPMENT_ONLINE`、`LOCATION_PLATFORM_CACHE` 等属于现有读模型。新平台应由 Adapter 生成兼容结构，而不是让新湖仓直接读取这些旧缓存来建事实表。

## 3. 目标服务分层和代码改造

推荐将 Portal 当前复杂 Controller/Service 逐步整理为：

```mermaid
flowchart TB
  C[Controller] --> F[Application Facade]
  F --> D[Domain Service / Use Case]
  D --> P[Data Provider Interface]
  P --> OLD[Legacy Redis / MySQL Adapter]
  P --> API[car-monit-api Client Adapter]
  P --> EXT[Video / Rescue / Weather / Map Adapter]
  API --> ROUTE[car-monit-api]
  ROUTE --> DB[GaussDB / ES / Redis]
  ROUTE --> GOLD[Gold Metrics API / Read Model]
```

迁移原则：

- Controller 只负责 HTTP DTO、校验、鉴权注解和调用 Facade；不直接执行全量 Redis 读取或复杂聚合。
- Facade 负责组合页面需要的业务数据并设置数据来源/时间/降级标记。
- Domain Service 承载指标口径、权限范围和业务规则，不依赖具体 Redis Key 或 ES DSL。
- Provider Interface 将 Legacy Redis、car-monit-api、视频/救援等适配器隔离。
- 每个模块以业务能力小步改造，保持旧响应结构；不能在同一 PR 同时改变接口、口径和底层数据。

## 4. 新增 Gold/Portal 指标 API

现有 `/api/v1/bigscreen/stats/*` 只覆盖部分 escape/audit/income/warning 指标，不能覆盖 Portal 目前所有 TrafficFlow、BrainFlowRank、服务区、收费站和路段大屏数据。建议新增带版本的 Portal 指标接口族，落在 `car-monit-api` 的 Portal Metrics Facade 或专用 BFF 服务。

### 4.1 推荐路径

| API | 方法 | 请求核心字段 | 返回数据 |
|---|---|---|---|
| `/api/v1/portal/metrics/highway/overview` | POST | `startTime`、`endTime`、`orgCodes`、`roadCodes`、`scope` | 全省/机构范围总流量、收费额、事件数、设备在线率 |
| `/api/v1/portal/metrics/traffic/flow` | POST | 时间范围、粒度、facilityType、设施/路段/组织编码、方向 | 车流量时序和客货车分类 |
| `/api/v1/portal/metrics/traffic/rank` | POST | 时间范围、rankType、dimension、limit、组织范围 | 门架/收费站/省界/服务区/路段排名 |
| `/api/v1/portal/metrics/toll/summary` | POST | 时间范围、收费站/路段/组织编码、金额口径 | 实收、交易数、客货车流、同比环比 |
| `/api/v1/portal/metrics/boundary/summary` | POST | 时间范围、省界/相邻省编码、方向 | 省界过境流量和称重统计 |
| `/api/v1/portal/metrics/service-area/summary` | POST | 时间范围、serviceAreaCode、组织范围 | 服务区流量、停留、客货车、预警 |
| `/api/v1/portal/metrics/traffic/incidents` | POST | 时间范围、事件类型、路段、状态 | 交通事件和状态统计 |
| `/api/v1/portal/metrics/equipment/availability` | POST | 时间范围、设备类型、组织/路段/设施 | 在线率、故障数、采集完整率 |
| `/api/v1/portal/events/search` | POST | 事件类型、时间、设施、车牌 token、分页游标 | 经授权的事件检索列表 |
| `/api/v1/portal/vehicles/{plateKey}/trajectory` | POST | 时间范围、轨迹状态、字段投影 | 经授权车辆轨迹服务 DTO；底层复用轨迹 API |

所有新端点是**拟新增契约**，不是声称当前代码已经实现。端点应通过 OpenAPI 3 维护，并由契约测试生成 Java/Python/Go client 或至少固定 JSON golden files。

### 4.2 请求示例

```json
{
  "startTime": "2026-12-09T16:00:00Z",
  "endTime": "2026-12-10T16:00:00Z",
  "grain": "HOUR",
  "dimensions": {
    "organizationCodes": ["ORG001"],
    "roadCodes": ["GXX"],
    "sectionCodes": [],
    "facilityCodes": []
  },
  "filters": {
    "vehicleClasses": ["PASSENGER", "TRUCK"],
    "travelDirection": "UP"
  },
  "page": { "limit": 100, "cursor": null }
}
```

服务端必须从 token claims 获取 userId、tenant/org scope、roles/permissions；请求中的 organizationCodes 与其授权范围求交集。无权访问或授权范围为空时不得返回全省数据。

### 4.3 响应统一元数据

```json
{
  "requestId": "trace-request-id",
  "asOf": "2026-12-10T16:00:00Z",
  "source": "GOLD_DWS",
  "freshnessMs": 28000,
  "degraded": false,
  "quality": {
    "status": "OK",
    "lateEventCount": 12,
    "approximate": false,
    "metricVersion": "traffic-flow-v1"
  },
  "data": { }
}
```

建议同时提供 HTTP Header：`X-Request-Id`、`X-Data-Source`、`X-Data-As-Of`、`X-Data-Age-Ms`、`X-Degrade`、`X-Cache`。响应体字段为强兼容契约，Header 供 UI、监控和日志使用。

建议错误语义：

| HTTP | 错误码 | 处理 |
|---:|---|---|
| 400 | `INVALID_ARGUMENT` | 查询参数、日期、分页或维度编码错误 |
| 401 | `UNAUTHENTICATED` | 无有效身份 |
| 403 | `FORBIDDEN` | 身份有效但无对应组织/字段/导出权限 |
| 404 | `NOT_FOUND` | 资源/任务不存在；不作为基础设施熔断失败 |
| 409 | `CONFLICT` | 任务状态、版本或导出冲突 |
| 422 | `UNPROCESSABLE_QUERY` | 查询范围/字段超出产品规则 |
| 429 | `RATE_LIMITED` | 超出用户/组织/调用方限额 |
| 503 | `DATA_UNAVAILABLE` | 必需数据源不可用；不得假装空数据 |
| 504 | `UPSTREAM_TIMEOUT` | 查询依赖超过预算 |

不得用 HTTP 200 + `code=500` 静默表示上游失败；若为遗留兼容必须在 Adapter 内明确转换并记录 contract violation。

## 5. 门户业务模块迁移矩阵

| Portal 模块/业务入口 | 目标数据服务 | API/数据来源 | Portal 改造 | 阶段 |
|---|---|---|---|---|
| `NewBigScreenServiceImpl` 综合大屏 | Overview、Traffic Flow、Incident、Device Availability、Weather/Rescue/Video 专业适配器 | 新 `/api/v1/portal/metrics/highway/overview` 等；专业系统保留 | 抽 `BigScreenFacade`；Redis 只作短期读模型 | 1 |
| `TollageServiceImpl` / `TollageController` | Toll Summary、Traffic Rank、Fee Records Query、Export | 新 Gold Toll API + 既有 `/base/feerecords/list` + 异步导出 | 保持旧 DTO/Excel 字段，先双读核对 | 1 |
| `BrainFlowRankServiceImpl` / `BrainFlowRankClient` | Traffic Rank/Trend | 新 rank API；旧 BrainFlowRank 暂留基线 | 对齐 rankType、时间粒度、distinct 口径 | 1 |
| `ServiceAreaServiceImpl` | Service Area Summary | 新服务区 Gold API + 收入/能源/评价专业来源 | Redis 基础维度保留，历史车辆改由 DWD 事件 | 2 |
| `ServiceAreaVehicleServiceImpl` | Service Area Live State / Event Search | `car-monit-api` 事件服务 + Redis live snapshot | 区分当前在场车辆与历史进出事件 | 2 |
| `BridgeServiceImpl` / `WeighController` | Boundary/Weight Summary 与 Weight Event Query | 现有 Digital API 过渡；Silver 称重事件/API | 增加原始源 ID、称重点维度和跨省方向 | 2 |
| `RealTimeTrafficController` | Incident/Control/Congestion API | 新事件 API + 高德/百度路况等专业源 | Controller 逻辑抽 Facade，分离事件事实和外部路况 | 2 |
| `TrafficIncidentServiceImpl` / `TrafficPoliceServiceImpl` | Incident Lifecycle / Rescue / Road Assets | 事件服务、救援服务、设施维度服务 | 明确事件状态机、责任组织和时间线 | 2 |
| `VideoServiceImpl` / `VideoController` | Camera/Video API | 现有海康平台；湖仓 AI 事件元数据 | 继续视频播放；媒体 URI 授权，不复制视频流 | 3 |
| `MonitorServiceImpl` | Equipment Availability | 设备事件/DWS + Redis 当前状态 | 在线率引入采集完整率/统计窗口 | 3 |
| `DailyServiceImpl` / `DailyTask` | Daily Gold Metrics | 新日报指标 API / Gold | 保留日报编辑、归档、下载；数据来源改为 Gold | 3 |
| `LocationPlatformCache` 相关查询 | Latest Position / Location History | Redis latest + 位置平台历史数据接入 | 不能从最新/上一次位置推断全量历史轨迹 | 3 |

## 6. 现有 Redis Key 兼容策略

迁移期间保留 Portal 当前读模型，不允许一次性修改所有消费者。

| 旧 Key/模型 | 兼容生产者目标 | 迁移原则 |
|---|---|---|
| `GANTRY_CACHE` | 统一 `dim_gantry` 投影服务 | 字段映射、Key 和 Redis 序列化保持兼容 |
| `TOLL_CACHE` / `CACHE_TOLL_INFO` | `dim_toll_station` + Toll Status Provider | 基础资料与动态车道状态分开刷新 |
| `SERVICE_AREA_CACHE` | `dim_service_area` 投影服务 | 保留现有 `serviceCode/orgCode/sectionCode` 等字段映射 |
| `CACHE_TOLL_DAY_FLOW`、`CACHE_TOLLAGE_DAY_FLOW` | Gold 小时/日指标 Cache Adapter | 必须定义统计时点、客货分类、重复计算口径 |
| `CACHE_FLOW_RANK`、Top Flow Cache | Gold Rank API Cache Adapter | Key 加入时间范围、指标版本、权限范围 |
| `CACHE_EQUIPMENT_ONLINE` | Equipment Availability API | 保留现字段别名，增加 `asOf` 和采样完整率 |
| `LOCATION_PLATFORM_CACHE` | Location latest projection | 只服务当前定位；历史留在 DWD |
| `CACHE_GD_YD`、`CACHE_GD_CON` | 外部地图/交通事件适配器 | 区分外部实时路况与内部事件事实 |

### 6.1 Redis 数据格式和刷新要求

- 所有新共享缓存使用 JSON/稳定字段 DTO；禁止 Java 原生序列化作为跨语言 API。
- Key 统一命名空间：`dbp:{env}:{domain}:{scope}:{queryHash}`；旧 Key 在兼容期单独保留，不改变其含义。
- 缓存必须带 schemaVersion、generatedAt、asOf、source、metricVersion 和可选 quality。
- 缓存键纳入机构范围、租户、过滤条件、时间窗口和权限版本，禁止跨权限读命中。
- L1/L2 双级缓存可保留；刷新采用 stale-while-revalidate 或异步预热，不要在每个页面请求中全量 `HGETALL`/`LRANGE 0 -1` 扫描大集合。
- Redis 故障回退只能回退到明确标记为 stale 的兼容读模型；禁止空数组伪装成没有车辆或没有事件。

## 7. Backend 迁移要求

Backend 继续调用 car-monit-api，不能让它为了适配 Digital Brain Portal 再直接读取 Iceberg。

现有 `TrafficApiClient`/`TrafficApiHttpClient`/`ResilientApiExecutor` 应扩展而不是另造一套 HTTP Client：

- 为新 API 添加类型化 request/response DTO、场景分类、连接/读取超时、错误码映射和可观测指标。
- GET 只对幂等请求按场景重试；POST 指标查询如确保幂等也应显式设置请求幂等键；导出提交等非幂等 POST 默认不重试。
- 404/契约未实现不能计入基础设施熔断；超时/网络/5xx 可按调用域隔离熔断。
- `hybrid` 模式可保留 legacy/Redis fallback，但必须在响应头和日志标记 `X-Degrade`、`X-Data-Source`；强制 `api` 模式不得静默回退到未经批准的本地 SQL。
- 列表、统计、轨迹、扩展流水、导出提交、下载必须有各自 timeout budget；Backend timeout 必须大于 API query timeout 加传输缓冲。
- Backend 不应在请求路径执行大规模 `/sync/full`；同步、回灌和修复需走受保护的后台任务/运维通道。

## 8. API 迁移阶段

| 阶段 | 读路径 | 写/计算路径 | 放量要求 | 回退 |
|---|---|---|---|---|
| M0 保持现状 | 全部旧 API/Redis/外部服务 | 现有 Flink/GaussDB/ES | 收集真实接口/Key/指标基线 | 不变 |
| M1 API 代理化 | Portal 先经 Adapter 调现有 car-monit-api 和专业系统 | 旧数据计算不变 | DTO 字段/权限/延迟 100% 契约测试 | Adapter Feature Flag 关闭 |
| M2 新旧双读 | 业务页面主读旧数据，新 API shadow read | 新 Gold 影子计算 | 仅记录差异，不展示新结果；同窗口同权限 | 保持旧主读 |
| M3 灰度新读 | 按组织/用户/大屏页面小流量读新 API | Gold 计算持续，旧逻辑仍保留 | 指标差异、freshness、成功率和 P95 达标 | 按开关回旧读 |
| M4 扩大范围 | 新 API 成为主读，旧 Redis 作短时降级 | 数据产品稳定 | 业务 owner 签收指标口径 | 按域回滚 |
| M5 清退 | 只保留批准的兼容接口 | 停止被替换的外部统计请求 | 至少一个业务周期稳定且追溯完整 | 仍保留发布回滚窗口 |

双读比较必须同时间区间、同组织权限、同筛选条件、同指标版本；差异报告至少输出总量差、分类差、缺失 key、最大绝对/相对差、数据新鲜度和数据源版本。不能拿不同时间生成的两个 Redis 快照直接比较。

## 9. 迁移验收指标

| 类别 | 验收条件 |
|---|---|
| 契约兼容 | 旧页面字段名、空值、日期、金额单位、排序、分页和错误响应全部有 golden contract |
| 数据正确 | 同窗口旧/新读结果按指标定义达到阈值；精确计数不得使用近似指标冒充 |
| 权限 | 越组织、越租户、无权限字段、跨范围导出测试均被拒绝 |
| 延迟 | API/Portal 页面 P95/P99 满足部署 Spec；不得把 Trino 分析 SQL 放入同步页面关键路径 |
| 新鲜度 | 页面展示 `asOf` / age；延迟超过指标 SLA 时返回 stale/degraded 标记 |
| 故障降级 | ES/GaussDB/Redis/Gold/API 故障各有明确降级或 503；不能返回误导性的空结果 |
| 导出 | 展示字段/全字段分路径，PIT/游标/对象存储下载、审批、限流、保留和审计均通过 |
| 回滚 | 单域可关新 API/新缓存/新指标，不需回滚全部数据平台；旧链路可在约定窗口恢复 |

## 10. 禁止事项

- Portal/Backend 不得直接访问 ES DSL 或 Trino SQL。
- 不得将 Redis `LOCATION_PLATFORM_CACHE` 的最新和上一位置当作连续历史轨迹点。
- 不得把 `ServiceAreaVehicle` 当前快照当作完整进出场事件历史。
- 不得把收费交易、门架抓拍、收费站抓拍、省界抓拍和称重记录相加作为“车辆总数”，除非指标口径定义了去重范围。
- 不得让 BigScreen 请求同步触发全量数据同步、ES backfill 或 Iceberg compaction。
- 不得在接口失败时将异常映射成成功空数组而没有 `degraded/source/asOf`。
- 不得在新旧链路同时写同一个 ES 索引而没有统一外部版本/唯一写入者控制。

## 11. 联调顺序

1. API 团队发布 OpenAPI/DTO 和 mock；Portal/Backend 先接 mock 做前端契约测试。
2. API 接入真实 Gold 物化表/查询服务，输出 `asOf/source/quality`。
3. Portal Adapter 接入一个业务域，先 shadow read。
4. Backend 如有相关页面/接口，也通过 `TrafficApiClient` 扩展，不开直连数据库通道。
5. 用固定脱敏样本做接口级、指标级和页面级一致性报告。
6. 通过一个管理中心或一个页面小流量灰度；观察至少一个业务周期后再扩大。

## 12. 代码落点建议

| 仓库 | 建议目录/改造 | 说明 |
|---|---|---|
| `digital-brain-portal` | `brainui/application/`、`provider/`、`client/portaldata/` 或等价包 | 先抽 Facade/Provider，不强制立即换 Maven 模块 |
| `car-monit-backend` | 复用 `ruoyi-system/.../integration/api/TrafficApiClient` | 新增 portal metric DTO/client scenario、契约测试和 Feature Switch |
| `car-monit-api` | `pro-business-api/.../controller/v3/portal` / `service/v3/portal`（建议） | 新增 Portal Metrics Facade、指标注册表、权限下推、缓存和响应元数据 |
| `car-monit-flink` | 复用 `flink-trail-common` 的事件模型；新增独立 lakehouse archive/transform 作业模块 | Archive 与在线轨迹 Job 分离部署 |
| 湖仓 IaC/平台仓库 | Catalog、对象存储、Trino/Spark、监控和权限配置 | 具体仓库在平台 owner 指定后确定；本 Spec 不虚构仓库名称 |

## 13. 参考实现

- [Portal dev 源码](https://github.com/kai-cn/digital-brain-portal/tree/dev)
- [API `TrafficApiClient`](https://github.com/kai-cn/car-monit-backend/blob/master/ruoyi-system/src/main/java/com/ruoyi/integration/api/TrafficApiClient.java)
- [Backend V3 决策记录](https://github.com/kai-cn/car-monit-backend/blob/master/docs/decisions-v3.md)
- [API LargeScaleQueryController](https://github.com/kai-cn/car-monit-api/blob/iot-flink-deepseek/pro-business-api/src/main/java/com/ruoyi/base/controller/LargeScaleQueryController.java)
- [API V3 TrafficQueryController](https://github.com/kai-cn/car-monit-api/blob/iot-flink-deepseek/pro-business-api/src/main/java/com/ruoyi/base/controller/v3/TrafficQueryV3Controller.java)
- [API Flink README](../../car-monit-flink/README.md)