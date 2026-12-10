# B · Spec/接口迁移独立审核报告（Round 1）

> 环境重置后重建（等价版）。保留 2026-12-10 前 Round 1 的结论、统计口径与 P0 判断；未改动源码。

- 角色：独立会话 B（Spec/接口迁移对抗审核）
- 输入：`03-digital-brain-portal接口迁移Spec.md`、`02-统一事件模型与湖仓数据契约.md`、`05-ADR与待决事项.md`、三仓代码、`EP`（Portal 452 端点）
- 方法：只对可复核文件:行下结论；未连生产、未压测。缩写：`S02/S03/S04`=Spec 02/03/04；`API/`=`/workspace/audit/repos/car-monit-api`；`BE/`=`/workspace/audit/repos/car-monit-backend`；`PT/`=`/workspace`。

## 1. 审核结论

- **设计方向：保留。** Portal 展示/Backend 管理/API 在线/湖仓历史的分层成立；在线 ES/Redis 作投影、Gold 作指标读模型的定位正确。
- **v0.1 不能进入 M1/M3：** 端点覆盖、新 API 契约、用户级鉴权、字段映射、指标字典、迁移开关均不足以直接开发。
- **生产实施：REJECT；设计基线：CONDITIONAL。** 最主要的硬伤是“现有归档不能当 Bronze”和“452 端点没有处置矩阵”，两者都不是文案问题。

## 2. 端点覆盖统计（452 条）

- `EP` 共 452 条、66 个 Controller 文件、64 个类名（`EP`/`counts.txt`）。
- 按 v0.1 §2.2/§5 的 10+12 行（`03:41-56,164-179`）与模块规则可推断约 **150 条**有处置；约 **301 条（67%）无结论**，另 1 条边界不计。
- 大屏 180 条中约 **111 条**无结论；`DATA_METRIC/DATA_DETAIL` 类必须逐条，配置/健康可批量。
- 缺口 Top 10：
  1. `MaintainCloudController` 39 条（养护）；
  2. `DispatchController` 23 + `DispatchNewController` 24（调度/救援）；
  3. `SsoController` 9（认证，涉及 §5 身份桥）；
  4. `TbTrainController` 9（TB 训练/算法）；
  5. `AlarmController` 9（预警，属 Backend 本地业务域）；
  6. `TunnelController` 12（隧道/机电）；
  7. `GeneratorController`（应急电源）9，跨两个模块；
  8. `AssetCloudController` 7 + `InControlController` 7（资产/管控）；
  9. `MobileController`/移动端一组（约 10+，含 GPS/执法）；
  10. `PortalConfig`/`PageConfig`/`Menu`/`Group` 一组（门户配置，约 10+）。
- 结论：覆盖率不能按“10+12 行”估算为完成；v0.2 必须用脚本生成 452 行矩阵，门禁是 **100% 有处置码，不是 100% 迁移**。

## 3. 新 `/api/v1/portal/metrics/*` 契约问题

| 问题 | 证据 | 影响 |
|---|---|---|
| 请求字段两套命名：`orgCodes` vs `organizationCodes` | `03:91,112,121,142` | 前后端/OpenAPI 无法唯一生成 |
| 无 `data` schema、错误码、分页、幂等、缓存键、降级字段 | `03:150-160,199-201,212` | 无法生成 client/golden；上线即契约返工 |
| 新鲜度矛盾：总述“60s”，Gold 又 5min/小时/日 | `04:105,108` | SLO 不可验收 |
| 10 个新端点无 OpenAPI 示例；旧 DTO 与新 DTO 双版本 | `BigScreenStatsV3Controller.java:36-88`；`TrafficApiClient.java:56-64,358-420` | 直接复用会破旧路由裸 JSON |
| Portal 无 API 客户端、无缓存/降级；外部调用 30s 超时 | `TrafficApiClient.java:358-420`；`04:128` | M1 无法端到端 |

建议：统一种子字段；错误体 `{requestId,code,message,retryable,details}`；列表 `{items,nextCursor,hasMore,limit}`；缓存键含 `env/tenant/domain/metricVersion/scopeHash/permVersion/grain/tz/cutoff/queryHash`；旧路由只加 Header 元数据、body 不变。

## 4. AuthN/AuthZ 落地问题

| 问题 | 证据 | 影响 |
|---|---|---|
| Portal UUM 不透明 token 只给单 org | `PT/.../SsoController.java:102`；`PermissionDto.java:19-32` | 无法表达多机构/全量 scope |
| 权限缓存按 token，不是按用户/permVersion | `PermissionServiceImpl.java:57,62,212` | BFF 无法稳定取全量 org |
| Backend 调 API 只发 `X-Internal-Token`，丢用户身份 | `TrafficApiHttpClient.java:47-79` | 无法审计/越权追责 |
| `/base/**` 无鉴权，拦截器只拦 `/api/v3/**`、`/api/v1/large/export/**` | `InternalEndpointGuardConfig.java:59` | 内网可达即可匿名读全量 |
| 新 `/portal/**`、`/api/v1/large/sync/**` 未在保护列表 | `InternalEndpointGuardConfig.java:59`；`LargeScaleQueryController.java:507-550` | 新接口默认开放 |

结论：三套身份（UUM 不透明 token、RuoYi JWT、内部 token）互不通；必须做 BFF→JWT→API JWKS、claims `sub/tenantId/orgScopes/sectionScopes/roles/permVersion`、`orgScopes=[]` 拒绝、Backend on-behalf-of。

## 5. 字段映射问题

| 问题 | 证据 | 结论 |
|---|---|---|
| FeeStationEnter/Exit 的 `sourceKey/pointUuid` 被 Spec 写成 `big_id` | `EnvelopeParser.java:267-296`；`02:163-164` | 实际是 `id/passid`，必须改 |
| `eventId` 结构 `IOTDA:{stateType.code()}:{sourceKey}` 与 Spec 同构，但 `sourceSystem` 字面 `IOTDA` vs 注册 `HUAWEI_IOTDA` | `EnvelopeParser.java:153`；`02:27,49` | 结构对齐、来源系统字面/可配置性未对齐（P2） |
| `sourceVersion` 无来源，UPDATE 仅标记不落 Bronze | `EnvelopeParser.java:111-115,169-173` | 必须逐源登记 `updateSupported`，不得假设 |
| DELETE 被解析器拒绝，归档 sink 在其后 | `EnvelopeParser.java:111-115`；`TrailPipelineJob.java:106-135` | 现有归档无墓碑 |
| `plateKey` 在线是规范化车牌，Spec v1 把它写成 HMAC | `PlateNormalizer.java:69`；`Hashing.java:82-85` | 在线键不能换；湖仓另建 `plateToken` |
| `cid` 依赖首事件 pointUuid、无唯一约束、无 version | `TrailAggregateFunction.java:225-233`；`03-indexes.sql:91-94` | 湖仓不能镜像 cid；需 trajectoryId/version |
| `trailtype` 是轨迹级派生值，被当事件字段 | `TrailMeta.java:37,94-105`；`TrailFittingRow.java:39` | 旧字段保留，新 `completionStatus/routeScope` 单列 |
| `archive event_id` 主键+`ON CONFLICT DO NOTHING` | `02-trail-tables.sql:77-91`；`RawOdsJdbcSink.java:127-130` | UPDATE 丢修订，不能当 Bronze |

## 6. 指标字典与双跑

- S02 只有 9 个 Gold 主题（`02:224-234`），S03 只有 10 个端点（`03:89-100`）；按页面数字估计约 160 个指标语义端点，覆盖关系未建立。
- 旧口径硬编码/分母陷阱：服务区 `31.04/1.84/3.06`（`ServiceCloudServiceImpl.java:70-72`）；收费站拥堵率分母 288（`BigScreenController.java:869`）；收费亿元/万元换算（`TollCloudServiceImpl.java:61-63`）；客货比 `×0.01×0.0001`（`TollCloudController.java:72,78`）。
- 全文无一条数值验收阈值（`03:229,236`；`04:190`）；双跑无法执行。
- 建议：每个展示数字一个 `metricId`；登记旧公式/单位/分子分母/去重/时区/近似/阈值/Owner/version；精确计数 0 差异、金额 0 分、比例≤0.01pp、Top-N 99%；固定 1h/1d/7d/31d/365d 样本；服务区硬编码须业务签字。

## 7. 迁移 M0–M5/开关/回滚

| 问题 | 证据 | 结论 |
|---|---|---|
| M0–M5 只有责任表，无开关注册名/默认值/Owner/回滚命令 | `03:220-227` | 无法生产操作 |
| 无 DDL/双写/回滚/退出条件；旧 Redis 生产者未知 | `04:250,289`；`05:147-155` | M5 无法判定 |
| Backend 已有 `FeatureSwitchService`/灰度，但只覆盖大屏 | `BE/.../FeatureSwitchService.java:36-145`；`BigScreenStatsService.java:183` | 可复用，但不能直接覆盖 Portal/API |
| API 27 个 `@Scheduled` 无调度锁，却计划多实例 | `grep -c @Scheduled`=27；`04:25` | 多实例重复同步/重算 |
| ES 默认 legacy、sync/reconcile 关闭 | `application.yml:323,351,365` | 不能宣称 ES 主路径 |
| 现有归档与在线 ODS 同事务 | `RawOdsJdbcSink.java:238-241,340-352` | 归档失败会回滚在线 |

建议：M0 先交 As-Is 所有权矩阵与 452 矩阵；M1 OpenAPI+鉴权；M2 shadow；M3 灰度；M4 主读；M5 才清退；每阶段有量化退出与回滚演练。

## 8. 必须关闭的阻断项（Round 1 版）

1. **B-P0-01 覆盖**：452 行无 100% 处置码，约 301 条无结论。
2. **B-P0-02 鉴权**：`/base/**`、`/large/sync/*`、`/portal/**` 未保护，三套身份不通。
3. **B-P0-03 契约**：新 metrics API 无 schema/分页/错误体/幂等/缓存键/新鲜度。
4. **B-P0-04 字段/归档**：FeeStation `id/passid` 错误；eventId 来源系统字面不一致；`plateKey`/`cid` 不能换；现有归档不保真。
5. **B-P0-05 指标**：无字典/阈值/样本，服务区硬编码未决策。
6. **B-P0-06 迁移**：M0–M5 无开关/灰度/回滚/退出；ES legacy；调度无锁。

## 9. 对 v0.2 的具体修改建议

1. **端点矩阵**：452 行 CSV；`disposition/target/phase/owner/switch/contractTest/rollback`；100% 有码；数据端点逐条，配置/健康批量。
2. **OpenAPI**：10 端点 3.1；`Error/Page/Meta`；示例与 contract test；旧 `/bigscreen/stats/*` 冻结。
3. **Auth**：UUM 全量 org 契约；BFF RS256 JWT；API JWKS；claims/org 求交；`orgScopes=[]` 拒绝；5 类越权测试。
4. **字段**：8 源映射表（含 Enter/Exit `id/passid`）；`sourceVersion/operation/payloadHash`；`businessDate/sourceTimeZone`；`direction` 双字段；在线 plateKey/cid 不变，湖仓 plateToken 双键；`trailtype` 与 `completionStatus/routeScope` 分列。
5. **归档**：现有 `ods_raw_event_archive` 仅排查；Bronze append-only 复合键、DELETE tombstone、异步写、分区/保留/PII；Kafka↔Bronze 对账。
6. **指标**：Metric Registry + 首域阈值 + 固定样本；页面数字清单；服务区硬编码 `BLOCKED_BUSINESS`。
7. **迁移**：开关注册表（复用 `FeatureSwitchService`）；M0–M5 退出；M5 旧 Redis/legacy SQL 量化；导出持久化/审批；调度 leader/fencing。

## 10. 结论

v0.1 的架构分层值得保留，但 **Spec 不是“补几行”就能开发**：端点覆盖、契约、鉴权、字段、指标、迁移六类都必须给出可执行产物。Round 2 的三方共识应围绕“先数据所有权/归档与鉴权，后 Portal 覆盖/指标”排序，避免把湖仓 POC 当作 Portal M1 前置。
