# car-monit-api / car-monit-backend：流水查询与导出开发规格说明（Development Spec）

- 文档类型：Engineering Specification
- 版本：1.0
- 日期：2026-11-28
- 对应架构：`高速公路车辆监测系统：8 亿级流水查询独立架构设计.md`
- 开发范围：API 查询服务、ES 索引、GaussDB 分区/索引、Redis 字典缓存、数据同步、导出、Backend UI/HTTP 客户端

---

## 1. 开发目标

实现三类流水在最近 365 天范围内的统一查询能力：

1. 门架抓拍：`/base/snapshotflow/list`，表 `ods_rt_szdn_snapshot_flow_addcode`，时间字段 `snapshottime`，车牌字段 `platenumber`。
2. 收费流水：`/base/feerecords/list`，表 `ods_lwzxsfsj_fee_records_01`，时间字段 `transtime`，车牌字段 `vehicleplate`。
3. 车辆历史轨迹：`/carTrackQueryByCarNo`，表 `jl_data01.zdata_trail_fitting`，时间字段 `extime`，车牌字段 `envehicleid`。

每类查询都支持：
- 时间范围；
- 车牌任意位置包含匹配；
- 管理中心、路段、路线、门架、收费站名称包含匹配；
- 分页、稳定排序、详情；
- 展示字段导出和全字段导出；
- 权限过滤、审计、限流。

**不改变系统边界：** Backend 只调用 API；API 才访问 GaussDB、ES、Redis 和对象存储。

---

## 2. 仓库代码审查基线与待核验点

现有资料中出现的实现线索：

| 模块 | 资料指向 | 需要处理 |
|---|---|---|
| Backend API base URL | `ruoyi-admin/src/main/resources/application.yml` 中 `vehicleMonitor.baseUrl` | 保持统一配置，补充连接/读取超时、重试边界和健康检查 |
| 抓拍查询 | `OdsRtSzdnSnapshotFlowAddcodeMapper.xml` | 现有 `LIKE '%x%'` 不再用于大表模糊主路径 |
| 抓拍 Controller | `OdsRtSzdnSnapshotFlowAddcodeController.java` | 复核硬编码 `orgcode` 与 `sys_config:data_query` 逻辑，改为统一权限上下文 |
| 轨迹查询 | `ZdataTrailTracksMapper.xml` | `envehicleid` 为唯一车牌检索字段；`UNNEST(trailpoints)` 仅保留在明确的轨迹分析/详情场景 |
| Kafka 接入 | `SnapshotFlowKafkaConsumerV2.java` | 当前监听 `ods-rt-szdn-snapshot-flow`，解析 `{operationType,data}`；检查批量 ack 和部分失败语义 |
| ES 模板 | `snapshot_flow.json` | 既有 6 分片/ngram 模板应重新评估，改为按月索引和最小化 Mapping |
| Backend 大屏 | `BigScreenController.java` 等 | 固定统计从明细查询迁移到预聚合/Redis |

> 说明：本规格基于当前可读取的项目文档和其中的源码片段整理。GitHub 仓库文件接口在本轮未能成功返回完整源码，因此具体 Java 类、DTO、Mapper 方法名、现有响应包装和权限注解必须由开发人员在目标分支逐项核对后映射，不应凭本规格臆造类名或覆盖既有接口行为。

---

## 3. 统一查询 DTO

建议 API 内部统一 DTO，保留旧接口参数适配层：

```json
{
  "startTime": "2026-01-01T00:00:00+08:00",
  "endTime": "2026-01-08T00:00:00+08:00",
  "platenumber": "赣B21E85",
  "orgname": "吉安",
  "sectionname": "东",
  "roadname": null,
  "gantryname": null,
  "tollname": null,
  "pageSize": 20,
  "sort": "businessTime",
  "sortDirection": "DESC",
  "cursor": null,
  "includeTotal": false
}
```

字段规则：
- `startTime`、`endTime` 必填；按 `Asia/Shanghai` 解释；`startTime < endTime`。
- `endTime` 是排他边界，数据库条件使用 `>= start AND < end`。
- 最大跨度 365 天；超限返回 `TIME_RANGE_EXCEEDED`。
- 关键词 trim、Unicode NFKC、全角转半角；不得把中文车牌字符错误删除。
- `pageSize` 默认 20，最大 100。
- `sort` 只允许白名单：`businessTime`、`id`；默认 `businessTime DESC, id DESC`。
- `cursor` 是服务端签名/加密的游标令牌，不直接暴露 ES sort 数组或 PIT ID。
- 名称字段为 contains 语义；车牌字段为 contains 语义。
- 单字符车牌/名称默认拒绝或提示精确筛选；业务确认需支持单字符时，必须仅在码表范围内执行，不能扫描事实表。

### 3.1 数据表字段映射

| 统一字段 | 抓拍 | 收费 | 轨迹 |
|---|---|---|---|
| `businessTime` | `snapshottime` | `transtime` | `extime` |
| `plateRaw` | `platenumber` | `vehicleplate` | `envehicleid` |
| `plateNorm` | `platenumber` 规范化 | `vehicleplate` 拆分 `plate_core` | `envehicleid` 规范化 |
| `orgCode` | `orgcode`（若 DDL 有） | 以真实 DDL 为准 | 以真实 DDL/轨迹点为准 |
| `sectionCode` | `sectioncode` | 以真实 DDL 为准 | 从轨迹摘要/轨迹点提取 |
| `roadCode` | `roadcode` | 以真实 DDL 为准 | 从轨迹摘要/轨迹点提取 |
| `gantryCode` | `gantrycode` | 以真实 DDL 为准 | 从轨迹摘要/轨迹点提取 |
| `tollCode` | `tollcode` | 以真实 DDL 为准 | 入口/出口收费站编码（若有） |

禁止在 DDL 未核实前假设每张表都有相同维度列。若某类流水没有某维度的物理编码，应明确返回“不支持该过滤条件”或通过经验证的关联表映射，不能静默忽略过滤条件。

---

## 4. API 接口规格

### 4.1 兼容策略

- 首期保留现有三个路径，保持既有请求方式、响应包装、权限注解和字段命名兼容。
- 在 API 内部统一转换为 `TrafficQueryRequest`，由 `TrafficQueryService` 决定路由。
- 新版本优先提供 POST JSON 查询接口，避免长查询条件 URL 编码问题；路径建议 `/api/v2/traffic/{snapshot|fee|track}/search`，最终以仓库路由规范为准。
- Backend 的 `vehicleMonitor.baseUrl` 仍作为 API 根地址；不要在 Backend 复制存储路由逻辑。

### 4.2 现有接口适配

| 业务 | 现有接口 | API 内部处理 |
|---|---|---|
| 抓拍 | `/base/snapshotflow/list` | 旧 DTO → `TrafficQueryRequest` → `snapshot` 查询服务 |
| 收费 | `/base/feerecords/list` | 旧 DTO → `fee` 查询服务 |
| 轨迹 | `/carTrackQueryByCarNo` | 旧 DTO → `track` 查询服务 |

### 4.3 推荐统一响应

保持现有项目 `R`/分页响应包装；内部数据结构至少包含：

```json
{
  "code": 200,
  "msg": "success",
  "data": {
    "records": [],
    "pageSize": 20,
    "nextCursor": null,
    "hasMore": false,
    "total": null,
    "totalMode": "NONE",
    "queryId": "uuid",
    "dataFreshnessSeconds": 8
  }
}
```

- `totalMode=NONE`：不计算总数。
- `totalMode=CAPPED`：总数封顶（例如 10,000+）。
- `totalMode=EXACT_ASYNC`：精确总数另行异步计算。
- `dataFreshnessSeconds` 仅在 API 能可靠取得 ES 同步延迟时返回；否则省略。
- 旧接口如必须返回 `total`，在兼容层明确 total 的封顶语义，不伪装成精确总数。

### 4.4 错误码

| 错误码 | 含义 | HTTP |
|---|---|---:|
| `INVALID_TIME_RANGE` | 时间格式错误或起止颠倒 | 400 |
| `TIME_RANGE_EXCEEDED` | 超过 365 天 | 400 |
| `KEYWORD_TOO_SHORT` | 模糊关键词长度不足 | 400 |
| `UNSUPPORTED_FILTER` | 当前业务表不支持该维度 | 400 |
| `FORBIDDEN_SCOPE` | 无权限访问目标组织范围 | 403 |
| `QUERY_ENGINE_UNAVAILABLE` | ES 不可用且当前请求不能安全降级 | 503 |
| `QUERY_TIMEOUT` | 查询超时 | 504 |
| `EXPORT_QUOTA_EXCEEDED` | 导出并发/配额超限 | 429 |
| `EXPORT_NOT_FOUND` | 导出任务不存在或无权访问 | 404 |
| `CURSOR_EXPIRED` | 游标/PIT 已过期 | 410 |
| `INTERNAL_ERROR` | 未分类错误 | 500 |

---

## 5. 查询服务实现

建议 API 模块内部按职责拆分（具体 package 命名服从仓库规范）：

- `TrafficQueryController`：兼容路由与新路由。
- `TrafficQueryRequest`：统一 DTO 和校验。
- `TrafficQueryService`：查询编排。
- `QueryRouter`：根据过滤条件、时间跨度和数据新鲜度选 GaussDB/ES。
- `DimensionDictionaryService`：名称 contains → 编码集合。
- `PlateNormalizer`：三类流水共用的车牌规范化。
- `GaussTrafficRepository`：参数化 SQL。
- `EsTrafficRepository`：ES DSL、PIT、search_after。
- `TrafficPermissionService`：用户组织范围。
- `TrafficQueryAuditService`：查询审计和耗时记录。

### 5.1 路由伪代码

```java
validateTimeRange(request);
PermissionScope scope = permissionService.currentScope();
List<String> orgCodes = dictionaryService.resolveAndIntersect(
    request.getOrgname(), scope.allowedOrgCodes());

List<String> sectionCodes = dictionaryService.resolveSectionCodes(
    request.getSectionname());
List<String> roadCodes = dictionaryService.resolveRoadCodes(
    request.getRoadname());
List<String> gantryCodes = dictionaryService.resolveGantryCodes(
    request.getGantryname());
List<String> tollCodes = dictionaryService.resolveTollCodes(
    request.getTollname());

NormalizedPlate plate = plateNormalizer.normalize(request.getPlatenumber());

if (isExactPlate(plate) && request.durationDays() <= 7
        && request.getCursor() == null) {
    return gaussRepository.search(...);
}
if (requiresFuzzyPlate(plate) || request.durationDays() > 31
        || request.hasDimensionFilters()) {
    return esRepository.search(...);
}
return gaussRepository.search(...);
```

这是路由逻辑示意；`hasDimensionFilters` 不意味着所有维度过滤都必须走 ES，最终路由应由压测和业务过滤选择决定。权限过滤必须始终加入两个引擎的查询条件。

### 5.2 名称模糊解析

- 从 Redis 获取码表快照；缓存未命中回源 DB。
- 对用户输入做 contains 匹配，返回编码集合。
- 编码集合与用户权限集合求交集。
- 结果为空时直接返回空结果，不发起事实表扫描。
- 编码数量过大（例如 >500，阈值可配置）时拒绝或提示缩小条件，避免 ES terms 过大。
- 缓存失效采用 DB 提交后失效 + 事件广播 + TTL 兜底。
- 码表名称变更不能导致历史事实数据不可检索；建议事实行保存编码，展示名称按字典/历史快照策略呈现。

### 5.3 ES 车牌查询

- 精确完整车牌：`term` 查询 `plate_norm`。
- 部分车牌：查询 `plate_norm.ngram`，应用层对页内结果做 contains 复核。
- 不允许对 `plate_raw` 做 wildcard 主查询。
- 收费流水颜色条件为独立 term filter；不输入颜色时不附加颜色条件。
- `_0` 是合法颜色枚举码；颜色名由 `dict_plate_color` 解析。

### 5.4 轨迹查询

- 车牌统一查 `envehicleid`。
- 列表 ES 文档只含轨迹摘要，不返回 `trailpoints`。
- 详情根据 `cid`（必要时联合 `extime`）回 GaussDB。
- 对 `trailpoints` 的 `UNNEST` 不得在通用列表请求中无条件执行；逃费分析应由独立批处理/特征表承接。

---

## 6. 数据同步与 ES 索引开发

### 6.1 事件来源

实现前确认 GaussDB 目标版本和部署形态是否支持可靠 CDC：
- 支持：CDC → Kafka `search-sync` → ES Consumer。
- 不支持：业务事务内写 Outbox，Relay 发布 `search-sync`。

不得采用没有补偿机制的应用层双写。

### 6.2 ES 文档 ID

- 抓拍：稳定业务主键（如 `big_id`，需核验全局唯一性）。
- 收费：稳定业务主键（需核验）。
- 轨迹：`cid`；若数据库唯一性实际为 `(cid, extime)`，ES `_id` 必须组合二者，避免覆盖不同轨迹。
- `_id` 建议带业务前缀，避免跨类型冲突。

### 6.3 月索引生命周期

- 月初创建当月索引和 mapping。
- 写别名 `*-write` 指向当月。
- 读别名 `*-read` 指向保留期内所有索引。
- 月末验证文档数后封存索引。
- 热/温/冷生命周期按实际 ES 版本/license 配置；不要使用未购买或未验证的 searchable snapshot 功能。
- 过期数据先核对 GaussDB 归档和合规保留政策，再删除 ES 索引。

### 6.4 Mapping 验收

- `dynamic=strict`。
- 业务时间 `date`。
- 组织/路段/路线/门架/收费站编码 `keyword` + doc_values。
- 名称字段仅展示，不建立全文倒排。
- `plate_norm` keyword + ngram。
- `trailpoints`、图片原始内容/路径、收费非必要宽字段不进入 ES。
- 对新增字段执行 mapping 变更评审，禁止任意动态字段写入。

### 6.5 Consumer 可靠性

- Bulk 500–1,000 条或 5–10MB。
- 对每条 bulk item 检查结果。
- 可重试错误指数退避；超限 DLQ。
- offset 仅在成功或 DLQ 持久化后提交。
- 监控 lag、bulk failure、DLQ、重试次数、ES refresh 延迟。
- 提供按时间桶和主键范围重放工具。

---

## 7. GaussDB 迁移开发

### 7.1 DDL 迁移前置核验

必须导出生产 `jl_data01` 三表：
- 完整 DDL、列类型、默认值、NULL 比例；
- 主键/唯一约束；
- 数据量、最小/最大业务时间；
- 现有索引、分区状态；
- 重复主键和跨分区重复键；
- 实际 schema 与 `carmonitdb` 历史副本差异。

### 7.2 分区迁移

按各自时间字段做月 RANGE 分区。由于已有大表改分区可能需要重写数据，迁移应采用新表/影子表方案：
1. 建分区父表和未来分区。
2. 按月份分批回灌。
3. 对每月行数、主键、关键字段校验。
4. 增量同步迁移期间的新写入。
5. 短暂停写/追平增量。
6. 原子切换视图/表名或应用路由。
7. 保留旧表只读回滚窗口。

不得在未测量锁时间、磁盘临时空间和回滚方案前直接对生产 8 亿级表执行大规模 ALTER/重建。

### 7.3 索引

- 时间 + 主键复合索引。
- 车牌精确索引；必要时热分区使用车牌 + 时间复合索引。
- 组织编码 + 时间索引按实际选择率验证。
- 不在 GaussDB 为 5 个维度名称字段建立全量 GIN trigram 主索引。
- 每个索引必须用代表性 SQL、`EXPLAIN ANALYZE` 和写入压测证明收益。

---

## 8. 导出服务

### 8.1 API

建议接口：
- `POST /api/v2/traffic/exports`：创建任务。
- `GET /api/v2/traffic/exports/{taskId}`：任务状态。
- `POST /api/v2/traffic/exports/{taskId}/cancel`：取消。
- `GET /api/v2/traffic/exports/{taskId}/download`：校验权限后生成短时下载地址。

若仓库已有导出任务框架，复用其任务状态机、对象存储和审计机制，不另造平行体系。

### 8.2 请求体

```json
{
  "dataType": "SNAPSHOT",
  "query": {
    "startTime": "2026-01-01T00:00:00+08:00",
    "endTime": "2026-02-01T00:00:00+08:00",
    "platenumber": "赣B21E85"
  },
  "exportMode": "DISPLAY_FIELDS",
  "format": "CSV",
  "columns": ["businessTime", "plate", "roadName", "gantryName"]
}
```

- `DISPLAY_FIELDS`：仅允许白名单展示列，ES PIT 导出。
- `ALL_FIELDS`：完整字段，GaussDB 游标导出。
- `TRAIL_DETAIL`：轨迹点全量，GaussDB 异步导出。
- 列表导出字段必须由服务端白名单校验，不能拼接任意 SQL 列名。

### 8.3 任务状态

`PENDING → VALIDATING → RUNNING → UPLOADING → SUCCEEDED`

终态：`FAILED`、`CANCELLED`、`EXPIRED`。

- 任务与用户绑定；查询状态和下载都重新校验权限。
- 对用户、角色、表类型分别设置并发/速率限制。
- 文件写对象存储，Redis 只缓存状态。
- 任务记录持久化数据库；进度可写 Redis。
- 支持分片文件、manifest、校验和、断点续传。
- 下载链接短时有效；文件按 TTL 自动清理。
- 在线查询劣化或 GaussDB CPU/IO 超阈值时自动暂停/降速全字段导出。

---

## 9. Backend 开发规格

### 9.1 配置

在现有 `vehicleMonitor.baseUrl` 基础上补充：
- connect timeout；
- read timeout；
- connection pool；
- API 鉴权传递；
- traceId 透传；
- 失败重试策略（只对幂等查询重试，导出创建需幂等键）；
- 健康检查和熔断配置。

不得在 Backend 增加数据库或 ES 配置。

### 9.2 页面/交互

三类流水查询页面统一条件：
- 开始时间、结束时间；
- 车牌号；
- 管理中心；
- 路段；
- 路线；
- 门架；
- 收费站。

按数据类型显示适用字段；不适用的字段应禁用并说明，而不是静默忽略。

列表：
- 显示当前查询时间范围。
- 显示总数语义（精确、封顶、未计算）。
- 深分页通过 cursor 翻页；不要自行构造 offset。
- 轨迹列表不展示全部 `trailpoints`；点击详情再请求 API。
- 收费车牌显示车牌核心和颜色名称，原始值可在详情审计区查看。

导出：
- 用户选择展示字段或全字段模式。
- 提交后展示任务 ID、状态、进度和失败原因。
- 页面轮询任务状态时使用退避，避免高频请求。
- 只有 SUCCEEDED 才显示下载入口。

### 9.3 大屏

- 固定统计接口读取预聚合 API，不再每次直查明细表。
- `topTen` / `carWarning` 走 ES 或专用预聚合。
- `carLocation` 不允许每次全量读取 Redis 列表后 JVM O(N) 过滤。
- 高频轮询缓存 30–60 秒。
- Backend 不把 Redis key 或 ES index 暴露给浏览器。

---

## 10. 安全、权限、审计

- API 从认证上下文取得用户和组织范围。
- Backend 传递登录 token/内部服务身份，不能传入可伪造的 `orgcode` 权限。
- 用户输入只作为业务过滤条件；权限条件由 API 强制追加。
- SQL 参数绑定；ES 字段名、排序字段、索引别名均由服务端白名单决定。
- 查询审计至少记录：用户、组织范围、表类型、时间范围、过滤条件摘要、耗时、结果数语义、查询引擎、traceId。
- 导出审计记录：任务创建、字段模式、文件大小、下载用户、下载时间。
- 原始车牌、收费信息按角色控制展示和导出；日志避免打印完整敏感数据。

---

## 11. 可观测性

必须新增或统一以下指标：

### API
- `traffic_query_requests_total{type,engine,result}`
- `traffic_query_duration_seconds{type,engine}`
- `traffic_query_timeout_total`
- `traffic_query_rejected_total{reason}`
- `traffic_permission_filter_count`

### ES 同步
- `search_sync_lag_seconds`
- `search_sync_consumer_lag`
- `search_sync_bulk_failures_total`
- `search_sync_dlq_total`
- `search_sync_replay_total`
- `search_reconcile_diff_ratio`

### 导出
- `traffic_export_active`
- `traffic_export_queue_wait_seconds`
- `traffic_export_rows_total`
- `traffic_export_bytes_total`
- `traffic_export_failures_total`
- `traffic_export_paused_total`

### 数据库/缓存
- GaussDB CPU、IO、活动连接、慢 SQL、分区大小。
- Redis hit ratio、memory、eviction、slowlog、大 key。
- ES query latency、heap、GC、disk、shard、refresh、bulk queue。

---

## 12. 测试计划

### 12.1 单元测试

- 车牌规范化：全角/半角、大小写、新能源、收费 `_0`、无后缀、未知码、脏格式。
- 名称码表 contains、空结果、权限交集、超大编码集合。
- 时间半开区间、时区、闰日、365 天边界。
- 查询路由规则和 ES 故障拒绝策略。
- 游标签名、过期和权限绑定。
- 导出任务状态机和取消。

### 12.2 集成测试

- GaussDB 月分区裁剪和跨月查询。
- ES mapping、ngram、term、search_after、PIT close。
- CDC/Outbox 至 Kafka 至 ES 的 INSERT/UPDATE/DELETE。
- Bulk 部分失败、重试、DLQ 和重放。
- Redis 缓存失效、节点重启、跨服务 JSON 兼容。
- Backend → API 的鉴权、超时、traceId、错误码映射。
- 导出对象存储上传、签名 URL、TTL 清理。

### 12.3 性能测试

使用真实脱敏数据或保留真实分布的合成数据：
- 每表 1 年约 2.555 亿行；至少构建足以验证分区/索引/ES 设计的代表性规模。
- 20 QPS 列表、10 QPS 统计作为基线场景。
- 车牌精确、2 字/3 字/完整片段模糊。
- 5 个维度名称模糊及多维组合。
- 1 天、7 天、31 天、365 天查询。
- 同时运行展示导出、全字段导出和在线查询。
- ES 故障、Kafka 堆积、Redis 故障、GaussDB 慢查询时验证隔离和降级。

---

## 13. 开发任务拆分与顺序

### P0：事实核验与架构冻结
1. 导出生产三表 DDL、索引、主键、分区、数据量。
2. 确认 IoTDA 实际 Kafka topic、消息体、分区键和 schema。
3. 确认 GaussDB 版本与 CDC 支持。
4. 确认三表主键全局唯一性、更新/删除语义。
5. 确认组织权限来源、字典表和收费颜色码表。
6. 冻结查询 DTO、响应兼容策略和错误码。

### P1：API 查询底座
1. 统一 DTO、参数校验、时间语义。
2. 统一权限服务和维度码表服务。
3. 统一车牌规范化。
4. 建立 GaussDB 分区表影子迁移与索引。
5. 建立 ES 月索引模板、别名和查询 repository。
6. 实现查询路由、审计、限流和故障降级。

### P2：数据同步
1. 上线 CDC 或 Outbox。
2. 上线 `search-sync` Consumer、Bulk、DLQ。
3. 历史回灌、增量追平、别名切换。
4. 分钟对账、小时补偿和全量重建工具。

### P3：Backend 查询体验
1. 三类页面统一筛选条件。
2. 游标分页、总数语义和详情入口。
3. 适配旧 API，灰度切换。
4. 大屏固定指标改为预聚合 API。

### P4：导出
1. 导出任务持久化和状态机。
2. ES PIT 展示字段导出。
3. GaussDB 游标全字段导出。
4. 对象存储、限流、审批、下载鉴权和清理。

### P5：压测与生产灰度
1. 真实数据回放/压测。
2. Shadow Query 对比。
3. 小范围用户灰度。
4. 观察完整业务周期。
5. 扩大流量并保留回滚路径。

---

## 14. 验收标准（Definition of Done）

- [ ] 三个现有接口兼容，Backend 无需直连数据库。
- [ ] 时间范围 365 天限制、半开区间、时区正确。
- [ ] 六个通用字段语义明确，五个名称维度通过码表解析。
- [ ] 车牌任意位置包含检索正确；收费 `_0` 颜色解析正确。
- [ ] 轨迹检索只用 `envehicleid`；详情从 GaussDB 读取轨迹点。
- [ ] 用户组织权限在 GaussDB 和 ES 两条路径均强制下推。
- [ ] ES 故障不触发 GaussDB 全表模糊查询。
- [ ] ES 同步可重放、可对账、可重建，DELETE 语义完整。
- [ ] 深分页 PIT + `search_after`，稳定排序。
- [ ] 展示字段/全字段导出双路径，异步、限流、可取消、可审计。
- [ ] 大屏固定统计不再直接全表聚合。
- [ ] 压测达到约定 SLO，故障演练和回滚演练通过。
