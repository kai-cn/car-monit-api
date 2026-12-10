# 数字大脑 Portal 接口迁移与数据契约 Spec v0.2.1

> 环境重置后重建（等价版）。保留 Round 3 对 C B1–B8 的修订结论；v0.2.1 是 R3-1～R3-6 之前的快照，后续差异由 `spec-v0.2.2.md` 承接。

- 版本：v0.2.1（对 B1–B8 的修订稿，C 复核为 Spec REJECT）
- 路径缩写：`API/`=`/workspace/audit/repos/car-monit-api`；`BE/`=`/workspace/audit/repos/car-monit-backend`；`PT/`=`/workspace`；`02/03/04/05`=Spec v0.1 文档。

## 0. 本版定位

v0.2.1 不重写 v0.1，逐条回应 B1–B8，并把 C-P0-1..8 中可契约化的部分落成契约、验收与关闭映射；仍不宣称任何 P0 已关闭。C 随后指出 R3-1～R3-6，v0.2.2 再修订。

### 0.1 对 B1–B8 的回应

| ID | 判定 | 修订 |
|---|---|---|
| B1 归档回填 | 接受（禁止） | `ods_raw_event_archive` 仅在线排查，禁止作 Bronze 回填；删除 `archive_fidelity`；架构 §4 L2 的“DB 批量导入”须删除 |
| B2 token 查询 | 接受（删除） | 在线用 legacy `vehicleRef`；token 仅湖仓输出/响应？v0.2.1 定为“仅湖仓输出”，不在线返回；删除 HMAC path |
| B3 Auth | 接受 | UUM 全量 org 契约、JWKS、claims、`orgScopes=[]` 拒绝、5 类测试 |
| B4 导出 | 接受 | 用户 JWT+审批；`X-Internal-Token` 不得用于用户导出；Backend 审批代理唯一入口 |
| B5 `dws_*` | 接受 | 车辆指标域与 Backend 本地业务域分离；M5 仅车辆域 |
| B6 调度 | 部分接受 | 任务清单/Owner/2 副本/杀 leader；本版仍写“DB 锁或 Redis 锁”，R3-5 后废弃 |
| B7 Bronze 键 | 接受 | `ingest_id/dedupe_key`、空版本、`payloadHash`、duplicate 计数 |
| B8 ES 门禁 | 接受 | bootstrap/backfill/activate/verify/rollback、版本域、失败回退 |

## 1. 范围与边界

Portal 门户/大屏/视频/业务管理；Backend 管理端/权限/业务编排/本地业务库；API 在线流水/轨迹/GaussDB/ES/Redis/查询导出；湖仓 Kafka 原始归档/Bronze/Silver/Gold/历史重算。

**API 唯一入口仅指车辆事实数据**；Backend 本地逃费/稽核/收入/预警不经过 API。`01:145-155` 是目标边界，非现状合规。

### 1.1 As-Is 所有权（C-P0-3）

- Backend 第二数据面：`SnapshotFlowKafkaConsumerV2` 消费 Kafka、写 MySQL 月分表/降级 ODS 表、写独立 ES（`BE/ruoyi-system/.../SnapshotFlowKafkaConsumerV2.java:43,88-91,225-251`；`BE/ruoyi-admin/.../application.yml:310-359`）。
- Backend `PartitionMaintenanceTask` 用 PG 方言维护月分区（`BE/ruoyi-quartz/.../PartitionMaintenanceTask.java:34-48`）；API 用日分区（`02-trail-tables.sql:53-70`）；MySQL 下大概率失败（`application-druid.yml:10`）。
- Backend `BigScreenStatsService` 在 `orgCode` 非空或 api-first 关闭时直查本地 MySQL（`BE/.../BigScreenStatsService.java:73-116`）；`01:149` 与 `03:214` 必须改为本地只读、禁止 API 事实库。
- 软删 Mapper 无调用方、DDL 无 `del_flag`（`BE/.../ZdataTrailFittingMapper.xml:85-94`；`02-trail-tables.sql:18-39`），P1 死代码。

契约：矩阵列 `对象|类型|库|写入者|读取者|DDL维护者|分区/保留|Owner|证据|目标处置`；同一表/索引只允许一个写入者；Backend 新增写路径先冻结。

## 2. 端点矩阵（C-P0-5a）

`EP` 452 条、66 个 Controller、64 个类名。模板：
`controller|method|path|category|riskClass|currentSource|disposition|targetApiOrGold|phase|owner|switch|contractTest|rollback`。

- `riskClass=DATA_METRIC/DATA_DETAIL/CONFIG/AUTH/HEALTH`；`disposition=MIGRATE/ADAPT/KEEP/DEPRECATE/OUT_OF_SCOPE`。
- **100% 有处置码，不是 100% 迁移**；DATA_* 逐条；配置/健康/AUTH 可批量，但写理由/Owner。CI 空值=0。
- 已知：约 150 条可映射、301 条无结论；大屏 180 条中 111 条无结论；`MaintainCloud 39`、`Dispatch 47`、`AssetCloud/InControl 14`、养护/移动/SSO 必须显式处置。

## 3. API 契约（C-P0-5b）

- 路径 `/api/v1/portal/metrics/*`；旧 `/api/v1/bigscreen/stats/*` 冻结；查询 `POST` 安全可重试；导出用 `Idempotency-Key`。
- 10 端点：`highway/overview`、`traffic/flow`、`traffic/rank`、`toll/summary`、`boundary/summary`、`service-area/summary`、`traffic/incidents`、`equipment/availability`、`events/search`、`vehicles/trajectory`。
- 错误体 `{requestId,code,message,retryable,details}`；错误码 400/401/403/404/409/422/429/503/504/500。
- 列表 `{items,nextCursor,hasMore,limit}`；分页默认 50、事件 500、轨迹 1000；游标不透明，排序 `(eventTime,eventId)`。
- 缓存键（v0.2.1 原版，R3 后待统一）：
  `dbp:{env}:{tenant}:{domain}:{metricVersion}:{scopeHash}:{permVersion}:{grain}:{timezone}:{from}:{to}:{cutoff}:{queryHash}`
  `scopeHash=SHA256(sorted(orgCodes)+sorted(sectionCodes)+sorted(roadCodes)+sorted(facilityCodes))`；`queryHash` 不含 cursor/limit。
- 新鲜度：`freshnessTier/dataCutoff/isPartial/stale`；REALTIME≤60s、FIVE_MIN≤6min、HOURLY≤70min、DAILY≤26h；撤销“所有指标 60s”。
- 旧路由 body 不变，元数据只走 `X-Request-Id/X-Data-Source/X-Data-As-Of/X-Data-Age-Ms/X-Degrade/X-Cache`。

OpenAPI 3.1 骨架：10 个 path + `MetricsQuery/RankQuery/TollQuery/BoundaryQuery/ServiceAreaQuery/IncidentQuery/EquipmentQuery/EventSearchQuery/TrajectoryQuery` + `Meta/ErrorBody` + 10 个响应 schema；`VehicleRef` 本版仅 `scheme/value`（R3-2 后补 partial/plateColor）。

## 4. Auth（C-P0-1）

- Portal UUM 不透明 token（`PT/.../SsoController.java:102`）；`PermissionDto` 单 org（`PT/.../PermissionDto.java:19-32`）。
- UUM 全量 org：`GET /api/uum/v1/users/{sub}/org-scopes?tenantId={tenant}&includeSections=true`；返回 `userId,tenantId,permVersion,orgScopes[{orgCode,orgLevel,sectionCodes,roles}]`；SLA 缓存≤100ms/回源≤500ms、99.9%、300ms 超时。
- v0.2.1 缓存：BFF Redis 300s + 本地 30s + 负缓存 30s（R3-3 后改为只 30s 成功缓存、健康失败 503）。
- Claims：`sub,tenantId,orgScopes,sectionScopes,roles,permVersion,aud,iss,exp≤300s,jti`；`orgScopes=[]`→403；`orgCodes` 越界→403。
- JWKS RS256，90 天轮换/7 天重叠/±30s；API 缓存 300s、未知 kid 刷新、失败 401/503。
- 保护 `/api/v1/portal/**`、`/base/**`、`/api/v1/large/sync/**`、`/api/v1/large/export/**`、`/api/v3/export/**`。
- 5 类测试：跨机构、空 scope、伪造/过期/错 aud/iss、permVersion 缓存、UUM/JWKS down+代理回环。

## 5. 字段映射（C-P0-4）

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

事实：Enter/Exit `sourceKey/pointUuid=id/passid`（`EnvelopeParser.java:267-296`）；v0.1 `02:163-164` 错误。`eventId=IOTDA:{stateType.code()}:{sourceKey}`（`:153`）；`sourceSystem` 注册 `HUAWEI_IOTDA`；`eventTime` 无时区按 Asia/Shanghai（`TimeSupport.java:20-23`）；`direction` 逐源；`plateGroupKey` 在线不变（`PlateNormalizer.java:69`）；`cid=md5(plateKey|firstPointUuid)`（`Hashing.java:82-85`），进入 ES `_id`/Redis/轨迹去重；湖仓 `plateToken` 独立，不回写 cid；`trailtype` 保留旧字段，新增 `completionStatus/routeScope`（`TrailTypePolicy.java:32-60`）。

v0.2.1 在线轨迹：`POST /api/v1/portal/vehicles/trajectory`，body `vehicleRef{scheme=LEGACY_PLATE,value}`；token 入参 400；响应 `plateMasked`、不返回 token。

## 6. 归档/Bronze（C-P0-2）

- Kafka 168h/24h（`docker-compose.full.yml:72`；`upgrade-stack.sh:99`）。
- `ods_raw_event_archive` 仅排查：`event_id` 主键+DO NOTHING（`RawOdsJdbcSink.java:127-130`）、DELETE 被拒（`EnvelopeParser.java:111-115`）、与 ODS 同事务（`:238-241,340-352`）、无版本/hash、明文车牌（`:81-82`）。
- 禁止 DB 回填；Bronze 只由 Kafka Archive Consumer 写。`pre_bronze_gap` 记录启动晚于 retention 的缺口；本版无 `bronze_start_at` DDL（R3-6 后补）。
- Bronze schema：`ingest_id/event_id/source_key/source_version/operation/payload_hash/dedupe_key/is_duplicate/duplicate_of/version_quality/source_time/kafka offsets/payload_cipher/plate_token/tombstone/archive_source`。
- 每次投递写一行；`dedupe_key` 有版本=`event_id|source_version|operation`，空版本有 offset=`...offset...`，都无=`event_id|operation|payload_hash`；空版本标 `UNORDERED/APPEND_ONLY`（R3-1 后统一 `SOURCE_VERSION_UNKNOWN`）。
- `payloadHash` RFC8785 SHA-256；golden `{"a":1,"b":"x"}`=`ecf9e98e...65667`。无 `ingest_audit`（R3-1 后补）。
- 异步写、独立 checkpoint、失败不反压在线；日分区、保留矩阵、PII 加密；Kafka↔Bronze 主对账，DB 旁路不权威。

## 7. Metric Registry（C-P0-6）

Registry 列：`metricId|中文名|endpoint|旧实现|旧公式|单位|分子|分母|去重|时区|近似|阈值|Owner|version|status`。

示例：`toll.fee_profile.cur_month_income`（`TollCloudServiceImpl.java:60-63`，亿元）、`cur_month_ratio`（`:65-72`）、`toll.car_truck_flow`（`TollCloudController.java:72,78`，×0.01×0.0001）、`bigscreen.toll.yd_percentage`（`BigScreenController.java:856-874`，分母 288）、服务区 31.04/1.84/3.06（`ServiceCloudServiceImpl.java:70-72`，`BLOCKED_BUSINESS`）、`boundary.cross_province_flow`（HLL≤1%）。

双跑阈值：精确计数 0；金额 0 分；比例≤0.01pp；Top-N 99%；key 覆盖 100%；窗口 1h/1d/7d/31d/365d+月末；每 metricId 3 组 fixture；页面清单 `metric-page-inventory.csv`。

## 8. 迁移/开关/Runbook（C-P0-8）

- 复用 `FeatureSwitchService`/`GraySwitchProperties`/`ops-runbook-v3.md:27-52`。
- 开关：`stats-api-first` true；`export-approval` 现状 false、目标 true；`traffic.query.engine=legacy`；`stats-enabled=false`；`sync/reconcile=false`；新 `portal.metrics.*` off。
- M0–M5：M0 矩阵/所有权；M1 OpenAPI+鉴权；M2 shadow 7 天；M3 5/25/50/100% 灰度；M4 主读 30 天+月结；M5 30 天 `LEGACY_DB=0`、旧 Redis/外部调用=0、消费者=0；仅车辆域，`M5-B` 单列。
- `dws_*` 归 Backend 本地业务域，`dws-worker` 部署/Owner（R3-5 后补）；当前 `DwsEtlService` 硬编码、默认关（`:26,98-128`；`application.yml:378,382`）。
- 调度：27 个 `@Scheduled`；本版写“DB advisory lock 或 Redis 锁”，R3-5 后统一 DB。
- 导出：Backend 审批代理；本版只 `approvalId`，无 `approvalToken`/introspection（R3-4 后补）；`export_task` 字段列出，无 DDL；`X-Internal-Token` 不得用于用户导出。
- ES：基线 `legacy/sync=false/reconcile=false/auto-bootstrap=false/attach-ilm=false`；五步命令；版本域 `CDC_LSN/OUTBOX_SEQ/REBUILD`；`REBUILD`/payloadHash 未实现（v0.2.2 明确标为实施前产物）。

## 9. MVE 与关闭

MVE-1 Bronze 键/重复/更新；MVE-2 归档不阻塞在线；MVE-3 ES 重建；MVE-4 CDC 丢槽；MVE-5A 端点鉴权；MVE-6 导出泄露；MVE-7 状态丢失重复轨迹；MVE-8 内容漂移；MVE-9 保留耗尽；MVE-10 车辆路径；MVE-11 gap（R3 后补）。

P0 映射：C-P0-1 §4/MVE-5A；C-P0-2 §6/MVE-1/2/4/9；C-P0-3 §1.1；C-P0-4 §5/MVE-7；C-P0-5 §2/§3；C-P0-6 §7；C-P0-7 §9/MVE-3/8；C-P0-8 §8/MVE-6/7。

## 10. 仍待签字/POC

Portal 生产基线/Redis 生产者；UUM 实际接口；KMS/JWKS；GaussDB CDC；Iceberg/Catalog；保留/PII/导出政策；`dws_*` 替代；服务区硬编码；页面数字/ fixture；RTO/RPO。
