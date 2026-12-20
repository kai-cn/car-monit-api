# 统一湖仓 v1 · 代码实现与表结构优化 全面审查报告

> **审查对象**：`kai-cn/car-monit-api` 分支 `docs/unified-lakehouse-v1`（远端没有 `unified-lakehouse-v1` 这个分支，只有 `docs/unified-lakehouse-v1`）
> **HEAD**：`8d1eebc9`（2026-12-16 22:23），本地 `/workspace/car-monit-api`
> **规模（实测）**：Java 380 文件 / 49,619 行；Python 17,766 行（测试另 8,919 行）；Flink 8 模块 / main 29,843 行；DDL 5,417 行；文档 71 MB
> **方法**：文档谱系通读 + 逐模块静态审查 + **实机验证**（Maven 构建与 234 个单测、湖仓 711 个单测、工具链 123 个单测、PostgreSQL 16.16 上的 DDL 复现、JDBC 时区探针、MockMvc 鉴权探针、Flink 归档模块打包检查）。每条结论都给了 `文件:行` 与证据编号（E-1…E-14，见 §0.2 与 `/workspace/audit-evidence/`）。未能实机验证的项在 §6 明确标注。
> **日期**：2026-12-20

---

## 0. 一页结论

**这套仓库的"设计文档 + 门禁脚本"质量在同类项目里属于上限水平（ADR 成体系、审查有反证、基准有 CSV 证据）；问题不在"想得不够"，而在"写的、建的、跑的"是三套东西。**

三个判断：

1. **表结构优化只完成到"基准脚本 + 一张推荐 DDL"，没有接入任何生产链路。** 生产库（`jl_data01`）仍是 11 月 30 日的原始形态：43 列 varchar 大宽表、零分区、几乎没有二级索引；`opt2/` 的紧凑表（轨迹 18 列 / 门架 26 列）与 Flink Sink 的 INSERT 列名、MyBatis 的 resultMap 完全对不上，直接执行会同时打断写入和读取。
2. **代码侧有 3 个必须先修的安全/数据缺陷。** `/api/v1/large/{snapshot,fee,trail,...}` 与 `/api/v1/large/sync/*` 既不在 JWT 白名单也不在内部令牌拦截路径（匿名可翻全省车牌）；导出审批的机构范围只 `setAttribute` 没有人读（批 2 个机构可导全省）；Flink 作业容器没有 `TZ`，而 Sink 用 `Asia/Shanghai` 算分区、用 JVM 默认时区写 `timestamp`。
3. **backlog 的 "20 done / 6 partial" 偏乐观。** 按各自任务卡里的验收语句复核，至少 **T-03、T-04、T-13、T-17** 有"验收语句写得到、代码做不到"的硬缺口，**T-07、T-10** 的交付形态与任务卡不一致；真实完成度约 **14–16 / 26**。

### 0.1 必须先处理的问题（按修复顺序）

| # | 级别 | 问题 | 证据 | 影响 |
|---|---|---|---|---|
| 1 | **P0** | `/api/v1/large/**` 鉴权真空：JWT 只保护 `/base/**`、`/api/v1/portal/**`；内部令牌只拦 `/api/v3/**`、`/api/v1/large/export/**` | [SecurityConfig.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/auth/SecurityConfig.java#L54-L61)、[application.yml](file:///workspace/car-monit-api/pro-business-api/src/main/resources/application.yml#L244-L246)、[InternalEndpointGuardConfig.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/config/InternalEndpointGuardConfig.java#L59)、[LargeScaleQueryController.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/controller/LargeScaleQueryController.java#L70-L115) | 匿名拉全省抓拍/收费/轨迹（含明文车牌），并可触发 `/sync/full` 一年期全量重灌（**E-5**：无令牌 `/api/v1/large/snapshot` 返回 400，已进入控制器） |
| 2 | **P0** | 导出审批的机构范围无人消费：`ATTR_APPROVAL_ORGS` 只写不读，`ExportTaskService.submit()` 没有 scope 参数 | [ExportApprovalFilter.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/v3/export/approval/ExportApprovalFilter.java#L121-L123)、[ExportTaskService.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/service/v3/export/ExportTaskService.java#L117-L205) | 审批单写"仅 2 个机构"，实际导出全省；T-03 的 MVE-3 只测了"有无令牌"（静态证明：`ATTR_APPROVAL_ORGS` 全仓无读取点） |
| 3 | **P0** | 审批闸门可绕过：`protected-paths` 缺 `/api/v1/large/export/submit` | [application.yml](file:///workspace/car-monit-api/pro-business-api/src/main/resources/application.yml#L257-L260) | 只凭内部令牌即可建 full 导出任务（**E-5**：submit 返回 400 而非 403） |
| 4 | **P0** | Flink 写入时区不一致：JM/TM 无 `TZ`（官方镜像默认 UTC），Sink 用 `Asia/Shanghai` 算日界，`Timestamp.from(instant)` 按 JVM 默认时区渲染进 `timestamp without time zone` | [docker-compose.full.yml](file:///workspace/car-monit-api/car-monit-flink/deploy/docker-compose.full.yml#L101-L140)、[TrailFittingJdbcSink.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-job/src/main/java/com/ruoyi/flink/job/sink/TrailFittingJdbcSink.java#L411-L422) | 每天 08:00 前的数据落前一天分区、`entime/extime` 整体偏 8h，且写后不可回滚（**E-6**：同一 Instant 在 UTC/上海两种 JVM 时区下落库值差 8h） |
| 5 | **P0** | `opt2` 表结构与现有读写代码不兼容（列名/列数/类型三处同时变），且无迁移脚本 | [01-flow-tables.sql](file:///workspace/car-monit-api/car-monit-flink/deploy/sql/opt2/01-flow-tables.sql#L15-L42)、[02-trail-tables.sql](file:///workspace/car-monit-api/car-monit-flink/deploy/sql/opt2/02-trail-tables.sql#L16-L38)、[TrailFittingJdbcSink.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-job/src/main/java/com/ruoyi/flink/job/sink/TrailFittingJdbcSink.java#L118-L123)、[ZdataTrailFittingMapper.xml](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/mapper/xml/ZdataTrailFittingMapper.xml#L6-L46) | 直接执行优化 DDL = 写入报"列不存在" + 查询 resultMap 全 null（**E-7** 已复现两条报错） |
| 6 | **P0** | 生产库零分区：dump 中没有任何 `PARTITION BY`（3 处命中全在函数注释里），`v3_*` 分区函数存在但未执行 | [jl_data01-26-11-30.sql](file:///workspace/car-monit-api/docs/jl_data01-26-11-30.sql#L25151-L25174) | 3 天保留、`DROP PARTITION`、冷热分层全部未生效；8 亿行大表仍在靠 DELETE 治理（分区相关行为另见 **E-8/E-10**） |
| 7 | **P1** | Gold/StarRocks 建表语句 key 顺序不合法（`window_end` 夹在 key 之间），`--ddl` 产物建不起来 | [starrocks.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/gold/starrocks.py#L339-L366) | T-13 的"StarRocks materializer"只有半条链路 |
| 8 | **P1** | `assertWritable()`（fencing 回查）零调用方，切面只查本地内存租约 | [LeaderElection.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/scheduler/LeaderElection.java#L107-L131)、[LeaderOnlyAspect.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/scheduler/LeaderOnlyAspect.java#L38) | GC 停顿/网络分区期间旧 leader 仍可写，T-04 的"旧 leader 0 写"只在 kill -9 下成立 |
| 9 | **P1** | Bronze `ingest_id` 用 ULID，不是文档 D-17 定的 `topic:partition:offset`；Flink 侧去重表是 transient LRU，不进 checkpoint | [BronzeRowFactory.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-archive/src/main/java/com/ruoyi/flink/archive/BronzeRowFactory.java#L174)、[ArchiveJob.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-archive/src/main/java/com/ruoyi/flink/archive/ArchiveJob.java#L195-L222)、[03-数据库设计.md](file:///workspace/car-monit-api/docs/unified-platform/v1.0/03-数据库设计.md#L402-L418) | 重启后重放的行 `is_duplicate=false`，Bronze 行数与对账永久对不上 |
| 10 | **P1** | 归档作业契约/DQ 拒绝只进 side output，**没有任何 sink 消费** | [ArchiveJob.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-archive/src/main/java/com/ruoyi/flink/archive/ArchiveJob.java#L118-L119)、[ArchiveJob.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-archive/src/main/java/com/ruoyi/flink/archive/ArchiveJob.java#L240-L247) | 坏数据静默消失，与"fail-closed 进 DLQ"的文档相反 |

### 0.2 实机证据索引

> 原始输出在 `/workspace/audit-evidence/`（e01–e14）。数据库为 **PostgreSQL 16.16**：`PGDG` 的 18.7 包在本沙箱下载停滞，未能安装；分区/唯一约束语义自 PG11 起未变，故 DDL 结论按 16.16 复现，标注为"PG16.16"。openGauss 7 / StarRocks 无可用实例，相关项已标注"未实机"。

| 编号 | 结论 | 复现方式 | 实测结果 |
|---|---|---|---|
| **E-1** | 项目可从公共依赖构建 | `mvn -B -DskipTests package`（经沙箱代理，Maven Central） | **BUILD SUCCESS**，3 模块，1m39s |
| **E-2** | Java 单测全绿（但默认漏跑 4 例） | `mvn -B test`；再 `mvn -pl pro-base-common -DskipTests=false test` | **默认 230 passed / 0 failed**（unified-contract 53 + pro-business-api 177）；`pro-base-common` 的 4 例被根 pom `<skipTests>true</skipTests>` **静默跳过**（日志只打印 `Tests are skipped.`），显式关掉后 **234 passed** |
| **E-3** | 湖仓单测全绿 | `PYTHONPATH=src pytest tests`（Py3.12.15 / pyiceberg 0.12.0 / pyarrow 26.0.1） | **701 passed / 0 failed**（排除 S3 文件）；S3 语义 10 例对 moto 全过 → 合计 **711** |
| **E-4** | 工具链单测全绿 | `pytest tools/unified-platform/tests` | **123 passed / 25s**（依赖可解析时；不配代理会因 `mvn compile` 无超时挂起） |
| **E-5** | `/api/v1/large/**` 鉴权真空 + `/export/submit` 绕过审批 | 临时 MockMvc 探针（外部 IP `203.0.113.9`，跑完即删） | `/api/v1/portal/**` → **401**（对照）｜`/api/v1/large/snapshot` → **400**（进入控制器）｜`/api/v3/export/full` + 内部令牌 → **403**（对照）｜`/api/v1/large/export/submit` + 内部令牌 → **400**（未被审批拦截） |
| **E-6** | 时区错位 | JDBC 探针：同一 `Instant(2026-12-19T17:00:00Z)` 写 `timestamp(6)` | JVM=UTC → 存 `2026-12-19 17:00:00`；JVM=Asia/Shanghai → 存 `2026-12-20 01:00:00`（差 8h，跨日） |
| **E-7** | opt2 与现有读写代码不兼容 | PG16.16 建 opt2 表，执行 Sink 的真实 INSERT 与 MyBatis 的真实 SELECT | `ERROR: column "enaxlecount" ... does not exist`；`ERROR: column t.gantryname does not exist` |
| **E-8** | opt2 主键与按时间分区互斥 | PG16.16 | `ERROR: unique constraint on partitioned table must include all partitioning columns`；改为只给子分区加 PK 后，父表 `ON CONFLICT` → `ERROR: there is no unique or exclusion constraint matching` |
| **E-9** | 去掉 `UNIQUE(cid, extime)` 后允许重复 | PG16.16 | 同 `cid`+`extime` 插入 **2 行成功** |
| **E-10** | 媒体保留期被全局 3 天规则误删 | PG16.16 调 `jl_data01.lh_drop_partitions()` | 6 天前的 `lh_media_object` 分区：无水位时跳过（残留），补 ICEBERG/STARROCKS 水位后 **被删除**；而 `media_online=90`、`opengauss_online=3` |
| **E-11** | Gold 生产入口必抛 `NameError` | monkeypatch `_cfg/build_catalog` 后调 `cmd_gold`（不改仓库代码） | `NameError: name 'os' is not defined`，栈顶 `cli.py:657` |
| **E-12** | 轨迹排序 naive/aware 混比 | 直接执行 `router.py:508` 的排序 lambda | `TypeError: can't compare offset-naive and offset-aware datetimes` |
| **E-13** | StarRocks 建表 SQL key 顺序非法 | `lakehouse starrocks --ddl` 生成真实 SQL | 列序 `window_start, window_end, business_date, …`，但 `PRIMARY KEY (business_date, window_start, …)`（非前缀）；StarRocks 规则要求 key 为列序前缀 |
| **E-14** | 归档作业 jar 是瘦包，不能独立提交 | `mvn -pl flink-trail-archive -am -DskipTests package` 后 `unzip -l` | **BUILD SUCCESS**，产物 51 KB / 31 文件，**`org/apache/iceberg` 0 个类、`org/apache/flink` 0 个类**；`iceberg-flink-runtime` 为 `provided` 且模块无 shade |


---

## 1. 仓库现状核实

### 1.1 实际组成

| 组成 | 路径 | 实测 |
|---|---|---|
| 生产 API | `pro-business-api/` + `pro-base-common/` | Spring Boot 4.1.2 / JDK 21；306 + 55 Java 文件；38 个测试类 / 238 个 `@Test` |
| 契约运行时 | `unified-contract/` | JCS + envelope 校验，19 文件 / 6 测试类 |
| 湖仓基座 | `car-monit-lakehouse/` | 17,766 行；24 模块 + silver/gold/media/query/trino；测试 35 文件 / **701 例实跑通过**（S3 另 10 例） |
| 流处理 | `car-monit-flink/` | 8 模块；main 29,843 行；DDL 3,355 行 |
| 统一 DDL | `docs/unified-platform/v1.0/sql/` + `deploy/sql/unified-platform/` | openGauss 704 行、StarRocks 761 行、Iceberg 449 行；ctl 153 行 |
| 多语言 parity | `car-monit-api-{go,python,cpp,rust,csharp,kotlin}` | 行为兼容验证，非生产 |
| 生产快照 | `docs/jl_data01-26-11-30.sql` | 25,641 行 / 20,346 条 INSERT，**是最有价值的"真实现状"证据** |

### 1.2 任务台账对账（backlog 26 项）

| 任务 | 台账 | 复核结论 | 差异 |
|---|---|---|---|
| T-00 骨架/写域 | done | **成立**：3 个 Maven 模块、CODEOWNERS、NUMBERING.md、write-domains.md 均在 | — |
| T-00b Boot4/JDK21 | done | **成立**：`java.version=21`、Boot 4.1.2、`VehicleTrackFlinkJob` 0 引用 | 根 pom 仍留 `mysql-connector-java.version` 属性（无依赖，P3） |
| T-01 Java 契约 | done | **成立**：JCS/校验器/CLI + 6 个测试类 | 与 Python 的 1 万组双精度对拍未见产物 |
| T-02 身份桥 | done | **部分成立**：验签/JWKS/scope 求交实现质量高；但 `jti` denylist 全仓不存在，UUM `resolve()` 无生产调用方 | MVE-7 的"共享 token 不得当用户 token"仅单测覆盖 |
| T-03 导出审批 | done | **名不副实**：机构范围无人消费 + submit 路径未纳入审批（P0-2/3） | MVE-3 缺"范围收窄"用例 |
| T-04 调度选主 | done | **部分成立**：23 个 `@Scheduled` 全部带 `@LeaderOnly`（实测）；但 `assertWritable()` 零调用 | "写入端 epoch 校验"未落地 |
| T-05 Flink Bronze | partial | **partial 合理**，但比台账更差：DLQ 无消费者、`ingest_id` 语义不符、去重不持久 | 台账未记录后两项 |
| T-06 Secret Scan | done | **成立**：workflow 存在（未在本环境跑） | — |
| T-07 Portal Metrics | done | **部分成立**：代码只有 **10** 个端点，文档/appendix F 写 18；L3–L5 降级从未构造 | 台账已自认"10 端点"，但文档仍写 18 |
| T-08 ES 五步门禁 | done | **基本成立**：单次 `_aliases` 原子切换 + 回滚有测试；`ActivationGate` 在报告缺 counts 时跳过"文档数"门禁 | 门禁可被空报告绕过（P2） |
| T-09 Silver | partial | **partial 合理**，且多两个缺陷：对账不传 `rejected` → 永远红；SCD2 重跑不幂等 | 台账未记录 |
| T-10 媒体 | done | **部分成立**：能力在 Python 侧；`pro-business-api/.../media/` 只有 `package-info.java` | 任务卡写域在 Java，交付在 Python |
| T-11 去写化 | done | 无法在本仓验证（`dws-worker` 在 backend 仓）；本仓零写点成立 | — |
| T-12 三方契约对拍 | done | 未复核（工具链见 §3.4） | — |
| T-13 Gold+SR | done | **部分成立**：Gold 计算/双跑有测试；`starrocks.py` 生成的 DDL key 顺序非法；epoch 门禁 fail-open | 台账"单写者 materializer"只到一半 |
| T-14 指标双跑 | done | 未见反证（fixture 在 `tools/.../fixtures/metrics`） | — |
| T-15 三路对账 | done | **部分成立**：`overflow` 时 `missing` 直接返回 0（静默通过） | 验收语句"未知差异=失败"被绕过 |
| T-16 收费双读 | done | **部分成立**：`asOf/dataCutoff` 直接回显请求 `endTime`，`stale` 永远 false | 降级元数据退化 |
| T-17 Trino 冷查询 | done | **名不副实**：下载 URL 是 `obs.example.com` 占位域名 + 自签 HMAC | 导出下载链路不可用 |
| T-18/T-19/T-20/T-24 | partial | **合理**（待业务签字、待现网压测、待演练、待签字） | — |
| T-21/T-22/T-23 | done | 未见反证（T-23 的 `model_check` 有"能过不能红"问题，见 §3.4） | — |

> 结论：**done 20 项里 6 项存在与验收语句直接冲突的缺口**（T-03/T-07/T-13/T-16/T-17 + T-04 的 fencing）。建议把台账状态改为 `done-with-gap`，否则下一轮 agent 会以"已验收"为前提继续叠加。

---

## 2. 表结构审查（重点）

### 2.1 生产库的真实形态（以 11-30 dump 为准）

| 事实 | 证据 | 与文档的冲突 |
|---|---|---|
| 11 张核心表**全部未分区** | dump 中 `PARTITION BY` 仅 3 处命中，全部在 `v3_create_shadow_partitioned` 的注释/拼串里（[L25151-L25174](file:///workspace/car-monit-api/docs/jl_data01-26-11-30.sql#L25151-L25174)）；`PARTITION OF` 仅 1 处注释 | `03-数据库设计.md` §3.1 写"月分区/日分区"；`5.表结构说明` L30/L68 写"日分区，按 extime" |
| 分区函数存在但未执行 | `v3_create_shadow_partitioned` / `v3_detach_old_partitions` 已建；dump 中无任何 `_v3` / `_pYYYYMM` 关系 | 文档把"有函数"当成"已分区" |
| 门架表 **43 列**，10 个 varchar(128) 码值 + 5 个名称列 + `*unix` 与 `timestamp` 双写 | [L6617-L6670](file:///workspace/car-monit-api/docs/jl_data01-26-11-30.sql#L6617-L6670) | opt2 把它压成 26 列并删掉全部名称列 |
| 生产索引只有 PK/UNIQUE，几乎没有查询索引 | 全库 `CREATE INDEX` 仅 outbox 2 条；ODS/轨迹表只有主键与 2 个唯一约束（[L25503-L25641](file:///workspace/car-monit-api/docs/jl_data01-26-11-30.sql#L25503-L25641)） | `03` §3.3 的索引表（`(platenumber, snapshottime DESC)` 等）在生产不存在 |
| 轨迹点是 **JSON 文本数组**，每个点重复明文字牌 + 字符串经纬度 | [L20236](file:///workspace/car-monit-api/docs/jl_data01-26-11-30.sql#L20236) 样本：`{"captureTime":...,"platenumber":"赣K05828","lon":"118.028922",...}` | 文档声称"plateRaw 不落湖仓"，但在线轨迹逐点存明文车牌 |
| 轨迹表有 `UNIQUE(cid, extime)` | [L25636](file:///workspace/car-monit-api/docs/jl_data01-26-11-30.sql#L25636) | opt2 把它降级为非唯一索引（见 S-04） |
| `lh_*` **14 张表**，13 张无任何代码引用 | `01_opengauss_ddl.sql` 实际 14 张（`grep '^CREATE TABLE'` → 14 个不同表名）；全仓（排除 docs）只有 `ddl_harness.py` 提到它们 | "审计哈希链 + 单写者协议"没有任何写入实现；架构文档与 `spec_lint` 都还写"11 张 DDL 表" |

### 2.2 四套 schema 谱系并存

| 谱系 | 位置 | 门架表列数 | 轨迹表写法 | outbox 表名 | 是否被代码使用 |
|---|---|---|---|---|---|
| **生产实际** | `docs/jl_data01-26-11-30.sql` | 43 | `trailpoints text[]` + `envehicleid` | `search_sync_outbox` | ✅ 读写都用它 |
| **Flink 现有 DDL** | `car-monit-flink/deploy/sql/01~05` | 43 | 同上 | `search_sync_outbox_v2` | ✅ 写入用它 |
| **opt2 优化 DDL** | `deploy/sql/opt2/01~04` | 26 | `trailpoints_bin bytea` + `plate` + `trail_type` | `search_sync_outbox`（13 列，smallint 枚举） | ❌ 无人引用 |
| **统一 v1.4 DDL** | `docs/unified-platform/v1.0/sql/01_opengauss_ddl.sql` | 不涉及 | 只在既有表上加 7 列 | 不涉及 | ❌ 无人引用（只加 `lh_*`） |
| **文档内嵌 DDL** | `03-数据库设计.md` §3/§4、`18-主键与分布式ID设计.md` | `dwd_gantry_capture`（新表） | `event_seq` 主键 | — | ❌ 无任何 DDL 文件落地 |

这五份互相之间至少有三处硬冲突：

1. **列名/列数**：`opt2` 的 `plate/en_station_id/trailpoints_bin/trail_type` vs 生产与 Flink 的 `envehicleid/entollstationid/trailpoints/trailtype`（[opt2/02](file:///workspace/car-monit-api/car-monit-flink/deploy/sql/opt2/02-trail-tables.sql#L16-L38) vs [TrailFittingJdbcSink.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-job/src/main/java/com/ruoyi/flink/job/sink/TrailFittingJdbcSink.java#L118-L123)）。
2. **outbox 三张表**：Spring relay 轮询 `search_sync_outbox`（[OutboxRelayService.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/service/v3/sync/OutboxRelayService.java#L60-L64)），Flink sink 与 CDC relay 写/读 `search_sync_outbox_v2`（[05-outbox-v2.sql](file:///workspace/car-monit-api/car-monit-flink/deploy/sql/05-outbox-v2.sql#L49-L70)、[OutboxRelay.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-cdc/src/main/java/com/ruoyi/flink/cdc/OutboxRelay.java#L89-L90)），`opt2` 又定义了第三份 13 列 `search_sync_outbox`（`status smallint`，与 v2 的 `status varchar` 不兼容）。**优化索引加在第三张表上，等于没加。**
3. **Iceberg 命名空间**：`gen_lake_migrations.py` 硬编码 `lake.silver` / `lake.gold`（[L95/L111](file:///workspace/car-monit-api/car-monit-lakehouse/scripts/gen_lake_migrations.py#L95-L111)），服务运行时用 `lh_silver` / `lh_gold`（[common.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/silver/common.py#L42)、[tables.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/gold/tables.py#L51)）。按 DDL 建表，服务读不到，会报 `lh_silver 下没有任何抓拍表`。

### 2.3 优化方案逐项评价

| 优化项 | 结论 | 依据 | 缺口 |
|---|---|---|---|
| 字段紧凑化（varchar(128) 码值 → smallint/uuid/bytea、成对字段去重） | **成立，收益可信** | 1 亿行 heap `20,559.3 → 12,019.5 MiB`（PG18），openGauss 复现 `20,559.2 → 12,019.2`（差 ≤0.1 MiB）；WAL −33% | 需要一份"码值→smallint"字典的**全量覆盖校验**；缺 `dim_location` 在线覆盖率证据 |
| 经纬度 numeric(9,6) → int ×1e6 | **成立** | 规则写在 [31 号 §2.5](file:///workspace/car-monit-api/docs/flink/31-流水表与轨迹聚合表存储索引优化方案.md#L228-L229) | 未规定取整方式；`float*1e6` 截断会差 1e-6°，建议 `round()` 并写进 codec 契约 |
| 轨迹点 codec v2（delta+varint，26 B/点） | **成立，且额外有合规收益** | 现网每点 JSON ≈ 150–250 B 且含明文字牌；v2 布局不含车牌 | **格式规范只存在于基准脚本** `pg18-flow-opt.py`，Java 侧只有 v1 编解码（[TrailPointCodec.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-common/src/main/java/com/ruoyi/flink/common/codec/TrailPointCodec.java#L1-L9)），无版本协商/双读 |
| 主键 snowflake（29/34 号，6.30× / 16.95×） | **数字可信，但与本方案不对应** | 基准比的是 `uuid-text` vs `snowflake` | `opt2` 的主键是 `big_id`（`'154288684'` 这类**已有顺序**的源 ID），并不是 UUID；把 6.30× 归因到 `big_id bigint` 会高估收益。真正吃这个收益的是 `event_id` / `cid`，而 DDL 里没有 `event_seq` |
| 索引全 ASC、避免 DESC 左端分裂 | **成立** | 32 号微实验 | 与 `03` §3.3 仍写 `DESC` 冲突（文档未同步） |
| BRIN 时间索引（门架表） | **成立** | [opt2/03](file:///workspace/car-monit-api/car-monit-flink/deploy/sql/opt2/03-indexes.sql#L9-L11) `pages_per_range=32` | openGauss 上 BRIN 的收益未单独实测（34 号未覆盖） |
| 列存 HIGH + cbtree 主键 | **成立（仅历史层）** | 39.0 B/行、total −74.1% | 列存不支持 DELETE/唯一约束 → 冷区轨迹重复无法清理（S-04） |
| 少建随机二级索引 | **成立** | openGauss 4 索引写入 19,201 行/s（PG18 的 28%） | 但 `opt2` 仍给 8 张 ODS 表建了 21 个索引/约束（其中 13 个二级索引），`plate,时间` 是随机前导列；与结论自相矛盾，需要用真实查询回放定夺 |

**总体评价**：**方向对、数字硬、落地为零**。当前状态是"基准工程"而不是"表结构改造工程"——缺 4 样东西：迁移脚本（加列/双写/回填/切读）、双读兼容层、码值字典装载、codec 版本协商。

### 2.4 表结构缺陷清单

> 级别：P0 = 直接阻断上线或造成数据错误；P1 = 上线后必然踩；P2 = 口径/维护性问题。

| ID | 级别 | 位置 | 问题 | 影响 |
|---|---|---|---|---|
| **S-01** | P0 | [opt2/02](file:///workspace/car-monit-api/car-monit-flink/deploy/sql/opt2/02-trail-tables.sql#L16-L38) vs [TrailFittingJdbcSink.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-job/src/main/java/com/ruoyi/flink/job/sink/TrailFittingJdbcSink.java#L118-L123) vs [Mapper.xml](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/mapper/xml/ZdataTrailFittingMapper.xml#L6-L46) | opt2 轨迹表 18 列（`plate/en_station_id/trail_type/trailpoints_bin`），写入与读取都是 19 列老名 | 执行 opt2 后写入报列不存在、查询全 null；**无任何迁移/双写代码**（**E-7 已复现**：`column "enaxlecount" does not exist`） |
| **S-02** | P0 | [opt2/03](file:///workspace/car-monit-api/car-monit-flink/deploy/sql/opt2/03-indexes.sql#L9-L11) + [06-cold-hot](file:///workspace/car-monit-api/car-monit-flink/deploy/sql/06-cold-hot-partitions.sql#L58-L67) | `PRIMARY KEY(big_id)` 与"按时间日分区"互斥：分区表唯一约束必须含分区键；06 只在子分区上加 PK，父表无唯一索引 | 要么不能分区（3 天保留无解），要么去掉 PK（幂等无解）；`ON CONFLICT` 在父表直接报错（**E-8 已复现**） |
| **S-03** | P0 | [opt2/02](file:///workspace/car-monit-api/car-monit-flink/deploy/sql/opt2/02-trail-tables.sql#L41-L55)、[05](file:///workspace/car-monit-api/car-monit-flink/deploy/sql/05-outbox-v2.sql#L49-L70)、[OutboxRelayService.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/service/v3/sync/OutboxRelayService.java#L60-L64) | outbox 三份定义、两个 relay、表名/状态类型不一致 | ES 同步链路有一半读的是空表；opt2 的 `WHERE status=0` 部分索引施加不到 v2 |
| **S-04** | P1 | [opt2/03](file:///workspace/car-monit-api/car-monit-flink/deploy/sql/opt2/03-indexes.sql#L52-L56) vs [生产 UNIQUE](file:///workspace/car-monit-api/docs/jl_data01-26-11-30.sql#L25636) | 轨迹表把 `UNIQUE(cid, extime)` 降级为非唯一 `(cid)` | 失去数据库层最后一道防重；冷区列存又不能删，历史补点/回放会产生同 cid 多行（**E-9 已复现**：同 cid+extime 插 2 行成功） |
| **S-05** | P0 | [opt2/01](file:///workspace/car-monit-api/car-monit-flink/deploy/sql/opt2/01-flow-tables.sql#L15-L42) vs [生产 43 列](file:///workspace/car-monit-api/docs/jl_data01-26-11-30.sql#L6617-L6670) vs [Mapper.xml](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/mapper/xml/OdsRtSzdnSnapshotFlowAddcodeMapper.xml#L76-L124) | opt2 删掉 `gantryname/roadname/sectionname/tollname/orgname/orgcode/hexcode/pileno` 等 10+ 列，API 仍在 `WHERE t.gantryname LIKE '%..%'` 并直接回显这些列 | 上线即 10+ 查询 400/空结果（**E-7 已复现**：`column t.gantryname does not exist`）；名称必须改为 join `zdata_location_dict`（1644 行，可支撑，但无改写） |
| **S-06** | P1 | [01_opengauss_ddl.sql](file:///workspace/car-monit-api/docs/unified-platform/v1.0/sql/01_opengauss_ddl.sql#L431-L442) | `lh_export_file` 主键 `(file_id)` 但 `DISTRIBUTE BY HASH(task_id)`，分布键不在主键内 | 分布式 openGauss（目标形态）建表直接失败；单机 harness 会剥离 `DISTRIBUTE BY`，CI 永远发现不了（[ddl_harness.py](file:///workspace/car-monit-api/tools/unified-platform/ddl_harness.py#L88-L91)）。**未实机**：本沙箱无 openGauss 分布式实例，结论依据 openGauss 分布键约束 + harness 剥离行为 |
| **S-07** | P1 | [01_opengauss_ddl.sql](file:///workspace/car-monit-api/docs/unified-platform/v1.0/sql/01_opengauss_ddl.sql#L664-L676) | `lh_source_registry` 种子只有 8 行，且 `source_system` 用 `SERVICE_AREA/WEIGH/TOLL`，契约与代码统一用 `HUAWEI_IOTDA`；缺 GPS/INCIDENT/DEVICE/ETC 4 类 | `event_id={source}:{type}:{key}` 的口径分裂 → 同一事件在 Java/Python 侧得到不同幂等键 |
| **S-08** | P1 | [01_opengauss_ddl.sql](file:///workspace/car-monit-api/docs/unified-platform/v1.0/sql/01_opengauss_ddl.sql#L242-L329) | `lh_drop_partitions` 对 schema 内**所有**日分区套用 `opengauss_online=3 天`；`lh_media_object`（应 90 天）因没有 ICEBERG/STARROCKS 水位永远不删 | 媒体元数据无限增长（设计量级 64 亿行）；保留期"单一事实源"只在两个层生效（**E-10 已复现**：6 天前的 media 分区在补水位后被删，`media_online=90`） |
| **S-09** | P1 | [01_opengauss_ddl.sql](file:///workspace/car-monit-api/docs/unified-platform/v1.0/sql/01_opengauss_ddl.sql#L450-L483) | `lh_query_audit`/`lh_audit_chain_head` 的哈希链协议只写在注释里，全仓无写入方 | "防篡改审计"是纸面能力；`REVOKE UPDATE/DELETE` 保护的是一张空表 |
| **S-10** | P1 | [V2__silver.sql](file:///workspace/car-monit-api/deploy/sql/unified-platform/lake/V2__silver.sql#L6) / [gen_lake_migrations.py](file:///workspace/car-monit-api/car-monit-lakehouse/scripts/gen_lake_migrations.py#L95-L111) | Iceberg DDL 用 `lake.silver`，服务用 `lh_silver` | 按 DDL 初始化后服务找不到表 |
| **S-11** | P1 | [01_opengauss_ddl.sql](file:///workspace/car-monit-api/docs/unified-platform/v1.0/sql/01_opengauss_ddl.sql#L360-L391)、[opt2/01](file:///workspace/car-monit-api/car-monit-flink/deploy/sql/opt2/01-flow-tables.sql#L40-L42) | opt2 删掉 `snappicturepath`，但"可还原"规则没有落到任何视图/函数；`lh_media_object.capture_event_id` 与 ODS 的 `big_id`/`datauuid` 映射未定义 | 历史图片 URL 不可重建；媒体与事件的关联键无契约 |
| **S-12** | P2 | [ctl/V1__baseline.sql](file:///workspace/car-monit-api/deploy/sql/unified-platform/ctl/V1__baseline.sql#L91-L113) vs [01_opengauss_ddl.sql](file:///workspace/car-monit-api/docs/unified-platform/v1.0/sql/01_opengauss_ddl.sql#L399-L442) | 两套导出表（`ctl.export_task` 与 `jl_data01.lh_export_task`），`task_id` 长度 32 vs 40，字段集不同 | 代码只用 `ctl.*`，`lh_export_task` 是死表 |
| **S-13** | P2 | [01_opengauss_ddl.sql](file:///workspace/car-monit-api/docs/unified-platform/v1.0/sql/01_opengauss_ddl.sql#L64-L83) | `lh_retention_config` 自称"渲染结果"，实际只有 9 行且键名与 `platform-model.yaml`（16 键，`gaussdb_days` vs `opengauss_online`）不同；`model_check` 只校验其中 2 项 | 改保留期要同时改 3 个地方 |
| **S-14** | P2 | [01_opengauss_ddl.sql](file:///workspace/car-monit-api/docs/unified-platform/v1.0/sql/01_opengauss_ddl.sql#L295-L326) | PG 分支的正则只匹配 8 位日分区，月分区（`_pYYYYMM`）永不删除 | PG 回归环境审计表无限增长，与 openGauss 行为不一致 |
| **S-15** | P2 | [03-数据库设计.md](file:///workspace/car-monit-api/docs/unified-platform/v1.0/03-数据库设计.md#L334-L350)、[03-数据库设计.md](file:///workspace/car-monit-api/docs/unified-platform/v1.0/03-数据库设计.md#L75-L108)、[03-数据库设计.md](file:///workspace/car-monit-api/docs/unified-platform/v1.0/03-数据库设计.md#L183-L195) | 索引表仍写 `DESC` 与 `platenumber/extollstationid` 老列名；媒体表仍写分区表部分索引（DDL 已删）；`lh_plate_access_log` 内嵌 DDL 无内联分区（违反自家 D-22） | 照文档实现会建表失败或与 opt2 冲突 |
| **S-16** | P2 | [18-主键与分布式ID设计.md](file:///workspace/car-monit-api/docs/unified-platform/v1.0/18-主键与分布式ID设计.md#L88-L103) | 目标表 `jl_data01.dwd_gantry_capture` 没有任何 DDL 落地；文档称"生产 event_id varchar(128)"，生产 ODS 实际无 `event_id` 列 | 迁移目标不明确：是改 `ods_*` 还是新建 `dwd_*` |
| **S-17** | P2 | [03_starrocks_ddl.sql](file:///workspace/car-monit-api/docs/unified-platform/v1.0/sql/03_starrocks_ddl.sql#L76-L92) | 所有表 `PARTITION BY RANGE (business_date) ()` 空分区 + dynamic_partition | 首次建表到 dynamic partition 生效前，INSERT 会失败；需要在 Runbook 里写明"建表后必须先 `ALTER TABLE ADD PARTITION` 或等调度" |

### 2.5 索引 / 分区 / 保留期专项结论

- **索引**：生产"几乎没有索引"→ API 却在做 `LIKE '%车牌%'` 与 20+ 可选条件过滤（[Mapper L76-L132](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/mapper/xml/OdsRtSzdnSnapshotFlowAddcodeMapper.xml#L76-L132)）。这不是"索引没优化好"，而是**索引策略与访问路径从未对齐**：要么按设计走 ES，要么给 ODS 建 `(plate, time)`；当前是两头都没有。
- **分区**：三套方案并存（生产 v3 月分区 13 个月 / 统一 v1.4 日分区 3 天 / Flink 06 冷热+列存）。必须选一套并写死：建议"日分区（3 天热）+ 月历史列存（13 个月）"合并，保留期从 `lh_retention_config` 按表取，而不是全局 3 天。
- **保留期**：`kafka 7d / openGauss 3d / ES 7d / SR 90d+400d / Iceberg 3y` 的数值在 YAML 与 DDL 一致，但**执行侧只有 Iceberg 的维护作业有代码**；openGauss 分区 DROP 依赖外部 DolphinScheduler（仓库内无调度定义），ES ILM 只在文档。
- **约束**：`ods_*` 的 `big_id` 主键在 openGauss 上默认建的是**全局唯一索引**（分区前）；一旦按日分区，必须改成 `(big_id, 时间)`，否则建不出来——这一点 `opt2` 没写，`06` 用"子分区 PK"绕开但牺牲了父表唯一性。

---

## 3. 代码审查

### 3.1 Java 生产 API（`pro-business-api` / `pro-base-common`）

**做得好的（读码确认，建议保留）**

1. JWT 验签顺序正确、`alg` 白名单 `RS256`、`iss/aud/exp/iat/nbf/TTL` 全校验（[Rs256JwtVerifier.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/auth/Rs256JwtVerifier.java#L106-L146)）。
2. JWKS 只接受 `kty=RSA ∧ use=sig ∧ alg=RS256`，未知 `kid` 直接拒，拉取失败 503 而不沿用旧 key。
3. org scope **越界即 403**（不静默裁剪），空集合 403（[OrgScopeGuard.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/auth/OrgScopeGuard.java#L41-L47)）。
4. MyBatis `${}` 全仓 0 命中；Gold 查询的表名/列名/时间列全部白名单化，值走 `?`。
5. ES 切换是**单次 `POST /_aliases`** 原子请求，回滚要求原因/检查人/旧索引存在且幂等。
6. CSV 公式注入防护与下载路径穿越防护都有实现。
7. 23 个 `@Scheduled` 全部带 `@LeaderOnly`（实测），选主语义有 kill -9 接管测试。

**P0/P1 缺陷**

> 其中 J-01/J-03 已用 MockMvc 探针实机验证（E-5），J-02 为静态证明（`ATTR_APPROVAL_ORGS` 全仓无读取点）。

| # | 级别 | 位置 | 失败模式 |
|---|---|---|---|
| J-01 | P0 | [SecurityConfig.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/auth/SecurityConfig.java#L54-L61) + [InternalEndpointGuardConfig.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/config/InternalEndpointGuardConfig.java#L59) | `/api/v1/large/**` 匿名可访问（详见 0.1-1） |
| J-02 | P0 | [ExportApprovalFilter.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/v3/export/approval/ExportApprovalFilter.java#L121-L123) | 审批机构范围无人消费 |
| J-03 | P0 | [application.yml](file:///workspace/car-monit-api/pro-business-api/src/main/resources/application.yml#L257-L260) | `export/submit` 未纳入审批 |
| J-04 | P1 | [ExportApprovalFilter.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/v3/export/approval/ExportApprovalFilter.java#L129-L139) | `intersect()` 把空集合当"不限"，与 fail-closed 相反 |
| J-05 | P1 | [LeaderElection.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/scheduler/LeaderElection.java#L107-L131) | `assertWritable()` 零调用，fencing 只在本地内存 |
| J-06 | P1 | 全仓 | `jti` denylist 不存在，吊销 token 在 300s 内仍可用（与 T-02 交付物不符） |
| J-07 | P1 | [HttpUumClient.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/auth/HttpUumClient.java#L47-L81) | token 缓存只 put 不 remove、无上限，长跑必 OOM |
| J-08 | P1 | [BillionLevelQueryService.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/service/optimization/BillionLevelQueryService.java#L172) | 每次调用 `newFixedThreadPool(2)` 且不 shutdown，线程泄漏 |
| J-09 | P1 | [JdbcGoldMetricsSource.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/portal/adapter/toll/JdbcGoldMetricsSource.java#L100-L109) | `asOf/stale` 回显请求参数，降级元数据失真 |
| J-10 | P1 | [UnifiedQueryService.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/service/optimization/UnifiedQueryService.java#L127-L140) | ES 挂 + MySQL 兜底是 stub → 返回空列表 + 200，正是文档禁止的"失败伪装成空" |
| J-11 | P1 | 全仓 `@Transactional` = **0** | 归档 INSERT+DELETE、DLQ 状态更新都跑在 auto-commit；中断即数据重复/状态不一致 |
| J-12 | P1 | [TollAdapterConfig.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/portal/adapter/toll/TollAdapterConfig.java#L45-L75) | 每请求 `DriverManager.getConnection`，无连接池、无超时 |
| J-13 | P1 | [InternalEndpointGuardConfig.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/config/InternalEndpointGuardConfig.java#L45-L57) | 未配内部令牌时退化为"回环放行"；sidecar/mesh 部署下所有 `/api/v3/**` 运维端点可被任意本机进程调用 |
| J-14 | P1 | [ExportTaskService.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/service/v3/export/ExportTaskService.java#L137-L145) | 时间解析失败静默改成"最近 7 天"，导出窗口与用户输入无关 |
| J-15 | P2 | [PortalMetricsService.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/portal/PortalMetricsService.java#L59-L62) | 缺 scope 返 400，契约写 403，且没有 403 枚举 |
| J-16 | P2 | [MetricsSnapshot.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/portal/MetricsSnapshot.java#L39-L51) | L0–L5 只实现 L0/L1/L2，L3–L5 从未构造 |
| J-17 | P2 | [ActivationGate.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/service/v3/es/cutover/ActivationGate.java#L80) | 报告缺 counts 时整条"文档数"门禁被跳过 |
| J-18 | P2 | [GaussEsConsistencyService.java](file:///workspace/car-monit-api/pro-business-api/src/main/java/com/ruoyi/base/service/optimization/GaussEsConsistencyService.java#L82) | `static SimpleDateFormat` 被多线程共用；每个漂移桶裸起线程 |
| J-19 | P2 | [RetRedisCacheWriter.java](file:///workspace/car-monit-api/pro-base-common/src/main/java/com/ruoyi/common/utils/redis/RetRedisCacheWriter.java#L257-L262) | `KEYS pattern` 全库扫描，阻塞 Redis |
| J-20 | P2 | [application.yml](file:///workspace/car-monit-api/pro-business-api/src/main/resources/application.yml#L44-L46) | 开 `multi-statement-allow` 且关闭 `select-where-alway-true-check`，而旧链路 SQL 只做 `startsWith("select")` 判断 |
| J-21 | P3 | `media/` 只有 `package-info.java` | 媒体能力只在 Python 侧，Java 无实现（与 T-10 写域不符） |
| J-22 | P3 | 三个整文件被注释的类（`SecurityInterceptor` 等） | 死骨架会误导实现者 |

### 3.2 湖仓 Python（`car-monit-lakehouse`）

**实机基线**：`mvn -B test` → unified-contract 53 + pro-business-api 177，**230 passed / 0 failed**；`pro-base-common` 4 例默认被跳过，显式开启后 **234 全绿**（E-2）；湖仓 `pytest` **711 passed**（E-3）；工具链 **123 passed**（E-4）。下面列的是"测试全绿、但用例没覆盖到"的问题。

**做得好的**

1. 先写湖后提交位点（写失败不 commit），有 `CommitFailedException` 测试。
2. Kafka `enable.auto.commit=False` + `commit(asynchronous=False)`，位点在 `on_assign` 里 seek。
3. 写入幂等回查：重试前 refresh + `batch_id` 查快照 summary。
4. AES-256-GCM 每次随机 nonce、密文自描述 `LKE1|keyver|nonce|ct`，密钥环支持版本。
5. DLQ 保真（原始字节整体加密）+ `MultiDeadLetter` 任一失败即阻止位点提交。
6. SCD2 半开区间 `[valid_from, valid_to)` 正确，关旧/插新用同一 `moment`。

**P0/P1 缺陷（已逐条验证）**

| # | 级别 | 位置 | 失败模式 |
|---|---|---|---|
| P-01 | **P0** | [cli.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/cli.py#L657) | `cmd_gold` 用 `os.getenv` 但模块未 `import os`（唯一 `import os` 在 L401 的另一个函数内）→ 生产 `lakehouse gold` 必 `NameError`，**唯一带 epoch fencing 的 Gold 入口不可用**。**E-11 已复现**：`NameError: name 'os' is not defined` |
| P-02 | P1 | [crypto.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/crypto.py#L165-L176) | `PlateTokenizer` 不校验密钥材料可解析，非法密钥 → 每条消息 `CryptoError` → 全量进 DLQ，Bronze 零行而进程健康 |
| P-03 | P1 | [standardize.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/silver/standardize.py#L701) | 优先用 Bronze 的 `plate_token`（对未规范化的 `plateGroupKey` 做 HMAC），仅缺失时才规范化后 HMAC → 同一辆车两个 `plate_key` |
| P-04 | P1 | [router.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/query/router.py#L508) | naive 与 aware datetime 混比 → 含空点位的轨迹查询 500。**E-12 已复现**：`TypeError: can't compare offset-naive and offset-aware datetimes` |
| P-05 | P1 | [router.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/query/router.py#L904-L913) | `1d` 粒度按 UTC 截断，Gold 的 `window_start` 是上海零点 → 日粒度时间点整体前移 16h |
| P-06 | P1 | [dims.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/silver/dims.py#L458-L511) + [cli.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/cli.py#L554) | SCD2 `valid_from` 取墙钟且不传 `now` → 同日重跑维度版本变化 → 指纹不同 → 整分区重写，"重跑幂等"不成立；首轮必然 `DIM_MISS` |
| P-07 | P1 | [starrocks.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/gold/starrocks.py#L339-L366) | `PRIMARY KEY(business_date, window_start, ...)` 与列顺序不符（`window_end` 夹在中间）→ StarRocks 建表报错。**E-13 已生成真实 SQL**（`e13-starrocks-ddl.txt`，全量见 `e09`）；未在 StarRocks 实例上验证（本环境无实例） |
| P-08 | P1 | [pipeline.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/gold/pipeline.py#L266) | 366 天 lookback 全量 `to_pylist()`，6 张表同时驻留 → 生产必 OOM |
| P-09 | P1 | [reconcile.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/silver/reconcile.py#L216-L231) | 声称用 Arrow `count_distinct` 避免 OOM，实际逐 batch `take` 累积；`_silver_counts` 还把全量 event_id 拉成 set |
| P-10 | P1 | [cli.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/cli.py#L611) | `reconcile_silver` 不传 `rejected` → 只要有一天 DQ 拒收，T-15 验收永远红 |
| P-11 | P1 | [metrics.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/metrics.py#L85-L89) | `lakehouse_dedupe_evictions_total` 无 `.inc()`，K8s 告警恒 0 |
| P-12 | P2 | [envelope.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/envelope.py#L52-L53) | 数值时间戳一律按毫秒；秒级时间戳静默变 1970 |
| P-13 | P2 | [dq.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/dq.py#L60-L65) | DQ-001 三条分支不可达（上游已抛 E005），死规则制造"已覆盖"错觉 |
| P-14 | P2 | [standardize.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/silver/standardize.py#L125-L133) | `_as_datetime` 丢弃时区偏移，后续 `ingest_time - event_time` 对 aware 值抛 `TypeError` |
| P-15 | P2 | [availability.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/silver/availability.py#L289) | `actual_samples = len(inside)` 是行数不是分钟数 → 采集完整率可 >1 |
| P-16 | P2 | [pipeline.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/silver/pipeline.py#L252) | `overwrite` 无 `CommitFailedException` 重试（对照 writer.py 有） |
| P-17 | P2 | [compute.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/gold/compute.py#L576-L577) | `if not baseline` 把"基期=0"与"基期缺失"混为一谈 |
| P-18 | P2 | [pipeline.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/gold/pipeline.py#L368-L372) | epoch 门禁 fail-open：`epoch is None` 直接放行，与文档相反 |
| P-19 | P2 | [starrocks.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/gold/starrocks.py#L622-L629) | 空日不写 SR → Iceberg 已删、SR 留旧值，两端永久分叉 |
| P-20 | P2 | [trino/api.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/trino/api.py#L483-L495) | 下载 URL 硬编码 `obs.example.com` + 自签 HMAC，生产不可用 |
| P-21 | P2 | [trino/tasks.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/trino/tasks.py#L195-L203) | 任务存储是单 JSON 文件 + `os.replace`，多 worker 下互相覆盖 |
| P-22 | P2 | [router.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/query/router.py#L426-L436) | 单事件详情顺序扫 6 张 Silver 全表（无时间窗） |
| P-23 | P2 | [router.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/query/router.py#L871-L874) | 先过滤 `is_deleted` 再统计删除数 → `tombstonedRows` 恒 0 |
| P-24 | P2 | [reconcile.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/reconcile.py#L63-L65) | `overflow=True` 时 `missing` 直接返回 0，缺口静默变"通过" |
| P-25 | P2 | [maintenance.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/maintenance.py#L302) | compaction 把整日 Bronze（含密文列）读进内存再整体 overwrite |
| P-26 | P2 | [store_s3.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/media/store_s3.py#L136-L149) | `put()` 是 HEAD-then-PUT 非原子；`put_if_absent` 零调用方 |
| P-27 | P3 | [dlq.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/dlq.py#L60-L64) | 每条坏消息一次 `open/append/close`，故障时二次伤害 |
| P-28 | P3 | [api.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/trino/api.py#L243-L250) | 审批令牌用 `in frozenset` 比较，非常量时间 |

### 3.3 Flink（8 模块）

**做得好的**

1. 10 个算子全部显式 `.uid(...)`，改并行度不破 savepoint。
2. Sink V2 的 `flush(boolean)` 在 barrier 前被调用，尾批窗口已消除。
3. 轨迹 sink 批内按 cid 去重 + `previousExtime` 跨分区删除，正常路径幂等。
4. ES `external_gte` + 写入侧序列发版本 + 429/409 分类，乱序最终收敛。
5. 车牌规范化覆盖全角/颜色码/警学挂港澳使领，非法车牌走 DLQ 而不是 `keyBy(null)`。
6. Debezium 启动闸门（槽不存在/WAL 已回收/LSN 超前）三种危险 fail-fast。
7. ODS sink 自己识别"父表无唯一索引"并降级 DELETE+INSERT，注释到位。

**P0/P1 缺陷**

| # | 级别 | 位置 | 失败模式 |
|---|---|---|---|
| F-01 | **P0** | [docker-compose.full.yml](file:///workspace/car-monit-api/car-monit-flink/deploy/docker-compose.full.yml#L101-L140) + [TrailFittingJdbcSink.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-job/src/main/java/com/ruoyi/flink/job/sink/TrailFittingJdbcSink.java#L411-L422) | 时区不一致（详见 0.1-4） |
| F-02 | **P0** | [ArchiveConfig.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-archive/src/main/java/com/ruoyi/flink/archive/ArchiveConfig.java#L112) + [pom.xml](file:///workspace/car-monit-api/car-monit-flink/flink-trail-archive/pom.xml#L60-L66) | 归档作业三处部署硬伤：① `registry.path` 默认相对路径 `docs/unified-platform/appendix/D-来源注册表.json`，`SourceRegistryLoader` 用 `Files.readAllBytes`（TM 上必 FileNotFound）；② **E-14 实测**：产物 51 KB，Iceberg/Flink 类各 0 个，集群未预置 `iceberg-flink-runtime` 时 `flink run` 必 `NoClassDefFoundError`；③ 提交脚本写死 `/workspace/repo/...` |
| F-03 | P1 | [TrailAggregateFunction.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-job/src/main/java/com/ruoyi/flink/job/function/TrailAggregateFunction.java#L137-L142) | 去重键是裸 `pointUuid`，未按来源命名空间化；8 张表主键各自从 1 起 → 跨来源撞车时静默丢点 |
| F-04 | P1 | [ArchiveJob.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-archive/src/main/java/com/ruoyi/flink/archive/ArchiveJob.java#L118-L119) | DLQ side output 无 sink 消费 |
| F-05 | P1 | [BronzeRowFactory.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-archive/src/main/java/com/ruoyi/flink/archive/BronzeRowFactory.java#L174) | `ingest_id` 是 ULID，不是 `topic:partition:offset` |
| F-06 | P1 | [ArchiveJob.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-archive/src/main/java/com/ruoyi/flink/archive/ArchiveJob.java#L195) | 去重是 transient LRU，不进 checkpoint → 重启后重放行全标 `is_duplicate=false`；`dedupe.ttl-seconds` 未使用 |
| F-07 | P1 | [AmqpConsumer.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-iotda-bridge/src/main/java/com/ruoyi/flink/iotda/AmqpConsumer.java#L122-L162) | `CLIENT_ACKNOWLEDGE` 是累积确认，第 N+1 条成功会把第 N 条失败一起 ack → 丢数 |
| F-08 | P1 | [PipelineOptions.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-common/src/main/java/com/ruoyi/flink/common/config/PipelineOptions.java#L44-L45) | 默认 heap 状态后端 + 30 天 TTL，每车牌 ListState(≤5000 点) + 7 天 dedup 全在堆内，TM 仅 1536m/4 slot |
| F-09 | P1 | [PipelineOptions.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-common/src/main/java/com/ruoyi/flink/common/config/PipelineOptions.java#L88) | `trail.dedup.max-per-key=20000` 是死配置，单 key 无硬上限 |
| F-10 | P1 | [TrailPipelineJob.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-job/src/main/java/com/ruoyi/flink/job/TrailPipelineJob.java#L176-L181) | 屏障对齐 + JDBC sink 同步 commit 在同一条链上，DB 抖动即 checkpoint 超时 → 整作业重启+全量重放 |
| F-11 | P1 | [TableSchema.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-common/src/main/java/com/ruoyi/flink/common/jdbc/TableSchema.java#L519-L527) | openGauss 可删下界取**启动时刻**的 now()-192h 且不刷新；长跑后 DELETE 扫进列存分区 → 整批失败 → 熔断停写 |
| F-12 | P1 | [RawOdsJdbcSink.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-job/src/main/java/com/ruoyi/flink/job/sink/RawOdsJdbcSink.java#L335-L369) | 批内同主键不去重（对照轨迹 sink 有），重发/回放会产生 2 行 |
| F-13 | P1 | [TrailFittingJdbcSink.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-job/src/main/java/com/ruoyi/flink/job/sink/TrailFittingJdbcSink.java#L211-L239) | `resolveColdBoundary` 用 `pg_inherits/pg_class`，openGauss 7 无 `pg_inherits` → 恒返回 null，DELETE 命中列存分区即整批报错 |
| F-14 | P1 | [ArchiveConfig.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-archive/src/main/java/com/ruoyi/flink/archive/ArchiveConfig.java#L107) | Catalog 默认 `in-memory`，漏配即"作业成功但 Bronze 写进内存"，重启全丢且无警告 |
| F-15 | P2 | [OutboxRelay.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-cdc/src/main/java/com/ruoyi/flink/cdc/OutboxRelay.java#L88-L176) | 200 行同事务 + 每行 `send().get(15s)`，事务最长 3000s；`FAILED` 状态无人再扫 |
| F-16 | P2 | 5 个 sink | `implements Sink, SinkWriter` 且 `createWriter` 返回 `this`，二次 init 覆盖连接不关闭旧连接 |
| F-17 | P2 | [EsBulkSink.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-search-sync/src/main/java/com/ruoyi/flink/search/EsBulkSink.java#L221-L225) | bulk 整体 429/503 直接抛异常；单条重试 sleep 累计 31s 越过 checkpoint 预算 |
| F-18 | P2 | [EsHttpClient.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-common/src/main/java/com/ruoyi/flink/common/search/EsHttpClient.java#L140-L172) | 每请求新建连接并 `disconnect()`，禁用 keep-alive |
| F-19 | P2 | [PipelineOptions.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-common/src/main/java/com/ruoyi/flink/common/config/PipelineOptions.java#L54-L58) | JDBC URL 无 `reWriteBatchedInserts=true`，`batch.size=200` 实际 200 次往返 |
| F-20 | P2 | [TrailAggregateFunction.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-job/src/main/java/com/ruoyi/flink/job/function/TrailAggregateFunction.java#L284-L294) | 每个乱序点全量重写 ListState（≤5000 点），乱序率高时 O(n²) |
| F-21 | P2 | [TrailAggregateFunction.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-job/src/main/java/com/ruoyi/flink/job/function/TrailAggregateFunction.java#L352) | 出口轴数读的是入口字段 `enaxlecount`（出口列名是 `axlecount`）→ 永久丢字段 |
| F-22 | P2 | [RedisLiveTrailSink.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-job/src/main/java/com/ruoyi/flink/job/sink/RedisLiveTrailSink.java#L116) | 用点数当 CAS 版本，补点后点数不增 → 新内容被拒，大屏最长 7 天陈旧 |
| F-23 | P2 | [PiiProtector.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-archive/src/main/java/com/ruoyi/flink/archive/PiiProtector.java#L137-L140) | `payload.mode=none` 时 `plate_raw_cipher` 存明文，列名误导且无告警 |
| F-24 | P2 | [ArchiveOffsets.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-archive/src/main/java/com/ruoyi/flink/archive/ArchiveOffsets.java#L122-L145) | 位点合并只回溯 5 个快照，并行度>5 时分区位点会消失 |
| F-25 | P3 | [TrailPipelineJob.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-job/src/main/java/com/ruoyi/flink/job/TrailPipelineJob.java#L111-L117) | `job.watermark.*` 是死配置（下游只用 processing time） |

### 3.4 工具链、契约与 CI 门禁

> 这一节的判断标准只有一条：**这个门禁能不能红**。

| 门禁 | 声称 | 实测/读码结论 |
|---|---|---|
| `mvn -B test`（Java 侧） | 未在文档的门禁清单里 | **默认 230 passed / 0 failed**（unified-contract 53 + pro-business-api 177，`e01`）；**`pro-base-common` 的 4 例被根 pom `<skipTests>true</skipTests>` 静默跳过**（日志只有 `Tests are skipped.`），`-DskipTests=false` 后 234 全绿。新增模块若忘改此属性，会永远"0 测试通过" |
| 湖仓 `pytest tests` | 未在文档的门禁清单里 | **实测 701 passed / 50s**（Py3.12 + pyiceberg 0.12.0 + pyarrow 26；`e02`），S3 语义 10 例对 moto 全过 |
| `spec_lint.py` | PASS，errors=0 | **实测 PASS / errors=0 / warnings=2**；统计 `endpoints=452`、`ddl_tables=11`、`sources=12`、`metric_rules=35`。但 `ddl_tables` 只数 `appendix/E-核心DDL.sql`（[spec_lint.py L641](file:///workspace/car-monit-api/tools/unified-platform/spec_lint.py#L641-L671)），**`v1.0/sql/01_opengauss_ddl.sql` 的 14 张表不在任何 spec 检查里**，只被 `ddl_harness` 语法执行一遍 |
| `gen_contracts.py --check` | 29 产物无漂移 | **实测 `OK 29 个产物与注册表一致`** |
| `gen_migrations.py --check` | E→ctl/lake 单向生成 | **实测 `OK 4 个迁移文件与附录 E 一致`**；但它**只生成 `ctl/*` 与 `lake/V1__bronze.sql`**；V2/V3 由 `gen_lake_migrations.py` 生成，而后者硬编码 `lake.silver/lake.gold`，与服务运行时命名空间不一致（S-10） |
| `model_check.py --check` | 容量/成本/保留期与模型一致 | **能过不能红**：`kafka_ok=False` 只打印"不足"，不进 `errs`；实测输出"Kafka 设计上限 7 天需 50.7 TiB / 裸盘 46.1 TiB → 不足"，紧接着打印"门禁通过"（[model_check.py](file:///workspace/car-monit-api/tools/unified-platform/model_check.py#L288-L318)） |
| `ddl_harness.py` | openGauss 7 + PG18 实跑 | **实测 PG16.16：50 条 DDL、失败 0、12/12 断言通过**（`e10-ddl-harness.txt`；PG16 仅语法冒烟，harness 自己标"低于基线"）。结构性盲区不变：`DISTRIBUTE BY` 被正则剥掉（[L88-L91](file:///workspace/car-monit-api/tools/unified-platform/ddl_harness.py#L88-L91)），分布式约束（S-06）永远测不到；CI 起的 openGauss 7 同样是单机（[unified-platform-spec.yml](file:///workspace/car-monit-api/.github/workflows/unified-platform-spec.yml#L328-L342)） |
| `adr_index.py` / `doc_consistency` | 引用必有定义、索引不过期 | 未单独复核（`spec_lint` 的 C0x 检查已覆盖链接/ADR 计数） |
| `pytest tools/unified-platform/tests` | 58 passed（文档声称） | **实测 123 passed / 25s**（`e03`）。唯一健壮性问题：`test_contract_parity.py` 直接 `subprocess.run(["mvn", ... "compile"])` 且**不设超时**（[L64-L67](file:///workspace/car-monit-api/tools/unified-platform/tests/test_contract_parity.py#L64-L67)）——本环境第一次无代理时该文件 120s 无输出，整轮 18 分钟且 8 例失败；配好代理后 25 秒全过。`shutil.which("mvn")` 只能挡"没装 mvn" |
| `secret-scan.yml` | 假 token 必红 | 未在本环境验证 |
| `unified-platform-spec.yml` | 分支保护只指向一个 gate | 设计合理（避免路径未命中变 skipped） |

**结论**：门禁体系"多而密"，但**至少 4 个关键门禁存在结构性盲区**：`model_check` 的容量（不足仍通过）、`ddl_harness` 的分布式（关键字被剥离）、`gen_migrations` 的命名空间（生成物与服务不一致）、`spec_lint` 的在线 DDL 覆盖（14 张表只数了附录 E 的 11 张）。这四处恰好对应本项目最容易出错的三件事：容量、目标库方言、跨层表名。

---

## 4. 跨切面问题

### 4.1 时区（最高优先）

三处口径不一致：

| 层 | 口径 | 证据 |
|---|---|---|
| Flink 写入 | `Asia/Shanghai` 算日界 + JVM 默认时区写 `timestamp` | [TrailFittingJdbcSink.java](file:///workspace/car-monit-api/car-monit-flink/flink-trail-job/src/main/java/com/ruoyi/flink/job/sink/TrailFittingJdbcSink.java#L411-L422) + compose 无 `TZ`；**E-6 实测差 8h** |
| Python 湖仓 | 归一到 **naive UTC**，`business_date` 再按来源时区算 | [envelope.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/envelope.py#L52-L53)、[normalize.py](file:///workspace/car-monit-api/car-monit-lakehouse/src/lakehouse/normalize.py#L108) |
| 索引文档/StarRocks | `event_time DATETIME(3) '业务时间 UTC'` + `business_date` 上海日期 | [03_starrocks_ddl.sql](file:///workspace/car-monit-api/docs/unified-platform/v1.0/sql/03_starrocks_ddl.sql#L51-L53) |

建议：**统一"存储 UTC、展示/分区按 business_date（上海）"**，并在 JDBC URL 显式 `options=-c TimeZone=UTC`、容器显式 `TZ=Asia/Shanghai` 二选一并写进 Runbook；Flink sink 的 `startOfDay()` 与分区边界必须用同一时区来源，不能一个用 `ZoneId` 一个用 JVM 默认。

### 4.2 标识与幂等

| 标识 | 文档 | 代码 | 风险 |
|---|---|---|---|
| `ingest_id` | `topic:partition:offset`（D-17） | ULID（Java + Python 都是） | 同 offset 重放产生新主键；给出正确性靠 `dedupe_key` |
| `event_id` | `{source}:{type}:{key}` | 各层 source 命名不一致（S-07） | 同一事件跨层不同键 → 去重/对账失效 |
| `cid` | `md5(plate|首点)` | 迟到点后首点前移但 `cid` 不回算 | 重放顺序不同 → 不同 cid |
| `big_id` | 雪花/物理主键 | 源 ID（9 位、表内递增） | 与"雪花 event_seq"方案不对应（§2.3） |

### 4.3 PII / 合规

- 在线轨迹 `trailpoints` **逐点存明文车牌**（生产样本已证实）；`search_sync_outbox.payload` 也含明文车牌与 `track_josn`（[dump L15300+](file:///workspace/car-monit-api/docs/jl_data01-26-11-30.sql#L15300-L15310)）。
- Lakehouse 侧 PII 做得对（HMAC 令牌 + 密文），但**在线层没有同等约束**：`lh_plate_access_log` 与 `lh_query_audit` 是空表（S-09），"查明文车牌必须留痕"没有实现。
- `plate varchar(16)` 足够；但生产 `platenumber varchar(128)` 允许拼接颜色后缀，拆分规则只在 `standardize.py` 里，缺一份字典表/校验。

### 4.4 契约与文档

- 452 端点矩阵、29 契约产物、61+ ADR 都在，但**端点口径三处不同**（appendix F 10 个 / `04-接口设计` 18 个 / 代码 10 个）。
- `03-数据库设计.md` 仍在描述 `dwd_gantry_capture` 与 `event_seq` 目标表，而代码与 DDL 都还是 `ods_*` 与 `big_id`（S-16）。这是新人最容易踩的坑：**读文档会写出不存在的表**。

---

## 5. 修复优先级与验收方式

### P0（本周，未修不得上线）

| # | 动作 | 验收（必须能红） |
|---|---|---|
| 1 | `/api/v1/large/**` 纳入 JWT 或内部令牌（建议 JWT + scope）；`/sync/*` 仅内部令牌 + 显式开关 | 无 token 请求 `/api/v1/large/snapshot` 返回 401；带越界 orgCode 返回 403；`/sync/full` 匿名返回 401 |
| 2 | 审批机构范围真正生效：`submit()` 增加 `orgScopes`，SQL 强制 `org_code IN (...)` | 审批只批 A、B 两个机构，提交 `orgCodes=[A,C]` 返回 403；导出结果 `distinct org_code ⊆ {A,B}` |
| 3 | `export/submit` 加入 `approval.protected-paths` | 无 approvalToken 提交 full 返回 403 |
| 4 | Flink 时区：compose 注入 `TZ`，JDBC 显式时区，启动自检 `SHOW timezone` 与 JVM tz 一致 | 构造 `01:00+08:00` 事件，落库 `extime` 与分区名同日；跨日边界样本 12/12 通过 |
| 5 | **冻结 opt2 上线**：在完成迁移脚本前，把 `deploy/sql/opt2/` 标为 `NOT FOR PROD` | CI 增加一条 grep：生产部署脚本不得引用 opt2 |
| 6 | 生产分区改造：按 31 号五步先做 `zdata_trail_fitting` + 门架表 | 目标日 `information_schema` 可见日分区；`DROP PARTITION` 演练 1 天数据不丢 |

### P1（本波次）

| # | 动作 | 验收 |
|---|---|---|
| 7 | 修 `cli.py` 缺 `import os` | `lakehouse gold --help` 走到 cmd_gold 不抛 `NameError`；`cfg.is_prod` 分支单测 |
| 8 | 修 `starrocks.py` DDL key 顺序 | 生成 DDL 贴到 SR 3.x 能 `CREATE TABLE` 成功（CI 用 SHOW CREATE TABLE 对拍） |
| 9 | `assertWritable()` 接入所有写路径（或至少 materializer/outbox） | 手工把 `ctl.leader_epoch` 改大 → 旧实例写入抛 `StaleLeaderException` |
| 10 | 归档 DLQ 接线 + `ingest_id` 改 `topic:partition:offset` + 去重进 keyed state | 投 3 条坏数据 → DLQ topic 3 条；重放同一 offset → Bronze 行数不变 |
| 11 | Flink 去重键加来源前缀 `stateType:pointUuid` | 构造两来源同 `pointUuid`，两条都入库 |
| 12 | `lh_export_file` 主键改 `(file_id, task_id)` 或分布键改 `file_id` | `ddl_harness` 增加"分布式模式"（不剥 DISTRIBUTE BY）跑通 |
| 13 | `lh_source_registry` 按 appendix D 重灌 12 行 | 脚本比对 `D-来源注册表.json` 与表内容 diff=0 |
| 14 | Bronze/Silver 命名空间统一（`lh_silver` vs `silver`） | 用生成的 DDL 建表后 `lakehouse silver --dry-run` 能找到 16 张表 |
| 15 | `gold` 的 366 天 lookback 改为流式/分批 | 1 亿行样本下 RSS < 8 GiB |
| 16 | Trino 下载改为真 OBS 预签名 | 302 URL 能直接下载且签名可被 OBS 验证 |

### P2（计划内）

- 删掉/标注 13 张无代码引用的 `lh_*` 表；要么实现审计链，要么把 `REVOKE` 文案改成"预留"。
- `model_check` 把 `kafka_ok=False` 变成硬失败（或明确写"这是已知缺口，需签字"）。
- 根 pom `<skipTests>true</skipTests>` 改为 false，或让每个模块显式声明；再加一条门禁统计 surefire 报告的用例数（否则新增模块"0 测试通过"永远看不出来，`pro-base-common` 的 4 例就是这么漏掉的）。
- `test_contract_parity.py` 的 `subprocess.run(["mvn", ...])` 加 `timeout=`，依赖不可达时 `pytest.skip` 而不是挂死。
- 文档去重：`03` §3.3 索引表按 opt2 重写；`lh_plate_access_log` DDL 补内联分区；`18` 号把"生产 event_id"改成"目标 event_id"。
- 清理死配置（`job.watermark.*`、`trail.dedup.max-per-key`、`dedupe.ttl-seconds`）或接线。
- `car-monit-lakehouse/HANDOFF.md` 仍写"156 passed"，实机跑是 **701 passed**（另 S3 10 例）；交接文档已明显滞后，需按当前状态重写。

---

## 6. 审查局限

1. **构建与测试已实机跑通**（E-1～E-4），但有两个环境前提：① 本沙箱默认 `~/.m2/settings.xml` 指向 `maven.aliyun.com`（连接超时），需用 `-s` 覆盖为 Maven Central + 代理；② Python 需 3.12 且 `pip` 需显式 `-i https://pypi.org/simple`（默认镜像缺 pyiceberg 0.12）。这属于环境问题，不是仓库缺陷，但会影响"新环境能否一键复现"。
2. **数据库只有 PostgreSQL 16.16**：PGDG 的 18.7 包在本沙箱下载停滞，未能安装；openGauss 7、StarRocks 无可用实例。因此 S-06（分布键）、S-17（StarRocks 空分区）、P-07（StarRocks key 顺序）仍是**规则级**判断，未在目标引擎上跑过；E-7/E-8/E-9/E-10 的结论基于 PG16.16，分区与唯一约束语义与 18 一致。
3. **S3 用 moto 代替 MinIO**：10 例语义测试全过，但 `IfNoneMatch`、预签名细节与 MinIO 实现可能有差异。
4. **生产 dump 的时效**：`jl_data01-26-11-30.sql` 是 11 月 30 日快照。若 12 月已在生产执行过 `v3_create_shadow_partitioned`，§2.1 的"零分区"结论需以现场 `\d+` 复核；仓库内没有任何执行记录或新 dump 能证明已执行。
5. **未覆盖**：`SysUtilServiceImpl`（2686 行）、`HighPerformanceSyncService`（789 行）只做了定向 grep；`gold/dualrun.py` 后 200 行未逐行审；线程泄漏/OOM 类结论仍是代码级推断（未做长时间运行观测）。
6. **"能红"测试的覆盖度**：230 + 711 + 123 个用例全绿，但 T-03/T-04 缺"范围收窄""fencing 拒绝"用例，T-05 缺"重启后重放"用例——这正是缺陷漏网的原因（E-5 的 400 就是"测试全绿但鉴权没测"的直接证据）。
7. **探针未留在仓库**：E-5 的 MockMvc 探针与 E-6 的 JDBC 探针都放在 `/tmp`，跑完已删；仓库 `git status` 为空。复现脚本见附录。

---

## 附录 A：实机复现命令与证据文件

> 全部原始输出：`/workspace/audit-evidence/`（e01–e14）。

```bash
# ---------- 0) 环境 ----------
# Maven：默认 settings 指向 aliyun（超时），用 Central + 代理覆盖
cat > /tmp/mvn-settings.xml <<'EOF'
<settings><proxies>
 <proxy><id>p1</id><active>true</active><protocol>http</protocol><host>127.0.0.1</host><port>18080</port><nonProxyHosts>localhost|127.0.0.1</nonProxyHosts></proxy>
 <proxy><id>p2</id><active>true</active><protocol>https</protocol><host>127.0.0.1</host><port>18080</port><nonProxyHosts>localhost|127.0.0.1</nonProxyHosts></proxy>
</proxies><mirrors><mirror><id>c</id><mirrorOf>*</mirrorOf><url>https://repo.maven.apache.org/maven2</url></mirror></mirrors></settings>
EOF

# ---------- 1) 构建与单测（E-1/E-2） ----------
mvn -s /tmp/mvn-settings.xml -B -DskipTests package      # BUILD SUCCESS
mvn -s /tmp/mvn-settings.xml -B test                    # 230 passed

# ---------- 2) 湖仓单测（E-3） ----------
python3.12 -m venv /tmp/venv312
/tmp/venv312/bin/pip install -i https://pypi.org/simple   'pyiceberg[pyiceberg-core]>=0.12,<0.13' pyarrow sqlalchemy jsonschema fastjsonschema   fastapi uvicorn prometheus-client orjson cryptography pytest httpx boto3 PyYAML
cd car-monit-lakehouse && PYTHONPATH=src /tmp/venv312/bin/python -m pytest tests -q
# 701 passed（排除 S3）；S3 10 例用 moto：
#   moto_server -p 9100 &
#   MEDIA_S3_ENDPOINT=http://127.0.0.1:9100 pytest tests/test_media_store_s3.py -q  -> 10 passed

# ---------- 3) 工具链门禁（E-4/E-10/E-11） ----------
python3 -m pytest tools/unified-platform/tests -q          # 123 passed
python3 tools/unified-platform/spec_lint.py                # PASS errors=0 warnings=2
python3 tools/unified-platform/gen_contracts.py --check    # OK 29
python3 tools/unified-platform/gen_migrations.py --check   # OK 4
python3 tools/unified-platform/model_check.py --check      # "不足" + "门禁通过"
python3 tools/unified-platform/ddl_harness.py   --dsn "postgresql://lh_test:lhtest123@127.0.0.1:5432/lh_test" --allow-old-engine
# 50 条 DDL / 失败 0 / 12 断言通过

# ---------- 4) 鉴权探针（E-5） ----------
# 临时加 spring-boot-webmvc-test 依赖 + MockMvc 探针，跑完删除并 git checkout pom
mvn -B -pl pro-business-api -am -Dtest=AuditAuthProbeTest test
# [PROBE] GET  /api/v1/portal/**                      -> 401
# [PROBE] GET  /api/v1/large/snapshot                 -> 400
# [PROBE] POST /api/v1/large/export/submit            -> 400（带内部令牌、无审批）
# [PROBE] POST /api/v3/export/full                    -> 403（带内部令牌、无审批）

# ---------- 5) 时区探针（E-6） ----------
javac -cp postgresql-42.7.14.jar -d /tmp/tzcls TzProbe.java
java -Duser.timezone=UTC          -cp /tmp/tzcls:postgresql-42.7.14.jar TzProbe
java -Duser.timezone=Asia/Shanghai -cp /tmp/tzcls:postgresql-42.7.14.jar TzProbe
# UTC -> 2026-12-19 17:00:00 ; Asia/Shanghai -> 2026-12-20 01:00:00

# ---------- 6) 表结构复现（E-7/E-8/E-9） ----------
psql -h 127.0.0.1 -U lh_test -d lh_test -f /tmp/repro_schema.sql
# column "enaxlecount" does not exist
# column t.gantryname does not exist
# unique constraint on partitioned table must include all partitioning columns
# there is no unique or exclusion constraint matching the ON CONFLICT specification
# 同 cid+extime 插 2 行成功（rows=2）

# ---------- 7) 媒体保留期（E-10） ----------
psql -h 127.0.0.1 -U lh_test -d lh_test   # 见 audit-evidence/e07-media-drop.txt
# before=1 -> 无水位 drop 后=1（跳过）-> 补水位 drop 后=0（被删）
# media_online=90 / opengauss_online=3

# ---------- 8) StarRocks DDL（E-13） ----------
cd car-monit-lakehouse && PYTHONPATH=src python -m lakehouse.cli starrocks --ddl
# 列序 window_start, window_end, business_date...
# PRIMARY KEY (business_date, window_start, gantry_id, travel_direction)
```

**证据文件清单**

| 文件 | 内容 |
|---|---|
| `e01-mvn-test.txt` | Java 230 个单测的模块汇总 + BUILD SUCCESS |
| `e02-pytest-lakehouse.txt` | 湖仓 701 例的 tests/failures/errors 计数与运行环境 |
| `e03-pytest-tools.txt` | 工具链 123 passed |
| `e04-auth-probe.txt` | 4 条 HTTP 探针结果（401 / 400 / 400 / 403） |
| `e05-tz-probe.txt` | 同一 Instant 在 UTC / Asia/Shanghai 下的落库值 |
| `e06-schema-repro.sql` / `.txt` | opt2 兼容性、PK+分区、去唯一后的重复插入 |
| `e07-media-drop.txt` | media 分区被 3 天保留期误删的完整 SQL 与会话输出 |
| `e08-gold-nameerror.txt` | `cmd_gold` 的 NameError 栈 |
| `e09-starrocks-ddl.txt` | `lakehouse starrocks --ddl` 的真实产物 |
| `e10-ddl-harness.txt` | 50 条 DDL / 0 失败 / 12 断言 |
| `e11-model-check.txt` | "Kafka 容量不足"与"门禁通过"同屏 |
| `e12-pro-base-common-skip.txt` | `Tests are skipped.` 与 `-DskipTests=false` 后的 4 passed |
| `e13-starrocks-ddl.txt` | StarRocks DDL 的列序与 PRIMARY KEY 对比（节选） |
| `e14-archive-jar.txt` | 归档 jar 的 51 KB / 0 个 Iceberg 类 |
