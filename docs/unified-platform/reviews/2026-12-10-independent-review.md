> **仓库副本说明**：本文件原生成于 `/workspace/audit/` 审核工作区。仓库内副本位于 `docs/unified-platform/reviews/`；文中 `/workspace/audit/...` 路径对应本目录的 `evidence/`、`roundtable/` 等副本，三仓代码需按基线 commit 单独检出后复核。

# 独立审核报告：数字大脑 × 车辆监测 × 湖仓统一架构与接口迁移 Spec

- 审核对象：`kai-cn/car-monit-api` 分支 `docs/unified-digital-brain-lakehouse-spec`（基于 `iot-flink-deepseek`）
- 审核文档：`docs/unified-platform/README.md`、`01-总体架构设计.md`、`02-统一事件模型与湖仓数据契约.md`、`03-digital-brain-portal接口迁移Spec.md`、`04-生产部署安全与验收Spec.md`、`05-ADR与待决事项.md`
- 审核日期：2026-12-10
- 审核方式：静态代码/文档核对、接口与数据模型抽查、架构与迁移可执行性评审；未连接生产环境，未执行压测/故障注入
- 审核结论：**设计评审“有条件通过”；当前版本不具备直接生产落地条件**

> **后续圆桌审核（2026-12-10）**：在本报告之后，另启动 A 架构 / B Spec / C 红队 3 个独立会话，经 Round 1 独立审核、Round 2 交叉审核、Round 3 v0.2→v0.2.1→v0.2.2 修订与红队复核、Round 4 投票，最终 **3/3 CONDITIONAL**：设计基线有条件通过，生产实施不通过。最终共识见 `/workspace/audit/roundtable/final/consensus.md`，过程总结见 `/workspace/audit/roundtable/final/roundtable-summary.md`。

---

## 0. 结论摘要

### 0.1 总体判断

这套 Spec 的**架构方向正确**，明显高于常见的“堆组件”式方案：

- 明确区分 Portal、Backend、API、湖仓四类职责；
- 明确在线事实源、搜索投影、缓存、长期历史资产的边界；
- 在线链路与归档链路做了故障域隔离；
- 对原始事件、来源主键、数据质量、迟到/修订/删除、车牌隐私、对账、灰度回滚都有系统考虑；
- 对“不能声称已部署”“规划数不是实测”等边界写得比较诚实。

但这是一份 **v0.1 设计稿**，不是可直接执行的接口迁移方案。按“能否进入生产实施”的标准，当前存在 **6 个 P0 阻断项、11 个 P1 高优先级问题**，主要集中在：

1. Portal 452 个端点没有全量迁移矩阵，现有矩阵只覆盖少数模块；
2. 新 Portal Metrics API 的**用户身份与组织权限模型未落地**，现有 API 只有内部 token；
3. `plateKey`/HMAC 与现有 `cid`、历史轨迹、ES/Redis/API 的兼容迁移没有设计；
4. `trailtype`、UPDATE、DELETE 的现状与 Spec 描述不一致；
5. 现有 `ods_raw_event_archive` 全量归档未纳入湖仓 Bronze 的权威/切换方案；
6. `car-monit-api`/`car-monit-backend` 存在多语言实现，Spec 未定义权威实现、路由主责和一致性门禁。

### 0.2 评分（仅供评审参考）

| 维度 | 评分 | 说明 |
|---|---:|---|
| 架构方向与原则 | 8.5 / 10 | 分层、SoR、投影、故障隔离、安全边界合理 |
| 与仓库现状符合度 | 6.5 / 10 | 基线、API 路由、8 类来源、Backend 客户端基本准确；轨迹/车牌/归档/多语言存在偏差 |
| 接口迁移可执行性 | 4.5 / 10 | 缺少全量端点矩阵、字段映射、指标字典、权限模型 |
| 生产落地度 | 4.0 / 10 | 大量 POC/OPEN/待业务确认；无容量、版本、成本、Runbook 定稿 |
| 文档质量与风险意识 | 8.0 / 10 | 结构清晰、边界诚实、ADR/风险登记较完整 |
| **综合** | **6.5 / 10** | **优秀的设计蓝图，尚未成为可执行的交付规格** |

### 0.3 建议的评审决策

- **设计基线：有条件通过。** 同意将 01–05 作为后续详细设计的起点。
- **生产实施：暂不批准全量启动。** 先关闭 P0-01～P0-06，再进入 Bronze/Gold 与 Portal 迁移的 POC。
- **建议双轨推进：**
  - Track A（在线 API/Portal 迁移）：先做 API 代理化 + 契约冻结 + 一个业务域灰度，不依赖湖仓；
  - Track B（湖仓）：独立做 OBS/Iceberg/Catalog/Trino/Spark POC 与 Archive 影子链路，不与 Track A 发布耦合。

---

## 1. 审核范围、基线与方法

### 1.1 三套系统的实际基线

| 系统 | 本次核对基线 | 实际核对结果 |
|---|---|---|
| `digital-brain-portal` | `dev` `11364814b794dd32cc0c52cf96cd7726ef2ceadc`，2026-02-06 | 核对一致。Java 8 / Spring Boot 2.2.1 多模块门户；66 个 Controller 文件（64 个类名）、452 个有效 HTTP 端点、11 个业务域；大屏大量直读 Redis，并调用 TrafficFlow、BrainFlowRank、视频、位置、称重、服务区等外部服务 |
| `car-monit-backend` | `master` `c78d3dd30b3b9f7cebe048d50ddf595916867a64`，2026-12-04 | 核对一致。RuoYi 系管理后台；`vehicleMonitor.baseUrl` 指向 API；`TrafficApiClient`、`TrafficApiHttpClient`、`ResilientApiExecutor`、L1/L2 缓存、hybrid 降级均存在 |
| `car-monit-api` | `iot-flink-deepseek` `7abd157ac986c57bb3706856341e5648993d9a97`，2026-12-09 | 核对一致。Java `pro-business-api` + 独立 `car-monit-flink`；8 类流水、Kafka `device-raw-data`、GaussDB/PG 兼容库、Redis、ES、CDC/Outbox、`ods_raw_event_archive` 均存在 |
| 湖仓平台 | 无独立代码仓库/部署证据 | 在 `kai-cn` 下未发现对应仓库；Spec 也明确“具体仓库在平台 owner 指定后确定”（E38）。因此本次只能审“湖仓设计”，不能审“湖仓实现/现状” |

> 这是一个重要边界：用户所说“3 个仓库”，实际可审计的是 **Portal、Backend、API 三个代码库**；“湖仓平台”是新增目标系统，不是已有可核对仓库。Spec 应在 README 中明确写出“湖仓 As-Is：待建/无仓库”，避免读者误以为已有平台。

另外，Spec 分支相对基线 `iot-flink-deepseek` 的实际变更是 **6 个新增文档、0 个代码/配置/DDL/路由变更**（E01）。这与 Spec 自述“本次只新增设计文档”一致，也意味着本次审核无法从实现层验证湖仓设计，只能验证其与现有在线链路/接口的兼容性。

### 1.2 审核方法

1. 逐篇阅读 01–05 与 README，提取全部“现状断言、接口路径、表名、字段、组件、SLO、阶段计划”。
2. 在三个仓库中逐项核对：Portal 模块/Controller/Redis Key/外部 Client；Backend `TrafficApiClient`/超时/重试/熔断/缓存/降级；API/Flink 8 类来源、`StateType`、`RawEnvelope`/`StandardEvent`、`TrailTypePolicy`、`Hashing`、`PlateNormalizer`、`RawOdsJdbcSink`、Outbox/CDC、DWS ETL、路由。
3. 对 Spec 的接口迁移矩阵、ADR、OPEN 项做“是否可执行、是否可验收”的逐条判断。
4. 未执行运行时验证；所有涉及生产性能、GaussDB 能力、OBS/Trino 兼容性的结论，均标注为“需 POC/现场验证”。

### 1.3 证据索引

本报告的每条 P0/P1 结论均对应一个证据 ID。完整映射见：

`/workspace/audit/evidence/EVIDENCE-INDEX.md`

证据文件包括：基线、Portal 全量接口、API/Flink 代码行、Backend 代码行、Portal 代码行、Spec 行号。

### 1.4 未验证事项（本报告不下结论）

以下事项在现有代码/文档中没有可验证证据，本报告只把它们标为“待 POC/现场验证”，不作为事实断言：

- 目标 GaussDB 产品/版本是否支持 `pgoutput`/logical decoding、复制槽、WAL 容量（E28、E37 OPEN-005）；
- OBS/S3、Iceberg Catalog、Trino、Spark 的实际版本、HA、权限、备份与互操作（E37 OPEN-006）；
- `digital-brain-portal` 生产实际运行分支/配置/数据源；本次只能核对 `dev` 快照（E00、E37 OPEN-001）；
- 5k–10k events/s、P95 ≤1s 等目标在当前生产硬件/拓扑上的可达性（E29、E30）；
- 湖仓平台的实际仓库/部署（E38）；
- 生产 Redis Key 的真实生产者/刷新周期（E32 只能证明消费端读取，不能证明生产者）。

**因此：** 本报告的 P0/P1 结论只针对“代码与 Spec 的一致性、可执行性、兼容性”，不针对“目标环境性能/容量”下结论；后者必须由 POC 和现场压测关闭。

### 1.5 证据复核命令（可复现）

```bash
cd /workspace && git log -1 --format='%H %ad %s' --date=iso origin/dev
cd /workspace/audit/repos/car-monit-backend && git log -1 --format='%H %ad %s' --date=iso
cd /workspace/audit/repos/car-monit-api && git log -1 --format='%H %ad %s' --date=iso origin/iot-flink-deepseek
git diff --name-status origin/iot-flink-deepseek HEAD

grep -n "trail.type.policy" car-monit-flink/flink-trail-common/src/main/java/com/ruoyi/flink/common/config/PipelineOptions.java
grep -n "UNSUPPORTED_DELETE\|LEGACY_" car-monit-flink/flink-trail-job/src/main/java/com/ruoyi/flink/job/function/EnvelopeParser.java
grep -n "trailCid" car-monit-flink/flink-trail-common/src/main/java/com/ruoyi/flink/common/util/Hashing.java
grep -n "ods_raw_event_archive" car-monit-flink/flink-trail-job/src/main/java/com/ruoyi/flink/job/sink/RawOdsJdbcSink.java
grep -n "internal-token" pro-business-api/src/main/java/com/ruoyi/base/config/InternalEndpointGuardConfig.java pro-business-api/src/main/resources/application.yml
grep -n "stats-enabled\|etl.enabled\|mysql-url" pro-business-api/src/main/resources/application.yml
```

---

## 2. 与仓库现状的符合度核验

| # | Spec 断言 | 代码/文档证据 | 结论 |
|---|---|---|---|
| 1 | Portal 基线 commit/日期 | `11364814...`，2026-02-06 | ✅ 一致（E00） |
| 2 | Portal 是 Java 8 / Spring Boot 2.2.1 多模块 | `pom.xml`、`kingroad-boot` | ✅ 一致 |
| 3 | Portal 大屏大量读 Redis 并调外部服务 | `RedisCacheConvertUtils`、`TrafficFlowService`、`BrainFlowRankClient`、`IDigitalApi`、`IServiceAreaApi` | ✅ 一致（E32/E33） |
| 4 | Backend `vehicleMonitor.baseUrl` 指向 API | `TrafficApiHttpClient`、`application.yml` | ✅ 一致 |
| 5 | Backend 有类型化 `TrafficApiClient`、超时/重试/熔断 | `TrafficApiClient`、`ResilientApiExecutor`、`TrafficApiScenario` | ✅ 一致（E36） |
| 6 | Backend 有 L1 进程缓存 + L2 Redis、hybrid 降级 | `docs/decisions-v3.md` §4、`TwoLevelCache` | ✅ 一致（E36） |
| 7 | API 有 Flink 模块 common/job/cdc/search-sync/simulator/tools | `car-monit-flink/pom.xml`、README | ✅ 一致 |
| 8 | 8 类车辆流水及 ODS 表/主键 | `StateType` 枚举、`docs/flink/01` | ✅ 一致（E25） |
| 9 | 现有 Kafka 原始 Topic `device-raw-data` | `PipelineOptions`、README、测试 | ✅ 一致（E26） |
| 10 | 现有 DLQ Topic | 实际为 `trail-invalid-dlq` | ⚠️ Spec 写的是候选 `traffic-dlq`（E27） |
| 11 | 现有 Outbox/CDC 到 ES | `search_sync_outbox`/`_v2`、Debezium、`SearchSyncJob` | ✅ 一致 |
| 12 | `zdata_trail_fitting` 使用 Outbox 思路 | `02-trail-tables.sql`、`05-outbox-v2.sql` | ✅ 一致 |
| 13 | 现有原始归档 | `ods_raw_event_archive` 全量 JSON + Kafka 位点 | ✅ 存在，但 **Spec 未纳入**（E15/E16） |
| 14 | API 现有路由表（snapshot/fee/trail/large/unified/v3/bigscreen/admin） | 全表核对，前缀与端点均存在 | ✅ 一致（E39） |
| 15 | 现有 bigscreen 统计返回裸 JSON | `BigScreenStatsV3Controller` 返回 `List`/`VO` | ⚠️ 与 Spec 的“统一 envelope”存在兼容冲突（E21/E22） |
| 16 | 现有 bigscreen DWS 来源 | `DwsEtlService`：MySQL `carmonitdb` → GaussDB `dws_*` | ⚠️ Spec 未说明其来源与迁移（E19） |
| 17 | `trailtype` 语义冲突未解决 | `TrailTypePolicy` 已存在；默认 `cross-province`，可切 `completeness`；`docs/flink/06` 标记 P0-1 已解决 | ❌ **Spec 描述过时**（E11/E12） |
| 18 | UPDATE 修正会被正确保留 | 当前 `EnvelopeParser` 会标记 `LEGACY_UPDATE`，按 `pointUuid` 去重，实际“保留首版” | ❌ 与 Spec “不得丢弃修正”冲突（E13） |
| 19 | DELETE 生成 tombstone | 当前解析器明确 `UNSUPPORTED_DELETE`，轨迹链路拒绝 DELETE | ❌ 与 Spec 冲突（E13） |
| 20 | `plateKey` 可用于 HMAC 分析关联 | 当前 `plateKey` 是规范化车牌（可含颜色码），不是 HMAC | ❌ 与 Spec 的 StandardEvent v1 不一致（E08/E10） |
| 21 | `cid` 稳定 | `cid = md5(plateKey + 管道符 + firstPointUuid)`；并进入 ES `_id` | ✅ 存在，但 HMAC 替换会破坏其稳定性（E09） |
| 22 | API 有用户级认证/组织权限 | 仅有 `X-Internal-Token` 内部端点保护；未发现 Spring Security/JWT/用户组织权限 | ❌ Spec 假设的 token claims/org scope 尚未实现（E05/E06） |
| 23 | Portal 接口迁移矩阵覆盖全部业务 | 矩阵约 13 个迁移行/约 15 个服务类；Portal 实际 66 个 Controller 文件（64 个类名）/452 端点 | ❌ 覆盖不足（E02/E03） |
| 24 | 湖仓组件已部署 | 仓库中没有 Iceberg/OBS/Trino/Catalog 运行时证据 | ⚠️ Spec 已如实声明“不宣称已部署”（E38） |

---

## 3. P0 阻断项（进入生产实施前必须关闭）

### P0-01 Portal 接口迁移覆盖不全，缺少全量端点级迁移矩阵

**证据：** E02（Portal 452 端点/66 Controller 文件/64 类名）；E03（Spec `03:41-56,164-179` 仅约 13 行迁移矩阵）；E17（多语言实现清单）。

**现状**

- Portal 仓库：66 个 Controller 文件、452 个有效 HTTP 端点、11 个业务域（大屏 180、收费 29、路网 91、视频 29、养护 25、服务区 14、移动端 18、门户配置 41、SSO 9、对外 6、平台支撑 10）。
- Spec `03` 的“Portal 当前数据依赖”与“门户业务模块迁移矩阵”合计覆盖约 15 个服务类/13 个迁移行。
- 未明确处置的模块至少包括：`DispatchController`/`DispatchNewController`（调度云 47 个端点）、`MaintainCloudController`（养护云 39 个）、`AssetCloudController`/`InControlController`（14 个）、`NewEnergyController`（4 个）、`RoadBroadcastController`（8 个）、`AlarmController`（9 个）、`CrossCacheController`（7 个）、`OptionController`（6 个）、`SectionController`、`LaneCacheController`、`TollCacheController`、`WindowTollController`、`TollLineNumberController`、`ServiceCloudController`、`SsoController`、`kingroad-brain-bkmgt` 门户配置与权限等。

**影响**

- 无法据此安排开发、联调、灰度和验收；
- 存在漏掉大量仍在生产使用旧接口的风险（E02/E03），导致“迁移完成”定义失真；
- 无法判断哪些接口应“保留本地/继续走旧系统”，哪些应“迁移到 API/Gold”，哪些应“废弃”。

**建议**

新增“Portal 全量接口迁移矩阵（附录 A）”，至少包含：

`Controller | 完整路径 | 方法 | 当前数据源（Redis Key/外部 API/MySQL） | 目标处置（保留/适配/迁移/废弃） | 目标 API/Gold 主题 | 迁移阶段 | Owner | 契约测试 | 回滚开关`

该矩阵应与 Portal 代码自动生成，并与覆盖率门禁绑定：没有处置结论的端点不得进入 M3 灰度。

### P0-02 新 Portal Metrics API 的用户身份与组织权限模型未落地

**证据：** E04（Spec `03:91-100,125` 要求 token claims/org scope）；E05（`InternalEndpointGuardConfig.java:15-26,45-59` 明确“等于无鉴权”，仅内部 token）；E06（`TrafficApiHttpClient.java:47-79` 仅 `X-Internal-Token`）；E07（Portal `PermissionServiceImpl.java:52,180-210` 使用 UUM 组织权限）。

**现状**

- `car-monit-api` 目前只有内部端点保护：`InternalEndpointGuardConfig` 读取 `traffic.security.internal-token`，要求 `X-Internal-Token`；未配置时仅允许本机回环。
- 当前 guard 只拦截 `/api/v3/**` 与 `/api/v1/large/export/**`，拟新增的 `/api/v1/portal/metrics/*` **不在保护范围**；如果不扩展拦截器，新接口将处于“无鉴权”状态。
- Backend `TrafficApiHttpClient` 只发送 `X-Internal-Token`，没有用户身份、组织范围、角色或权限版本。
- 未在 API 中发现 Spring Security、JWT、OAuth2、Shiro、Sa-Token 等用户认证实现（全仓检索无匹配）。
- Portal 使用 UUM/统一身份，`PermissionService` 产出 `orgCode/sectionCode/orgLevel`；这套模型没有传递到 API。
- Spec `03` 要求“服务端从 token claims 获取 userId、tenant/org scope、roles/permissions；请求中的 organizationCodes 与授权范围求交集”，但未给出实现方案。

**影响**

- 新 `/api/v1/portal/metrics/*` 一旦对 Portal 暴露，就存在**越权查看全省/跨管理中心数据**的风险；
- 如果由 Portal Adapter 自行过滤，等于把数据权限留在消费端，违反 Spec 自己的原则；
- 没有权限版本/缓存键隔离，L1/L2 缓存存在跨权限复用风险；
- 这是生产上线的硬阻断，不能用“内网”替代授权设计。

**建议**

1. 明确唯一用户入口：Portal BFF（或 API Gateway）负责 UUM/SSO 登录态校验，计算 `sub`、`orgScopes`、`roles`、`permVersion`、`requestId`，签发**短期内部 JWT**（mTLS/服务身份 + 受众限制）。
2. API 侧新增 `PortalAuthFilter`：验签、校验 audience/issuer/expiry，只信任 JWT 中的 org scope；请求体里的 `orgCodes` 仅作为筛选条件，必须与 scope 求交集。
3. `X-Internal-Token` 只保留给运维/管理端点（`/api/v3/es/*`、`/sync/*`），不复用于用户查询。
4. 缓存键纳入 `tenant/orgScope/permVersion`；权限变更时主动失效。
5. 增加越权测试矩阵：跨管理中心、空 scope、伪造 header、过期 token、权限变更后旧缓存。

### P0-03 `plateKey`/HMAC 与现有 `cid`、历史轨迹、ES/Redis/API 不兼容

**证据：** E08（`PlateNormalizer.java:69` 的 key 是规范化车牌）；E09（`Hashing.java:83-84` 的 cid=md5(plateKey+firstPointUuid)，`02-trail-tables.sql:18-19,46` 写入 `zdata_trail_fitting.cid`，`SearchDocumentMapper.docId`/`BulkRequestBuilder` 证明进入 ES `_id`）；E10（Spec `02:84,116,176-180` 直接把 plateKey 定义为 HMAC，未给 cid 迁移）。

**现状**

- `PlateNormalizer` 的 `plateKey` 是“规范化车牌核心 + 可选颜色码”，例如 `赣B21E85`，不是 HMAC。
- 当前默认 `trail.plate.key-with-color=false`（`PipelineOptions.java:89`），`plateKey` 通常不含颜色码；Spec 的 HMAC 公式却包含 `colorCode/tenantScope`（`02:176`），两者分组语义并不相同。
- `cid` 写入 `zdata_trail_fitting.cid`，并用于 ES 文档 `_id`、Redis `trail:live:<plate>:<cid>`、API 轨迹查询和 Outbox 幂等键。
- Spec `02` 的 StandardEvent v1 把 `plateKey` 定义为 `hmac:v2:...`，但未说明现有 `cid` 是否重算、历史数据如何迁移、ES/Redis/API 如何双读。

**影响**

- 如果直接把 `plateKey` 改为 HMAC，`cid` 会全部变化，历史轨迹无法与新车牌 token 关联；
- 现有 `zdata_trail_fitting`、ES 索引、Redis 实时键、旧 API 查询会同时失效；
- `device-raw-data` 若以车牌作为分区键，HMAC 化还会改变分区/顺序语义，影响同一车辆的轨迹聚合；
- 车牌查询/轨迹详情/大屏指标会出现“同一辆车变成两辆车”或“历史轨迹断层”。

**建议**

采用**双键模型**，不要直接替换：

- 在线链路继续使用 `plateGroupKey`（即当前规范化车牌/颜色码），`cid` 算法保持不变；
- 湖仓分析域新增 `plateToken = HMAC(KMS key, plateGroupKey + tenantScope)`，并记录 `plateTokenKeyVersion`；
- `plateToken` 只用于 Bronze/Silver 分析关联，不回写在线 `cid`；
- 提供 `plateGroupKey ↔ plateToken` 的受控映射表/反查服务，权限和审计单独控制；
- 若业务坚持在线也使用 HMAC，必须做 `cid` 双版本迁移、ES 重建、Redis 双写和旧 API 兼容窗口，不能作为一期默认方案。

### P0-04 `trailtype`、UPDATE、DELETE 的现状与 Spec 描述不一致

**证据：** E11（`TrailTypePolicy.java:1-63`，默认 `cross-province`）；E12（`docs/flink/06:207-228` 标记 P0-1 已解决；`README.md:75,143-146`）；E13（`EnvelopeParser.java:111-115` 拒绝 DELETE，`:169-173` UPDATE 仅打标去重）；E14（Spec `02:66-67,317` 要求保留 UPDATE、DELETE tombstone）。

**现状**

- `TrailTypePolicy` 已存在：`CROSS_PROVINCE`（默认）与 `COMPLETENESS` 两种策略；`PipelineOptions` 默认 `trail.type.policy=cross-province`。
- `docs/flink/06-任务现状与交接.md` 将 `trailtype` 语义问题标记为“P0-1 已解决（可配置策略）”。
- `EnvelopeParser`：`UPDATE` 不会替换旧点，只会打 `LEGACY_UPDATE` 标记，按 `pointUuid` 去重，等价于“保留首版”；`DELETE` 直接抛出 `UNSUPPORTED_DELETE`。
- Spec `02` 要求“UPDATE 不得简单当作首条 pointUuid 已处理而丢弃”“DELETE 必须生成 tombstone”，但没有说明这与当前在线行为冲突。

**影响**

- Spec 的“现状冲突未解决”判断过时（E11/E12），会导致团队重复实现已有策略或产生口径冲突；
- 若按 Spec 直接修改在线解析器，会改变 `cid`/轨迹/ES/Outbox 行为，影响现网；
- 修订流（UPDATE/DELETE）如果没有独立通道，会被在线去重逻辑吞掉，湖仓看到的历史与在线不一致。

**建议**

1. 在 `02`/`05` 中直接引用 `TrailTypePolicy`、`--trail.type.policy`、`TrailTypePolicyTest`，把“冲突”改为“现有可配置策略 + 待业务签字”。
2. 保留 `trailtype` 作为旧字段，新增 `completionStatus`/`routeScope` 作为**附加属性**；旧字段由批准的映射计算，不能直接改语义。
3. 将 UPDATE/DELETE 修订流独立出来：在线轨迹链路继续 append-only、拒绝 DELETE；新增 `trail-revision-events`/`trail_revision` 表或 Outbox 主题，记录 before/after、sourceVersion、操作者；湖仓 Bronze 接收 DELETE/UPDATE，Silver 按 sourceVersion 收敛；在线读模型是否应用修订，由独立开关和业务签字决定。
4. 用现网样本 + `ZdataTrailTracksMapper.xml` 语义建立 golden cases，纳入行为测试。

### P0-05 现有 `ods_raw_event_archive` 未被纳入湖仓 Bronze 权威方案

**证据：** E15（`RawOdsJdbcSink.java:3,123-135,238-241` 写 `ods_raw_event_archive`，与 ODS 同事务，`ON CONFLICT (event_id) DO NOTHING`；`README.md:73`；`docs/flink/02:47`）；E16（Spec `01:139-142,179-182` 只提独立 Kafka Archive Consumer，未提现有 DB 归档）。

**现状**

- `RawOdsJdbcSink` 在写 8 张 ODS 的同时，向 `ods_raw_event_archive` 写入完整 JSON、Kafka topic/partition/offset。
- `docs/flink/02` 明确 `ods_raw_event_archive` 用于超 Kafka 保留期回放与审计。
- 归档表以 `event_id` 为主键，`ON CONFLICT DO NOTHING`，UPDATE 修订被静默丢弃；DELETE 被解析器拒绝，根本到不了归档；表无分区、无保留策略、无 `source_version`/`payload_hash`，并有 `plate_raw` 明文。
- Spec 的 Bronze 方案是“独立 Kafka Archive Consumer → OBS/Iceberg”，全文未提 `ods_raw_event_archive`。

**影响**

- 现有 DB 归档与新 OBS/Iceberg 归档存在重复存储、重复成本、双份权威风险（E15/E16）；
- 历史回补时不知道应以哪份为准；
- Kafka 保留期、DB 归档保留期、Iceberg 保留期三者的恢复窗口没有统一定义；
- 如果 OBS 链路晚上线，现有 DB 归档的生命周期和下线计划缺失。

**建议**

在 `01`/`02` 中增加“归档权威与切换”ADR：

- 方案 A（推荐一期）：`ods_raw_event_archive` 作为短期权威原始归档，Bronze 从其批量回补 + Kafka 实时消费；DB 归档保留期与 Kafka retention 对齐，Iceberg 成为长期权威。
- 方案 B：Kafka Archive Consumer 直接写 Bronze；`ods_raw_event_archive` 降级为在线故障排查表，按保留期清理，但必须先完成历史回补。
- 明确：同一事件在 DB 归档与 Bronze 的 `eventId/offset/payloadHash` 对账规则；切换前双写/双读；切换后旧表只读并设定下线日期。

> 圆桌结论：v0.2.2 选择更严格的方案——Bronze 只由 Kafka Archive Consumer 写入，`ods_raw_event_archive` 不是权威、v1 不回填；`pre_bronze_gap` 由业务签字。详见 `final/consensus.md`。

### P0-06 “API 唯一入口”与多语言实现未定义权威运行时

**证据：** E17（`/workspace/audit/evidence/multi-lang.txt` 列出 API/Backend 各 6 种语言实现）；E18（Spec `01:16,52-56` 只按 Java/Flink 描述，未定义权威实现）。

**现状**

- `car-monit-api` 仓库同时存在 Java `pro-business-api`、`car-monit-api-go`、`car-monit-api-python`、`car-monit-api-rust`、`car-monit-api-cpp`、`car-monit-api-csharp`、`car-monit-api-kotlin`。
- `car-monit-backend` 同样存在 `car-monit-go`、`car-monit-py`、`car-monit-rust`、`car-monit-cpp`、`car-monit-csharp`、`car-monit-kotlin` 等多语言移植。
- Spec 只按 Java/RuoYi 描述，没有说明哪套实现是生产权威、哪些是行为移植、路由由谁维护、如何保证一致。

**影响**

- “car-monit-api 是唯一业务数据访问入口”在组织上无法成立：多个实现均可对外提供相似路由（E17）；
- 路由、字段、错误码、分页语义容易分叉；
- 新 Portal Metrics API 如果只在 Java 实现，其他语言实现会再次分叉；
- 无法做统一的契约测试和发布门禁。

**建议**

1. 新增 ADR：明确 **Java `pro-business-api` 为生产权威实现**；其余语言实现为“行为兼容移植/实验”，默认不部署为生产入口。
2. 以 `behavior-spec` 为语言无关行为基准；新增路由必须先在权威实现定义 OpenAPI，再在各语言做 parity。
3. 生成统一路由清单（method/path/params/response/error codes），CI 对比各语言实现；未通过 parity 的实现不得发布。
4. 对 Backend 同样明确 Java RuoYi 为权威实现，其他语言仅作迁移验证。

---

## 4. P1 高优先级问题

### P1-01 Gold 服务层未定义，现有 GaussDB DWS 与新 Iceberg Gold 存在重复风险

**证据：** E19（`DwsEtlService.java:26-29,96-131`：MySQL `carmonitdb` → GaussDB `dws_*`，源表 `car_except_record`/`car_confim_free`/`car_aduit_free`/`car_warning_info`）；E20（`application.yml:376-383` 默认 `stats-enabled=false`、`etl.enabled=false`）；E21（`BigScreenStatsV3Controller.java:36-88` 裸 JSON）；E22（`TrafficApiClient.java:56-64,358-420` 消费裸 JSON）。

**建议**

- 明确“**Iceberg Gold = 历史/重算权威；GaussDB DWS/ES/Redis = 在线服务读模型**”，每个指标只有一个物化写入者。
- 为现有 `dws_escape_daily`/`dws_income_daily`/`dws_warning_section_daily` 建立迁移表：源 MySQL 表、当前公式、目标 DWD/Gold 主题、切换阶段、下线条件。
- 如果这些业务指标（逃费/稽核/收入/预警）不在本期湖仓范围，应在 Spec 中明确“Out of Scope，继续由现有 DWS 提供”。

### P1-02 网络策略与现有 ETL 路径矛盾

**证据：** E19（API 的 `DwsEtlService` 读取 MySQL `carmonitdb`）；E20（`application.yml:380-383` 配置 MySQL URL）；Spec `04:34-41` 声称 API 只访问 GaussDB/ES/Redis 等。

**建议**

- 要么在 Spec 中把该 ETL 定义为“受控离线 ETL 域”，单独网络策略和数据库只读账号；要么把 ETL 移出 API 进程，交给独立同步 worker。
- 明确 `stats-enabled/etl.enabled` 的基线状态和启用前置条件；不要把“代码存在”当成“生产可用”。

### P1-03 现有 `/api/v1/bigscreen/stats/*` 契约与“统一响应元数据”冲突

**证据：** E21（`BigScreenStatsV3Controller.java:36-88` 返回裸 `List`/`VO`）；E22（`TrafficApiClient.java:56-64,358-420` 直接反序列化为 `List<CarStatisticsVO>` 等裸结构）；E23（Spec `03:35,127-146` 要求统一 envelope）。

**建议**

- 旧路由保持裸 JSON 不变；新增 `/api/v1/portal/metrics/*` 使用 envelope；或在旧路由增加 Header（`X-Data-As-Of`、`X-Data-Source`、`X-Degrade`），不改 body。
- 任何 body 结构变更必须走 v2 路由 + Backend DTO 双版本 + 契约测试。
- 在 Spec 中明确“旧路由冻结清单”和“新路由版本策略”。

### P1-04 缺少字段级契约映射（现有模型 → Spec v1）

**证据：** E24（`RawEnvelope.java:25-65`、`StandardEvent.java:26-55` 与 Spec `02:22-60,72-109` 字段差异）；E25（`StateType.java:26,31,36,45,50,58,63,68` 8 类来源；`EnvelopeParser.java:267-296` 对 `FeeStationEnter/Exit` 实际取 `id`/`passid`，不是 `big_id`）。

**建议**

新增“字段映射与兼容矩阵”，每个字段一行，包含：现有字段、v1 字段、类型、必填、默认值、转换规则、兼容策略、golden test。没有这张表，开发无法判断“改哪里、怎么测”。

### P1-05 Gold 指标字典缺少旧口径公式，无法验收“同口径”

**证据：** E34（`TollCloudServiceImpl.java:60-72` 本月÷10000 亿元；`ServiceCloudServiceImpl.java:66-72` 31.04/1.84/3.06 硬编码、`:113-125` 驻留分钟；`BigScreenController.java:856-874` 分母 288；`TollCloudController.java:56-83` 客货比×0.0001）；E19（现有 DWS 来源/公式）。

**建议**

- 建立“Portal 旧指标 → Gold 指标”字典，至少包含：指标 ID、中文名、时间窗口、粒度、分子/分母、过滤条件、去重键、单位、近似/精确、旧实现位置、新主题、样例期望值。
- 优先覆盖 180 个大屏端点中真正参与页面展示的指标；明细/地图/配置类接口可单列。
- 用“同窗口、同权限、同筛选、同截止时间”的双跑报告验收，阈值要量化（如总量差 ≤0.1%、金额差 ≤0.01%、Top-N 顺序一致率 ≥99%）。

### P1-06 SLO/容量目标未与现有实测证据绑定

**证据：** E29（`docs/flink/17:124-126` 2 vCPU 约 600–1,000 ev/s；`docs/flink/23:18-24` 4 核/8 GiB 约 5,546–6,400 ev/s）；E30（Spec `04:102-104` 只有 P95/P99，无 QPS/并发/数据集）；E31（`docs/flink/08:146-156` 7天 count 4,871ms、1年维度 LIKE 约 42s）。

**建议**

- 为每个 API 定义 QPS/并发/数据集，不要把 P95 单独作为 SLO。
- 把现有实测写入 Spec 的“现状基线”，明确 5k–10k/s 目标需要多少 slot/分区/资源；给出容量 BOM。
- 对 7 天/31 天/365 天 count、维度 LIKE、深分页分别定义路由和 SLO，禁止回退 GaussDB 全表扫。
- 增加成本模型（Kafka/ES/GaussDB/OBS/Trino/计算资源）。

### P1-07 外部专业系统清单不完整

**证据：** E33（`TrafficFlowService.java:16-126`、`BrainFlowRankClient.java:22-190` 的 20+ 外部端点）；E32（Portal 直读 Redis Key：`ElectromechanicalConstant.java:14-18,468-479`）；Spec `01:133-134` 仅列视频/AGG，未形成 Provider Catalog。

**建议**

新增 Provider Catalog：系统名、Owner、接口、SLA、认证方式、限流、数据分级、失败降级、是否进入湖仓、是否保留实时调用。

### P1-08 数据保留、PII、跨域共享仍未决，属于生产阻断

**证据：** E37（Spec `05:147-162` OPEN-009 数据保留、OPEN-015 认证拓扑未决）；E35（`application-dev.yml:7,11,15,43,47,60,64,76,80,91-92,145,153,160` 存在明文凭据字段，值不在此复述）。

**建议**

将“数据保留矩阵”和“PII 授权矩阵”作为 Gate 3 的强制交付物；公开仓库凭据必须轮换/外置/Secret Scan。

### P1-09 迁移阶段缺少按域开关、Owner、量化验收和回滚演练

**证据：** Spec `03:218-227`（M0–M5 阶段）与 `04:238-250`（回滚条件）只有原则，没有实际开关、Owner、量化阈值；E03（迁移矩阵不完整）。

**建议**

为每个业务域建立“迁移 Runbook”：开启条件、灰度比例、观察指标、差异阈值、回滚命令、旧链路下线条件、责任人、变更单号。

### P1-10 现有 DWS/MySQL 业务指标未进入 8 类事件模型

**证据：** E19（`DwsEtlService.java:96-131` 的 MySQL 业务表）；E25（Spec 的 8 类来源不包含这些表）；Spec `02:151-164` 8 类来源表清单。

**建议**

- 如果这些指标继续由现有 DWS 提供，明确标注“Legacy DWS，保留至 M5”；
- 如果迁入湖仓，新增来源注册表（MySQL CDC/增量抽取）和 DWD 主题；
- 在迁移矩阵中单列“逃费/稽核/收入/预警”域。

### P1-11 ES 查询引擎默认 `legacy`，Spec 的宽查询主路径未纳入基线

**证据：** E40（`application.yml:319-323` 默认 `traffic.query.engine=legacy`；`:330-337` ES 需 bootstrap/回灌/read alias）；E20（`stats-enabled=false`、`etl.enabled=false`）；E21/E22（bigscreen 裸 JSON）；E31（7天 count 4.9s、1年 LIKE 42s）。

**建议**

- 把 `traffic.query.engine` 的基线、ES bootstrap/backfill/activate、read alias、回退开关写入迁移阶段（G1/G2）；
- 在 Portal 迁移前先完成 ES 数据覆盖率和查询一致性验证；
- 对宽范围/模糊/深分页设置“必须走 ES/Gold”的路由门禁，禁止静默回退 legacy。

---

## 5. P2/P3 问题清单

| ID | 问题 | 影响 | 建议 |
|---|---|---|---|
| P2-01 | DLQ Topic 名称不一致：现状 `trail-invalid-dlq`，Spec 写 `traffic-dlq` | 运维/监控配置对不上 | 以现状为准，或明确更名迁移 |
| P2-02 | “GaussDB”与 PostgreSQL/openGauss/PG19 混用 | 读者误以为生产已验证 GaussDB | 明确目标产品/版本，附 `dbcheck`/CDC 证据 |
| P2-03 | `eventId` 规则未与现状对齐 | 幂等/重放语义歧义 | 明确 `IOTDA:{stateType}:{sourceKey}` 与 v1 的映射；Round2 后改为 sourceSystem 注册问题 |
| P2-04 | `direction` Boolean 到双字段无逐源映射 | 入口/出口/上下行误判 | 增加来源级映射表 |
| P2-05 | `businessDate`/时区/`captureTime` 映射未定义 | 跨日统计偏差 | 明确 Asia/Shanghai、UTC、源时区缺失策略 |
| P2-06 | 来源 Registry 仍是 `StateType` 枚举，非机器可读 | 文档与代码易漂移 | 以枚举为源生成 JSON Registry/Schema |
| P2-07 | Iceberg/Catalog/Trino/Spark 版本未选定 | POC 无法冻结 | 增加版本矩阵与互操作 POC 门禁 |
| P2-08 | Trino 权限/行级过滤未设计 | 分析域越权 | 增加 Ranger/OPA/视图授权方案 |
| P2-09 | Backend L1/L2 + legacy SQL 退出标准缺失 | 永久双轨 | 定义 M5 退出条件和监控 |
| P2-10 | Portal 直读 Redis 的允许清单未定义 | 绕过 API 边界 | 明确“允许直读的兼容 Key”清单和期限 |
| P2-11 | 大屏 180 端点存在 N+1 调用 API 风险 | 页面超时 | BFF 提供按页面聚合的粗粒度接口 |
| P2-12 | 无成本模型/容量 BOM | 预算不可控 | 增加 OBS/Trino/ES/计算成本估算 |
| P2-13 | 文档无变更记录/签署页 | 评审追溯弱 | 增加版本历史、批准人、生效日期 |
| P3-01 | 相对链接/目录大小写问题 | 文档体验 | 统一链接检查 |
| P3-02 | “三仓”与“新增湖仓”表述易混淆 | 读者误解范围 | 明确 As-Is/To-Be |
| P3-03 | 部分示例路径与现有路由命名不一致 | 开发误用 | 以路由清单为准，标注“拟新增” |

---

## 6. 对五份文档的逐篇审核

### 6.1 `01-总体架构设计.md`

**优点**

- 系统边界、SoR、非目标、故障隔离、数据所有权写得很清楚；
- 在线/归档双链路、ES 可重建、Redis 仅缓存、Trino 不进同步路径，这些判断正确；
- 对容量、SLO、安全、部署域有完整框架。

**主要问题**

- 缺少“现状 As-Is 证据表”（具体到 commit、模块、Key、路由、表），建议把本报告第 2 节纳入；
- 未纳入 `ods_raw_event_archive`，导致 Bronze 权威不清（P0-05）；
- Gold 服务层未定义，现有 GaussDB DWS 与 Iceberg Gold 关系不清（P1-01）；
- 外部 Provider Catalog 不完整（P1-07）；
- “GaussDB”命名过于确定，需改为“目标数据库产品/版本待 POC”。

### 6.2 `02-统一事件模型与湖仓数据契约.md`

**优点**

- RawEnvelope/StandardEvent、去重、迟到、修订、维度 SCD2、DQ 规则、Iceberg 布局都比较完整；
- 对 `trailtype`、方向、车牌、坐标系的拆分思路正确；
- 对近似 distinct、金额单位、媒体 URI 的约束正确。

**主要问题**

- 对现状 `TrailTypePolicy`、UPDATE/DELETE 行为判断过时（P0-04）；
- `plateKey` HMAC 与 `cid` 兼容未设计（P0-03）；
- 缺字段级映射与兼容测试（P1-04）；
- 来源 Registry 仍非机器可读（P2-06）；
- 8 类来源未覆盖现有 DWS 的 MySQL 业务表（P1-10）。

### 6.3 `03-digital-brain-portal接口迁移Spec.md`

**优点**

- API 路由表、响应元数据、错误码、迁移阶段、Backend 要求都很有价值；
- “不得用 200 + code=500 静默失败”“404 不熔断”“缓存键含权限范围”等约束正确；
- 双读、灰度、回滚原则正确。

**主要问题**

- 覆盖不足（P0-01）；
- 权限模型未落地（P0-02）；
- 旧 `/api/v1/bigscreen/stats/*` 裸 JSON 与统一 envelope 冲突（P1-03）；
- 新 `/api/v1/portal/metrics/*` 缺 OpenAPI/JSON Schema/分页/错误码细节（P1-04）；
- 未说明现有 `DwsEtlService`/`stats-enabled=false` 的基线（P1-01/P1-02）；
- 缺少按域 Runbook 和量化验收（P1-09）。

### 6.4 `04-生产部署安全与验收Spec.md`

**优点**

- 环境、网络、BOM、容量、SLO、监控、安全、测试、灾备、发布/回滚框架完整；
- 对公开仓库凭据、车牌 PII、导出审计、内部 API 的安全要求正确；
- 对 RPO/RTO、容量“不拍脑袋”的态度正确。

**主要问题**

- SLO 缺 QPS/并发/数据集（P1-06）；
- 容量目标与现有实测未绑定（P1-06）；
- 网络策略与现有 MySQL ETL 矛盾（P1-02）；
- 数据保留/PII 仍为 OPEN（P1-08）；
- 缺实际 IaC/成本/Runbook，当前只是验收框架。

### 6.5 `05-ADR与待决事项.md`

**优点**

- ADR 结构清晰，状态（采纳/待验证/待业务决策）明确；
- OPEN 项和风险登记册覆盖了主要不确定性；
- 责任矩阵和交付工作包有可操作性。

**主要问题**

- ADR-011 需按现有 `TrailTypePolicy` 更新（P0-04）；
- 缺“权威语言实现”“身份/权限传递”“归档权威”“Gold 服务层”“数据保留”等 ADR；
- OPEN 项没有量化阻断条件和完成定义，建议每个 OPEN 增加“关闭证据”。

---

## 7. 生产落地可行性判断

### 7.1 可以直接落地的部分

- API 代理化与契约冻结（M1）；
- Backend 继续用 `TrafficApiClient`，扩展新 DTO/场景超时；
- 现有 Flink/Outbox/CDC/ES 链路的运维治理；
- Portal 单业务域（建议收费或综合大屏）Facade/Provider 改造；
- 现有 `ods_raw_event_archive` 的保留/对账/回放治理。

### 7.2 不能直接落地的部分

- 全量 Portal 迁移（覆盖不足、权限未落地）；
- 新 Portal Metrics API 对外（无用户级 AuthZ）；
- HMAC 替换在线 plateKey（破坏 cid）；
- 直接改变 trailtype/UPDATE/DELETE 语义（影响现网轨迹）；
- 将 Iceberg Bronze 作为唯一原始归档（现有 DB 归档未处理）；
- 以 5k–10k events/s 作为已证明容量（需扩容/POC）；
- 以当前 SLO 作为生产承诺（缺 QPS/数据集/实测）。

### 7.3 建议的分期路线

| Gate | 目标 | 必须产物 | 退出条件 |
|---|---|---|---|
| G0 基线与安全 | 生产版本/配置/凭据/数据源盘点；轮换泄露凭据 | As-Is 清单、Secret 轮换证据、Source Owner 清单 | P0 安全项关闭 |
| G1 契约与权限 | 事件字段映射、指标字典、AuthZ 模型、OpenAPI | 字段映射表、Metric Registry、AuthN/AuthZ Sequence、OpenAPI | P0-01/02/03/04 关闭 |
| G2 湖仓 POC | Iceberg/OBS/Catalog/Trino/Spark、CDC 能力、容量 | POC 报告、HA/备份、成本模型 | P0-05/06、P1-01/06 关闭 |
| G3 Bronze 影子 | Kafka/DB 归档 → Bronze，offset/commit 对账 | Bronze 表、对账报告、故障恢复证据 | 归档权威与回补通过 |
| G4 Silver/Gold | 8 类 DWD、维度 SCD2、Gold 指标、双跑 | DQ 报告、双跑差异、业务签收 | 指标差异达标 |
| G5 Portal 灰度 | 单域 Adapter、shadow read、灰度、回滚 | 迁移 Runbook、灰度记录、回滚演练 | 单域稳定一个业务周期 |
| G6 扩面/清退 | 逐域扩面，旧 Redis/旧 API 下线 | 消费者盘点、下线审批 | 无未解释差异 |

> 不建议把 G2–G4 作为 G5 的硬前置。先做“API 代理 + 契约 + 单域灰度”，可以更早拿到业务反馈，同时让湖仓在独立轨道上 POC。

---

## 8. 对 Spec 的具体修改建议（可直接执行）

1. **新增 As-Is 证据附录**：三仓 commit、模块清单、Portal 452 端点、API 路由清单、8 类来源、现有 Redis Key、现有 DWS 表。
2. **新增 Portal 全量迁移矩阵**：452 端点逐条处置，缺一不可。
3. **新增字段映射表**：RawEnvelope/StandardEvent → v1，逐字段转换/兼容/golden test。
4. **重写 `trailtype` 章节**：引用 `TrailTypePolicy`、`--trail.type.policy`、`TrailTypePolicyTest`；把“冲突未解决”改为“现有可配置策略 + 业务签字”。
5. **新增 `plateKey` 双键 ADR**：在线 `plateGroupKey`/`cid` 不变；湖仓 `plateToken` 独立；keyVersion/双读/反查。
6. **新增归档权威 ADR**：`ods_raw_event_archive` 与 Iceberg Bronze 的权威、回补、保留、下线。
7. **新增权威实现 ADR**：Java `pro-business-api`/RuoYi 为权威；多语言 parity 门禁。
8. **新增身份/权限设计**：Portal BFF → 内部 JWT → API AuthZ；claims schema、org scope、缓存键、越权测试。
9. **新增 Gold 服务层 ADR**：Iceberg Gold vs GaussDB DWS 的权威与物化路径；现有 `dws_*` 迁移/保留。
10. **新增指标字典**：覆盖 180 个大屏端点，含旧公式、单位、分母、distinct、近似标记。
11. **新增 OpenAPI 骨架**：`/api/v1/portal/metrics/*` 的请求/响应/错误码/分页/鉴权。
12. **明确旧路由冻结**：`/api/v1/bigscreen/stats/*` 保持裸 JSON，元数据走 Header 或新版本。
13. **新增 Provider Catalog**：视频/救援/天气/地图/广播/位置/称重/服务区/交警。
14. **新增数据保留与 PII 矩阵**：在线/Kafka/DB 归档/Iceberg/ES/备份，删除与审计。
15. **新增容量 BOM 与成本模型**：Kafka 分区、Flink slot、GaussDB/ES/Redis、OBS、Trino。
16. **新增 SLO 的 QPS/并发/数据集**：每类 API 独立。
17. **新增迁移 Runbook 模板**：开关、Owner、灰度、差异阈值、回滚命令、旧链路下线。
18. **统一 Topic 命名**：`device-raw-data`、`trail-invalid-dlq`、`search-sync-v2-*`；新增 Topic 明确命名规则。
19. **统一数据库命名**：目标产品/版本 + `dbcheck` 证据；不要笼统写 GaussDB。
20. **增加变更记录/签署页**：版本、批准人、生效日期、关联 commit。

---

## 9. 最终审核意见

**结论：有条件通过设计评审，不通过生产实施评审。**

建议项目决策层按以下方式表态：

> 同意 01–05 作为统一架构与迁移设计的基线，同意进入 POC 和详细设计阶段；但不得据此直接启动全量 Portal 迁移或湖仓生产上线。P0-01～P0-06 关闭、G1 契约与权限评审通过、G2 POC 达标后，再批准生产实施。

这套 Spec 最大的价值，是它把“在线/归档隔离、SoR、ES 投影、Redis 缓存、原始事件、对账、灰度、安全”这些容易出错的地方都摆到了桌面上；最大的不足，是它仍然站在“设计者视角”，没有完全落到“当前代码怎么改、哪个接口迁到哪里、权限怎么传、指标怎么对齐”的工程粒度。把上述 20 条修改补齐后，它会是一份质量很高的生产级迁移规格。

---

## 10. 圆桌对抗审核结果（2026-12-10）

- 3 个独立会话：A 架构、B Spec、C 红队；Round 1 独立报告、Round 2 交叉审核、Round 3 v0.2/v0.2.1/v0.2.2 修订与红队复核、Round 4 投票。
- 最终投票：Architecture v0.2.2 = CONDITIONAL（3/3）；Spec v0.2.2 = CONDITIONAL（3/3）。
- 正式结论：**设计基线有条件通过；生产实施不通过；不批准 M1 开发冻结**。
- 关键新增发现：Backend 第二数据面（Kafka/ODS/ES/软删/分区）、`ods_raw_event_archive` 同事务且丢 UPDATE/DELETE、`/base/**` 无用户鉴权、`cid` 依赖首事件到达顺序且进入 ES `_id`、API 27 个无锁 `@Scheduled`、ES 默认 legacy、导出无 API 审批、452 端点仅约 151 条有处置。
- 原报告修正：撤销 P2-03（eventId 已语义对齐）；P1-09 部分修正（Backend 已有 FeatureSwitchService）；P0-04 部分修正（漏引 TrailTypePolicy）；P0-06 降 P1（多语言无生产部署证据）；冷热搬移降 P1/P2（无调用方）；Backend“只读”修正为“第二数据面”。
- 关闭条件 R4-1～R4-5：B4 approvalToken 统一、B6+B3 DDL/缓存键统一、B1+B2 gap/token/DELETE 审计、D-01～D-06 落盘、业务/安全签字。
- 产物：`/workspace/audit/roundtable/round1`～`round4`、`final/consensus.md`、`final/architecture-v0.2.md`、`final/spec-v0.2.md`、`final/roundtable-summary.md`。
