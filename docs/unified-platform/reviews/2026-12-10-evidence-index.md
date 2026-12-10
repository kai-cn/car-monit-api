> **仓库副本说明**：本文件原生成于 `/workspace/audit/` 审核工作区。仓库内副本位于 `docs/unified-platform/reviews/`；文中 `/workspace/audit/...` 路径对应本目录的 `evidence/`、`roundtable/` 等副本，三仓代码需按基线 commit 单独检出后复核。

# 证据索引：统一架构与接口迁移 Spec 独立审核

本文件记录“审核结论 → 可核对证据”的映射。路径约定：

- Portal：`/workspace`
- Backend：`/workspace/audit/repos/car-monit-backend`
- API：`/workspace/audit/repos/car-monit-api`
- Spec：`/workspace/audit/repos/car-monit-api/docs/unified-platform`
- Portal 接口清单：`/workspace/audit/evidence/portal/endpoints.csv`、`counts.txt`

| 证据 ID | 证明的断言 | 文件:行 | 关键内容 |
|---|---|---|---|
| E00 | 三仓基线 commit/日期 | `/workspace/audit/evidence/00-baselines.txt` | Portal `11364814...` 2026-02-06；Backend `c78d3dd...` 2026-12-04；API `7abd157...` 2026-12-09；Spec 分支 `a7b6e00...` |
| E01 | Spec 分支相对基线只新增 6 个文档 | `/workspace/audit/evidence/00-baselines.txt` §5 | `git diff --name-status` 仅 `docs/unified-platform/*` |
| E02 | Portal 452 个有效端点、66 个 Controller 文件/64 个类名、11 个业务域 | `/workspace/audit/evidence/portal/counts.txt`、`endpoints.csv` | `total_endpoints=452`、`total_unique_files=66`、`total_unique_class_names=64`；分类计数齐全 |
| E03 | Spec 的门户迁移矩阵只有约 13 个迁移行/约 15 个服务类，未覆盖全量端点 | `docs/unified-platform/03-digital-brain-portal接口迁移Spec.md:41-56,164-179` | §2.2 数据依赖表 + §5 迁移矩阵共 13 行，覆盖 NewBigScreen/Tollage/BrainFlowRank/ServiceArea/Bridge/RealTimeTraffic/TrafficIncident/Video/Monitor/Daily/LocationPlatform 等 |
| E04 | 新 Portal Metrics API 的路径与“token claims/org scope”要求 | `03-digital-brain-portal接口迁移Spec.md:91-100,125` | 拟新增 `/api/v1/portal/metrics/*`；要求服务端从 token claims 获取 userId/tenant/org scope |
| E05 | API 当前只有内部 token，无用户级鉴权；新 `/api/v1/portal/metrics/*` 不在拦截范围 | `pro-business-api/src/main/java/com/ruoyi/base/config/InternalEndpointGuardConfig.java:15-26,45-59`；`/workspace/audit/evidence/api/auth-search.txt` | 注释明确“SecurityInterceptor/WebConfig 长期被注释，等于无鉴权”；仅 `X-Internal-Token` 或本机回环；拦截路径仅 `/api/v3/**`、`/api/v1/large/export/**`；全仓检索无 Spring Security/JWT |
| E06 | API 内部 token 的配置与 Backend 传递方式 | `pro-business-api/src/main/resources/application.yml:313-316`；`car-monit-backend/ruoyi-system/src/main/java/com/ruoyi/integration/api/TrafficApiHttpClient.java:47-79` | `traffic.security.internal-token`；Backend 仅设置 `X-Internal-Token`，无用户 token/org scope |
| E07 | Portal 使用 UUM/组织权限模型 | `kingroad-brainui/src/main/java/com/kingroad/brainui/pc/permission/service/impl/PermissionServiceImpl.java:52,180-210`；`kingroad-brainui/pom.xml:108` | `getPermissionInfo()`、`orgSelect()` 产出 `orgLevel/sectionCode`；依赖 `kingroad-uums` |
| E08 | 当前 `plateKey` 是规范化车牌，不是 HMAC；默认不含颜色码 | `.../plate/PlateNormalizer.java:69`；`.../job/function/EnvelopeParser.java:130-134`；`.../config/PipelineOptions.java:89` | `key = core + "_" + colorCode`（仅 keyWithColor=true）；默认 `trail.plate.key-with-color=false`；`event.setPlateKey(plate.key())` |
| E09 | 当前 `cid` 由 `plateKey + firstPointUuid` 的 MD5 生成，并写入服务表/ES `_id` | `.../util/Hashing.java:83-84`；`car-monit-flink/deploy/sql/02-trail-tables.sql:18-19,46`；`SearchDocumentMapper.java:125-126`；`BulkRequestBuilder.java:20-32` | `trailCid = md5Hex(plateKey + "\|" + firstPointUuid)`；`zdata_trail_fitting.cid`；ES `_id` |
| E10 | Spec 把 `plateKey` 定义为 HMAC，但未给 `cid` 迁移方案 | `docs/unified-platform/02-统一事件模型与湖仓数据契约.md:84,116,176-180` | `"plateKey": "hmac:v2:..."`；HMAC 公式/轮换；未提 `cid` 重算/双读 |
| E11 | 当前 `TrailTypePolicy` 已存在，默认 `cross-province`，可切 `completeness` | `car-monit-flink/flink-trail-common/src/main/java/com/ruoyi/flink/common/model/TrailTypePolicy.java:1-63`；`.../config/PipelineOptions.java:91,273` | 两种策略、默认 `cross-province`；`--trail.type.policy` |
| E12 | 文档已把 `trailtype` 语义列为“已解决（可配置策略）” | `docs/flink/06-任务现状与交接.md:207-228`；`car-monit-flink/README.md:75,143-146` | P0-1 “已解决”；默认 `cross-province`；上线前仍需业务确认 |
| E13 | 当前解析器拒绝 DELETE、UPDATE 去重为“保留首版” | `.../job/function/EnvelopeParser.java:111-115,169-173` | DELETE 抛 `UNSUPPORTED_DELETE`；UPDATE 打 `LEGACY_UPDATE` 标记，按 pointUuid 去重 |
| E14 | Spec 要求 UPDATE 保留修订、DELETE 生成 tombstone | `docs/unified-platform/02-统一事件模型与湖仓数据契约.md:66-67,317` | “UPDATE 不得...丢弃修正”“DELETE 必须生成 tombstone” |
| E15 | 当前已有 `ods_raw_event_archive` 全量 JSON 归档，与 ODS 同事务、按 event_id 去重 | `.../job/sink/RawOdsJdbcSink.java:3,123-135,238-241`；`car-monit-flink/README.md:73`；`docs/flink/02-部署与运行手册.md:47` | 原始 JSON + Kafka topic/partition/offset；`ON CONFLICT (event_id) DO NOTHING` |
| E16 | Spec 的 Bronze 只提 Kafka Archive Consumer，未提现有 DB 归档 | `docs/unified-platform/01-总体架构设计.md:139-142,179-182` | 独立 Archive Consumer → OBS/Iceberg；未提 `ods_raw_event_archive` |
| E17 | API/Backend 存在多语言实现 | `/workspace/audit/evidence/multi-lang.txt` | API：cpp/csharp/go/kotlin/python/rust；Backend：cpp/csharp/go/kotlin/py/rust |
| E18 | Spec 只按 Java/RuoYi 描述，未定义权威实现 | `docs/unified-platform/01-总体架构设计.md:16,52-56` | “car-monit-api 为唯一入口”；只描述 Java/Flink |
| E19 | 现有 DWS 从 MySQL `carmonitdb` 读取业务表并写 GaussDB；Backend 存在第二数据面 | `pro-business-api/src/main/java/com/ruoyi/base/service/v3/bigscreen/DwsEtlService.java:26-29,96-131`；`car-monit-backend/.../SnapshotFlowKafkaConsumerV2.java:43,88-91,227,241,251`；`.../ZdataTrailFittingMapper.xml:85-94` | `MySQL carmonitdb -> GaussDB dws_*`；Backend Kafka/ODS/ES/软删 |
| E20 | 现有 bigscreen 预聚合/ETL 默认关闭；ES 默认 legacy | `pro-business-api/src/main/resources/application.yml:218,222,323,351,364-365,376-383` | `stats-enabled:false`、`etl.enabled:false`；`engine=legacy`、`sync=false`、`reconcile=false` |
| E21 | 现有 `/api/v1/bigscreen/stats/*` 返回裸 JSON | `pro-business-api/src/main/java/com/ruoyi/base/controller/v3/BigScreenStatsV3Controller.java:36-88` | 直接 `ResponseEntity.ok(rows)`，无统一 envelope |
| E22 | Backend 直接消费这些裸 JSON | `car-monit-backend/ruoyi-system/src/main/java/com/ruoyi/integration/api/TrafficApiClient.java:56-64,358-420` | 直接反序列化为 `List<CarStatisticsVO>` 等裸结构 |
| E23 | Spec 要求统一响应元数据，但未定义旧路由版本策略 | `docs/unified-platform/03-digital-brain-portal接口迁移Spec.md:35,127-146` | “复用已实现能力；统一响应元数据”；`{requestId,asOf,source,...}` |
| E24 | 当前模型字段与 Spec v1 字段存在差异 | `.../model/RawEnvelope.java:25-65`；`.../model/StandardEvent.java:26-55`；`.../job/function/EnvelopeParser.java:340-356`；`docs/unified-platform/02:22-60,72-109` | `stateType` vs `sourceEventType`；`captureTime` vs `eventTime`；`direction` Boolean 且按来源解释 vs 双字段；`plateKey` 明文 vs HMAC |
| E25 | 8 类来源及 ODS 表/主键可核对；FeeStationEnter/Exit 实际取 id/passid | `.../enumtype/StateType.java:26,31,36,45,50,58,63,68`；`.../job/function/EnvelopeParser.java:267-296` | 8 个枚举对应 8 张 ODS 表；`FeeStationEnter/Exit` 取 `id`/`passid`，不是 `big_id` |
| E26 | 现有 Kafka Topic 名称 | `.../config/PipelineOptions.java:32,35` | `device-raw-data`、`trail-invalid-dlq` |
| E27 | Spec Topic 候选与现状不一致 | `docs/unified-platform/04-生产部署安全与验收Spec.md:67-78` | 候选 `traffic-dlq`，与现状 `trail-invalid-dlq` 不同 |
| E28 | 当前数据库默认 PostgreSQL 驱动/`gaussdb` 用户名，非已验证 GaussDB | `pro-business-api/src/main/resources/application.yml:47-50`；`docs/flink/README` 已知限制 | `org.postgresql.Driver`；README 说明本机 PG15 验证、GaussDB 需复核 |
| E29 | Spec 的容量目标与现有实测 | `docs/flink/17-查询性能与背压恢复测试报告-20261208.md:124-126`；`docs/flink/23-组件升级与造数性能影响.md:18-24` | 2 vCPU/2 slot 约 600–1,000 ev/s；4 核/8 GiB 约 5,546–6,400 ev/s |
| E30 | Spec 的 SLO 目标缺 QPS/并发/数据集 | `docs/unified-platform/04-生产部署安全与验收Spec.md:102-104` | P95/P99 候选值，但未给 QPS/并发/测试集 |
| E31 | 现有查询基线证明宽范围 count/LIKE 不能走 GaussDB | `docs/flink/08-实机全链路与千万级压测报告.md:146-156` | 7 天 count 4,871ms；1 年维度 LIKE 约 42s |
| E32 | Portal 大量直读 Redis，且 Key 结构固定 | `kingroad-brainui/src/main/java/com/kingroad/brainui/constant/ElectromechanicalConstant.java:14-18,468-479` | `GANTRY_CACHE`、`TOLL_CACHE`、`SERVICE_AREA_CACHE`、`CACHE_FLOW_BULLETIN`、`LOCATION_PLATFORM_CACHE` |
| E33 | Portal 外部统计/流量/视频/救援/气象依赖 | `.../web/flow/client/TrafficFlowService.java:16-126`；`.../web/brainFlowRank/client/BrainFlowRankClient.java:22-190`；`.../web/video/client/ICameraService.java`；`.../api/rescue/client/IRescueService.java`；`.../api/rescue/client/IQweatherApi.java`；`.../pc/bigscreen/client/IHikvisionApi.java` | TrafficFlow 10+ 端点；BrainFlowRank 16 端点；视频/救援/气象/海康 Client |
| E34 | Portal 大屏指标的金额/比例/硬编码口径 | `.../TollCloudServiceImpl.java:60-72`；`.../ServiceCloudServiceImpl.java:66-72,113-125`；`BigScreenController.java:856-874`；`TollCloudController.java:56-83` | 本月÷10000（亿元）、服务区 31.04/1.84/3.06 硬编码、`getYd` 分母 288、客货比×0.0001 |
| E35 | 公开仓库配置文件存在明文凭据字段 | `kingroad-boot/src/main/resources/application-dev.yml:7,11,15,43,47,60,64,76,80,91-92,145,153,160` | `password/secret/appKey/secretKey` 字段（值不在此复述） |
| E36 | Backend 类型化客户端/熔断/缓存 | `car-monit-backend/ruoyi-system/src/main/java/com/ruoyi/integration/api/TrafficApiClient.java:30-90`；`ResilientApiExecutor.java:34-45,107-130`；`TwoLevelCache.java`；`docs/decisions-v3.md:61-71` | 类型化路由、按场景熔断、L1/L2 缓存、stale-while-revalidate |
| E37 | Spec 自身承认生产版本/CDC/Catalog/保留期未决 | `docs/unified-platform/05-ADR与待决事项.md:147-162` | OPEN-001/005/006/009/015 等 |
| E38 | 湖仓平台无独立仓库，Spec 自述具体仓库待定 | `/workspace/audit/evidence/lakehouse-repo-probe.txt`；`docs/unified-platform/03:271`；`README.md:12` | 未检索到独立湖仓仓库；Spec 明确“具体仓库在平台 owner 指定后确定” |
| E39 | Spec 03 §2.1 路由表在代码中均存在（全表核对） | `/workspace/audit/evidence/api/route-prefixes.txt`；`pro-business-api/src/main/java/com/ruoyi/base/controller/*.java` | `/base/snapshotflow`、`/base/feerecords`、`/base/sysutil`、`/api/v1/large`、`/api/v1/unified`、`/api/v3/traffic`、`/api/v1/bigscreen`、`/api/v3` 等前缀与端点均存在 |
| E40 | 当前查询引擎默认 legacy，ES 需 bootstrap/回灌/activate | `pro-business-api/src/main/resources/application.yml:319-337` | `engine: legacy`；ES `auto-bootstrap:false`、read/write alias、回灌后显式切 `es` |

## 使用说明

- 审核报告中的每个 P0/P1 结论至少引用一个 E-ID。
- 代码行号以本次基线 commit 为准；若目标分支后续变更，需重新执行 `git log -1` 与 `grep -n` 更新。
- 未在本索引中列出的推断性内容（如“未来可能”“建议考虑”）不作为审核结论，只作为建议。
