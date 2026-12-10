# 数字大脑 Portal 接口迁移与数据契约 Spec v0.2

> 环境重置后重建（等价版）。保留 Round 3 初稿的章节结构与结论；后续 B1–B8/R3 修订见 `spec-v0.2.1.md`、`spec-v0.2.2.md`。

- 版本：v0.2（Round 3 草案）
- 范围：Portal/Backend/API 接口迁移；湖仓只定义契约边界
- 路径缩写：`API/`=`/workspace/audit/repos/car-monit-api`；`BE/`=`/workspace/audit/repos/car-monit-backend`；`PT/`=`/workspace`；`02/03/04/05`=Spec v0.1 文档。

## 0. 本版定位

v0.2 不重写 v0.1 全文，只把 C-P0-1..8 落成初步契约、验收和关闭映射。本版仍不宣称任何 P0 已关闭。

## 1. 范围与边界

- Portal 门户/大屏/视频/业务管理；Backend 管理端/权限/业务编排/API 消费；API 在线流水/轨迹/GaussDB/ES/Redis/查询导出；湖仓 Kafka 原始归档/Bronze/Silver/Gold/历史重算。
- “API 唯一入口”仅指车辆事实数据；Backend 本地业务域（逃费/稽核/收入/预警）不经过 API。
- `01:145-155` 是目标边界，不是现状合规。

## 2. 端点覆盖（C-P0-5）

- `EP` 452 条、66 个 Controller、64 个类名；v0.1 §2.2/§5 只有 10+12 行（`03:41-56,164-179`）。
- 按可推断口径约 150 条可映射、301 条无处置；大屏 180 条中 111 条无结论。
- 缺口：`MaintainCloud 39`、`Dispatch/DispatchNew 47`、`AssetCloud/InControl 14`、养护/移动/门户配置/SSO 必须显式处置。

处置码：`MIGRATE/ADAPT/KEEP/DEPRECATE/OUT_OF_SCOPE`；矩阵列 `controller|method|path|category|riskClass|currentSource|disposition|target|phase|owner|switch|contractTest|rollback`。门禁：100% 有处置码，不是 100% 迁移。

## 3. Portal Metrics API（C-P0-5b）

- 10 端点：`/api/v1/portal/metrics/highway/overview`、`traffic/flow`、`traffic/rank`、`toll/summary`、`boundary/summary`、`service-area/summary`、`traffic/incidents`、`equipment/availability`、`events/search`、`vehicles/trajectory`。
- 查询 `POST` 安全可重试；导出 `Idempotency-Key`；时间 RFC3339 UTC；`orgCodes` 只筛选，与 claims 求交。
- 错误体 `{requestId,code,message,retryable,details}`；错误码 400/401/403/404/409/422/429/503/504/500。
- 列表 `{items,nextCursor,hasMore,limit}`；分页默认 50、事件 500、轨迹 1000；游标不透明。
- 缓存键初稿：`dbp:{env}:{domain}:{metricVersion}:{scopeHash}:{permVersion}:{grain}:{timezone}:{from}:{to}:{cutoff}:{queryHash}`；`scopeHash=SHA256(sorted(org+section+road+facility))`；`queryHash` 不含 cursor/limit。
- 新鲜度：`freshnessTier/dataCutoff/isPartial/stale`；REALTIME≤60s、FIVE_MIN≤6min、HOURLY≤70min、DAILY≤26h。
- 旧 `/api/v1/bigscreen/stats/*` 裸 JSON 冻结：body 不变，元数据只走 `X-Request-Id/X-Data-Source/X-Data-As-Of/X-Data-Age-Ms/X-Degrade/X-Cache`（`BigScreenStatsV3Controller.java:36-88`；`TrafficApiClient.java:56-64,358-420`）。

OpenAPI 3.1 骨架：10 path；`MetricsQuery` 含 `startTime/endTime/grain/orgCodes/roadCodes/sectionCodes/facilityCodes/filters/page`；`VehicleRef` 初稿 `scheme=LEGACY_PLATE,value`；响应带 `Meta`/`ErrorBody`。

## 4. Auth（C-P0-1）

- 三套身份互不通：Portal UUM 不透明 token（`PT/.../SsoController.java:102`）、Backend RuoYi JWT、API `X-Internal-Token`（`API/.../InternalEndpointGuardConfig.java:59`）。
- Portal 权限缓存 `userSelect-<token>`（`PT/.../PermissionServiceImpl.java:57,62,212`），`PermissionDto` 只有单 org（`PT/.../PermissionDto.java:19-32`）。
- 目标：UUM→BFF RS256 JWT→API JWKS；claims `sub/tenantId/orgScopes/sectionScopes/roles/permVersion/aud/iss/exp/jti`；`orgScopes=[]` 403；`orgCodes` 与 claims 求交；Backend on-behalf-of。
- 保护 `/api/v1/portal/**`、`/base/**`、`/api/v1/large/sync/**`、导出路径；`X-Internal-Token` 不得用于用户导出。
- 测试：跨机构、空 scope、伪造/过期/错 aud/iss、权限缓存、UUM/JWKS down、代理回环。

## 5. 字段映射（C-P0-4）

| 来源 | 业务时间 | 车牌 | sourceKey | pointUuid | 方向 |
|---|---|---|---|---|---|
| BorderWeighingCapture | checkTime | plateNo | datauuid,big_id | datauuid,big_id | 道路/未知 |
| GantryCapture | snapshottime | platenumber | big_id,datauuid | datauuid,big_id | 道路/未知 |
| ProvCapture | headcapturetime | platenumber | big_id,guid,datauuid | guid,datauuid,big_id | 道路/未知 |
| ServiceAreaCapture | crosstime | plateno | datauuid,big_id | datauuid,big_id | 进出 |
| StationCapture | snapshottime | platenumber | big_id,datauuid | datauuid,big_id | maindirection/cardirectioncode |
| FeeRecord | transtime | vehicleplate | big_id,datauuid | big_id,tradeid,passid | 交易 |
| FeeStationEnter | entime | identifyvehicleid | **id,passid** | **id,passid** | ENTRY |
| FeeStationExit | extime | envehicleid | **id,passid** | **id,passid** | EXIT |

事实：Enter/Exit `sourceKey/pointUuid=id/passid`（`EnvelopeParser.java:267-296`）；v0.1 `02:163-164` 错写 big_id。`eventId=IOTDA:{stateType.code()}:{sourceKey}`（`:153`）；`sourceSystem` 注册 `HUAWEI_IOTDA`；`eventTime` 无时区按 Asia/Shanghai（`TimeSupport.java:20-23`）；`operationType` 仅 INSERT/UPDATE/DELETE；DELETE 被拒（`:111-115`）；`plateGroupKey` 在线不变（`PlateNormalizer.java:69`）；`cid=md5(plateKey|firstPointUuid)`（`Hashing.java:82-85`），进入 ES `_id`/Redis/轨迹去重；湖仓 `plateToken` 独立；`trailtype` 保留，新增 `completionStatus/routeScope`。

## 6. 归档/Bronze（C-P0-2）

- Kafka 168h/24h（`docker-compose.full.yml:72`；`upgrade-stack.sh:99`）。
- `ods_raw_event_archive` 为 `event_id` 主键+DO NOTHING（`RawOdsJdbcSink.java:127-130`），DELETE 被解析器拒（`EnvelopeParser.java:111-115`），与 ODS 同事务（`:238-241,340-352`），无版本/hash、明文车牌（`:81-82`），不能直接作 Bronze。
- 初稿：允许一次性 `archive_fidelity=PARTIAL` 回填（后 B1 改为禁止）。
- 目标 Bronze：append-only、复合键、DELETE tombstone、UPDATE 保留、日分区、PII 加密、异步入湖、Kafka/DB 旁路对账。

## 7. Metric Registry（C-P0-6）

Registry 列：`metricId/中文名/endpoint/旧实现/旧公式/单位/分子/分母/去重/时区/近似/阈值/Owner/version/status`。

示例：`toll.fee_profile.cur_month_income`（`TollCloudServiceImpl.java:60-63`，亿元）、`cur_month_ratio`（`:65-72`）、`toll.car_truck_flow`（`TollCloudController.java:72,78`，×0.01×0.0001）、`bigscreen.toll.yd_percentage`（`BigScreenController.java:856-874`，分母 288）、服务区 31.04/1.84/3.06（`ServiceCloudServiceImpl.java:70-72`，`BLOCKED_BUSINESS`）、`boundary.cross_province_flow`（HLL≤1%）、`equipment.online_rate`、`incident.count`。

双跑阈值：精确 0；金额 0 分；比例≤0.01pp；Top-N 99%；key 覆盖 100%；窗口 1h/1d/7d/31d/365d；每 metric 3 组 fixture；页面清单 `metric-page-inventory.csv`。

## 8. 迁移/开关（C-P0-8）

- 复用 `FeatureSwitchService`/`GraySwitchProperties`/`ops-runbook-v3.md:27-52`。
- 开关：`stats-api-first` true；`export-approval` false；`traffic.query.engine=legacy`；`stats-enabled=false`；`sync/reconcile=false`；新 `portal.metrics.*=off`。
- M0–M5：M0 矩阵/所有权；M1 OpenAPI+鉴权；M2 shadow 7 天；M3 5/25/50/100% 灰度；M4 主读 30 天+月结；M5 30 天 `LEGACY_DB=0`、旧 Redis/外部调用=0、消费者=0；仅车辆域，`M5-B` 单列。
- 调度 27 个 `@Scheduled`；初稿“DB/Redis 锁二选一”（后统一 DB）。
- 导出：Backend 审批代理；本版只 `approvalId`，无 `approvalToken`；`export_task` 字段列出；对象存储/签名 URL/审计。
- ES 基线 `legacy/sync=false/reconcile=false/auto-bootstrap=false/attach-ilm=false`；五步 bootstrap/backfill/activate/verify/rollback；`REBUILD` 版本域与 payloadHash 对账。

## 9. MVE 与 P0 映射

MVE-1 归档修订；MVE-2 归档不阻塞在线；MVE-3 ES 重建；MVE-4 CDC 丢槽；MVE-5 端点鉴权；MVE-6 导出泄露；MVE-7 状态丢失重复轨迹；MVE-8 内容漂移；MVE-9 保留耗尽；MVE-10 车辆路径。

C-P0-1 §4；C-P0-2 §6；C-P0-3 §1；C-P0-4 §5；C-P0-5 §2/§3；C-P0-6 §7；C-P0-7 §8；C-P0-8 §8。

## 10. 仍待决

Portal 生产基线/Redis 生产者；UUM 接口；KMS/JWKS；GaussDB CDC；Iceberg/Catalog；保留/PII；`dws_*`；服务区硬编码；页面/fixture；RTO/RPO。
