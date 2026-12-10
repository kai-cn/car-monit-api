# A · 架构对抗审核报告：数字大脑 × 车辆监测 × 湖仓统一架构

> 环境重置后重建（等价版本）：保留 6 个 P0、11 个 P1、P2 清单、证据与三个替代方案；部分段落压缩，结论不变。

- 角色：独立会话 A（架构对抗审核员）
- 审核对象：`car-monit-api` 分支 `docs/unified-digital-brain-lakehouse-spec` 的 `docs/unified-platform/README.md`、01–05
- 基线：Portal `dev`（2026-02-06）、Backend `master`（2026-12-04）、API `iot-flink-deepseek`（2026-12-09）
- 日期：2026-12-10

---

## 0. 审核结论

**架构方向正确，但“数据所有权”这一核心前提与三个仓库的实际代码不一致，当前 v0.1 不能作为生产迁移授权。**

Spec 的边界在**设计层**自洽；用 `master` 代码核对后，至少三条事实推翻其前提：

1. **Backend 不是“只读管理端”**：它自己消费 Kafka、写 ODS 分表、写独立 ES 索引、并存在 SoR 软删 Mapper（A-P0-1）。
2. **“在线写入与归档解耦”在现有代码里不成立**：`ods_raw_event_archive` 与 ODS 业务行共用同一 JDBC 事务，且该表无分区、无保留策略（A-P0-2）。
3. **“GaussDB 单表 SoR”不成立**：存在把 SoR 物理搬到无人读取的 `*_archive` 表的代码路径（A-P0-3）。

因此结论比既有审核报告更严格：**不只是“覆盖不全/权限未落地”，而是“Spec 所依赖的 As-Is 事实模型本身需要重写”**。

**建议决策：设计评审“不通过”，返回修订；保留 01 的分层原则、02 的事件契约方向、04 的验收框架作为素材。**

---

## 1. 独立核验方法与可复现命令

```bash
cd /workspace/audit/repos/car-monit-api && git log -1 --format='%H %ad' --date=iso && git diff --name-status origin/iot-flink-deepseek...HEAD
cd /workspace/audit/repos/car-monit-backend && git log -1 --format='%H %ad' --date=iso
cd /workspace && git log -1 --format='%H %ad' --date=iso origin/dev
```

- `事实`：Spec 分支相对基线**只新增 6 个 Markdown，0 代码/DDL/配置**；湖仓部分只能审“设计”。
- `事实`：`grep -rl 'iceberg\|Iceberg' --include='*.java'` 在 API 仓库命中 **0** 个文件；Bronze/Silver/Gold 完全 greenfield。
- `事实`：方法级 HTTP 映射约 423 处；与既有报告 452 的差异来自是否计入方法级 `@RequestMapping`、健康检查与支撑模块。

额外的核验：

```bash
grep -rn "@KafkaListener" BE/ruoyi-system/src/main/java/com/ruoyi/base/kafka/consumer/
grep -rn "zdata_trail_fitting\|snapshot-flow" BE/ruoyi-admin/src/main/resources/application.yml
grep -n "writeBatch(writable)\|connection.commit()" API/.../sink/RawOdsJdbcSink.java
grep -rn "archiveColdData" API --include='*.java'
grep -rn "retention" API/car-monit-flink API/pro-business-api/src/main/resources
```

---

## 2. 与仓库现状符合度

| # | Spec 断言 | 核验结果 | 判定 |
|---|---|---|---|
| 1 | Portal 是 Java8/Spring Boot 2.2.1 多模块，大屏读 Redis+外部统计 API | `kingroad-boot`、`TrafficFlowService`、`BrainFlowRankClient` 存在 | 一致 |
| 2 | Backend `baseUrl` 指向 API，有类型化客户端/熔断 | `BE/ruoyi-admin/.../application.yml:205-207`、`TrafficApiClient` | 一致 |
| 3 | **Backend 不直接查询底层事实库** | Backend 有 Kafka 消费者、ODS Mapper/Service、ES 写入、SoR 软删 Mapper | **不一致（A-P0-1）** |
| 4 | Backend 仅有 Redis 指标缓存 | 实际还有 `snapshot-flow` ES 索引与 `ods-rt-szdn-snapshot-flow` 消费组 | **不一致** |
| 5 | 在线链路与归档链路故障隔离 | 现有 DB 归档与 ODS 同事务、同连接 | **不一致（A-P0-2）** |
| 6 | GaussDB 是在线 SoR，单表 | 存在 `*_archive` 冷热搬移代码 | **部分不一致（A-P0-3）** |
| 7 | ES 是“可重建查询投影” | 默认 `engine=legacy`、`sync=false`、`reconcile=false`、`auto-create=false`；且两套 ES 索引两套写入者 | **不一致（A-P0-5）** |
| 8 | API 可水平多实例部署 | 代码有十余个无分布式锁 `@Scheduled` | **不一致（A-P0-4）** |
| 9 | API 是唯一数据入口 | Go/Python/Rust 实现与 Java 同库同路由，已存在行为分叉 | **不一致（A-P0-6）** |
| 10 | 8 类来源、表名、业务时间列 | `StateType` 与 `docs/flink/01` 对得上 | 一致 |
| 11 | 来源唯一键 `big_id`（FeeStationEnter/Exit） | 代码实际取 `id`/`passid`（`EnvelopeParser.java:270-273`） | 不一致（P1） |
| 12 | `eventId` 建议 `{sourceSystem}:{type}:{key}` | 代码固定前缀 `IOTDA:`（`EnvelopeParser.java:153`） | 字面不一致（P2） |
| 13 | `trailtype` 语义冲突未解决 | `TrailTypePolicy` 已存在且可配置 | 与现状不符 |
| 14 | UPDATE 保留修订 / DELETE tombstone | `EnvelopeParser.java:112-114` 拒绝 DELETE；`:170-172` 仅打 `LEGACY_` 标记 | 与现状冲突 |
| 15 | `plateKey` 为 HMAC | 实际为规范化车牌（`PlateNormalizer`），`cid=md5(plateKey|pointUuid)` | 与现状冲突 |

---

## 3. P0（阻断生产实施）

| ID | 问题 | 关键证据 | 影响 |
|---|---|---|---|
| **A-P0-1** | **Backend 是第二套采集/落库/投影/DDL 运行时，Spec 的“Backend 只经 API”与 master 代码冲突** | `BE/.../SnapshotFlowKafkaConsumerV2.java:43,88-89`（`@Component`+`@KafkaListener`，消费 `ods-rt-szdn-snapshot-flow`）；`:227` 写月分表、`:241` 降级写 `..._addcode`、`:251` 写 ES；`BE/ruoyi-admin/.../application.yml:310-319,342-346,357-359`；`SnapshotFlowElasticsearchService.java:50,64`；`ZdataTrailFittingController.java:36,48,72`、`ZdataTrailTracksController.java:23,32,44`、`CarTrackInfoController.java:46,79,208,311`；`ZdataTrailFittingMapper.xml:86-90`（软删 SoR）；`PartitionMaintenanceTask.java:34-37,48` | 同一业务流水两条采集拓扑、两份物理表、两套 ES、两套分区维护；Spec 单一事实源/入口不成立 |
| **A-P0-2** | **现有原始归档与在线写入同事务、同连接；归档表无分区/无保留期** | `RawOdsJdbcSink.java:239-240`（`writeBatch` 后同一 `connection.commit()`）、`:319-353`（归档 batch 在 ODS batch 后、commit 前）；`PipelineOptions.java:61`（归档默认 true）；`02-trail-tables.sql:77-92`（单表 + `event_id` 主键 + `jsonb`，无 `PARTITION BY`）；`og/12-archive-table.sql:4-6` 自述“普通行存表” | 归档插入失败或膨胀会拖慢/回滚在线 ODS；按 1,000 万条/日不可运维 |
| **A-P0-3** | **SoR 被物理搬移且搬移目标无人读取** | `BillionLevelQueryService.java:52`（`hot-days=180`）、`:179-205`（`INSERT INTO ..._archive SELECT *; DELETE FROM ...`）；`archiveColdData` 无调用方；`progressive_architecture_indexes.sql:146-156` 用 `LIKE ... INCLUDING ALL`（不继承分区，落为普通堆表）；三个目标表无查询代码 | 一旦被调度/端点触发，180 天前轨迹从在线表删除并进入不可查询表，历史查询静默断档 |
| **A-P0-4** | **“API 多实例”与无锁定时任务冲突** | Spec `04:25`；“`TrackTask.java:54,66,84`、`CarTask.java:36-220`、`DwsEtlService.java:47`、`TrafficReconciliationService.java:70`；全仓无调度级分布式锁 | 多实例重复同步/推 ES/重算 DWS；实际只能单副本 |
| **A-P0-5** | **ES 主路径在默认配置下不可用，但 Spec 将 ES/PIT 当宽查询主路径** | `application.yml:323`（`engine=legacy`）、`:351`（`sync.enabled=false`）、`:364-365`（对账关）、`:218,222`（`auto-create/attach-ilm=false`）；Spec `01:228-229`、`04:102,106` | 迁移后仍可能走 legacy 全表查询；P95 无基线；ES 无 bootstrap/回灌门禁 |
| **A-P0-6** | **多语言实现与 Java 同库同路由，且已发生行为分叉** | `car-monit-api-go/internal/handler/common.go:37-40`（实测同一 `/base/snapshotflow/list` 的 total 900→251）；`car-monit-api-go/deploy/k8s.yaml:3-5,15,17`（因无锁强制单副本）；Go/Java 都写 `jl_data01` 并各自同步 ES | “唯一入口”在运行时是多入口；同一请求不同实现返回不同数据范围 |

---

## 4. P1（须在 v0.2 关闭）

| ID | 问题 | 证据 |
|---|---|---|
| A-P1-1 | Kafka retention 与归档 lag 告警阈值无生产基线 | Spec `04:136` 设 30/60/80%，但 `grep retention` 仅命中 Flink checkpoint；compose 168h/升级 24h 非生产值 |
| A-P1-2 | 容量数字内部不自洽 | `01:288` 日均 93–116 条/s、高峰 231–347 条/s；`01:290` 写“2 倍峰值、5 倍突发”；`01:305` 压测 5k–10k/s（日均 43–86 倍） |
| A-P1-3 | Gold 域错配：现有 `dws_*` 与 Iceberg Gold 不是重复而是缺一块 | `DwsEtlService.java:26,98-128`（MySQL 逃费/稽核/收入/预警）；Spec `02:224-234` 只覆盖 traffic/toll/boundary/service-area/incident/device |
| A-P1-4 | Portal 与 API 零集成，M1“代理化”实为从零建联 | Portal 配置只指向外部服务（`PT/kingroad-boot/src/main/resources/application-prod.yml:166`），全仓无 `9902`/`vehicleMonitor`；Portal 无 ES |
| A-P1-5 | RTO/RPO、成本、容量 BOM 空缺 | Spec `04:110,221,93` |
| A-P1-6 | Runbook 只有“要求”，没有内容 | Spec `04:291-293` |
| A-P1-7 | 数据保留/PII 仍为 OPEN，属生产阻断 | `05:154-155` OPEN-008/009 |
| A-P1-8 | 来源字段契约与代码不符 | `EnvelopeParser.java:270-273`（Enter/Exit 用 `id/passid`）；Spec `02:163-164` 写 `big_id` |
| A-P1-9 | API 导出无用户身份/审批、任务不持久 | `ExportTask.java:12`；`ExportTaskService.java:152-163,211-216`；`application.yml:371-375`；`FeatureSwitchService.java:83` 默认关 |
| A-P1-10 | 27 个 `@Scheduled` 无锁，分区维护无单一 Owner | `grep -rn @Scheduled`=27；`TrackTask`/`CarTask`/`DwsEtlService`；`PartitionMaintenanceTask.java:34-37,48` |
| A-P1-11 | 两套 ES 索引无对账，`snapshot-flow` 退役无计划 | API `application.yml:206-210`；Backend `application.yml:342-346`；`SnapshotFlowElasticsearchService.java:50,64,119` |

---

## 5. P2

| ID | 问题 | 证据 |
|---|---|---|
| A-P2-1 | 两套 ES 索引命名并存（`snapshot_flow` vs `snapshot-flow`） | API `application.yml:206`；Backend `application.yml:346` |
| A-P2-2 | `eventId` 固定 `IOTDA:` 前缀，与 `sourceSystem` 注册表字面不一致 | `EnvelopeParser.java:153`；Spec `02:26,49` |
| A-P2-3 | DLQ topic 现状 `trail-invalid-dlq`，Spec 候选 `traffic-dlq` | `PipelineOptions.java:35`；Spec `04:72` |
| A-P2-4 | 硬编码 schema `jl_data01.` 散落 ETL/归档/查询 | `BillionLevelQueryService.java:183-201`、`DwsEtlService.java:26` |
| A-P2-5 | `plateColorCode` 字典依赖 MySQL 且启动/5 分钟刷新 | `application.yml:340-349` |

---

## 6. 替代架构方案

### 方案 A：一期不建湖仓（在线治理优先）

- 做法：GaussDB 分区表 + ES 90 天热查询；`ods_raw_event_archive` 改造为按日分区+保留 180/365 天，作为唯一原始归档；Gold 先用 GaussDB `dws_*` 扩展，Iceberg 推迟二期。
- 取舍：6–9 个月可落地，无需 Catalog/Trino/Spark 运维；缺点是无跨年 ad-hoc、历史重算成本高；风险是 `dws_*` 仍由进程内 ETL 计算，需先解决无锁调度。

### 方案 B：API 代理优先 + Backend 去写化前置（推荐）

- 做法：先冻结 Backend 写权（Kafka 消费、ODS 分表、ES、分区、软删），迁到 API/Flink 或下线；Backend 仅保留管理端读 + `TrafficApiClient`。再让 Portal BFF 接入 API（UUM→内部 JWT）。湖仓独立 POC，不与 Portal 发布耦合。
- 取舍：先消掉双写/双投影；缺点是 Backend 改造面大，需逐条列写路径。

### 方案 C：Bronze 以 DB 归档为权威，Kafka 只作快线

- 做法：Bronze 第一权威是分区化后的 `ods_raw_event_archive`，由批任务导入 Iceberg；Kafka 只承担低延迟在线消费。
- 取舍：回放简单、复用已验证落库链路；缺点是多一跳批延迟、需先解决同事务耦合与分区；不适用于秒级 Bronze 可见性。

> 三方案不互斥：建议 B 为前置、A 为一期、C 为二期 Bronze 落地形态。

---

## 7. 必须关闭的阻断项与 v0.2 修改建议

**阻断项**：① Backend 全部写路径清单与去写化；② 归档分区/异步化、移出在线事务；③ 冻结/删除 `archiveColdData`；④ 调度加锁或拆 worker；⑤ ES 启用门禁（bootstrap→回灌→activate→对账）；⑥ 权威实现 ADR（Java），多语言 parity；⑦ Portal→BFF→API 端到端联调；⑧ RTO/RPO 与数据保留签字。

**v0.2 修改**：新增 As-Is 所有权矩阵；重写 01 §4 为“目标态+现状双写”；01 §5.1 加现有 DB 归档分支；01 §7.1 加 Bronze 权威 ADR；02 §5 修正 Enter/Exit 主键；02 §2 对齐 `eventId`；02 §9 增加逃费/稽核/收入/预警主题或明确 Out of Scope；03 §1 增加 Backend 去写化专项；03 §4 增加身份桥；04 §2.2 修正 MySQL 网络策略；04 §5 增加多实例前提；04 §9 补 RPO/RTO；04 §10 增加 ES 门禁；05 新增权威实现/Backend 去写化/归档权威/调度多实例/Gold 域边界 ADR。

---

## 8. 与既有审核报告的主要分歧

1. **最不同意：把“多语言实现”定为 P0-06，却遗漏“Backend 本身就是第二套采集/落库/ES 投影/DDL 运行时”。** 前者是潜在分叉，后者在当前 master 代码+默认配置下已存在。
2. **“Gold 与现有 DWS 重复”不准确**：现有 `dws_*` 源是 MySQL 逃费/稽核/收入/预警，Spec Gold 覆盖车流/收费/省界/服务区/事件/设备，二者基本不相交；真实风险是 Spec Gold 漏掉这四类。
3. **既有 P0-05 只讨论“选哪份归档”，未指出 `ods_raw_event_archive` 与在线写入同事务、无分区、无保留**；即使选 DB 归档为权威，按当前 DDL/事务也不具备生产资格。
4. **既有报告对 `archiveColdData` / `*_archive` 表只字未提**；这是“GaussDB 单表 SoR”的直接反例。
5. **“评分 6.5/10”偏高**：数据所有权前提被证伪时，“生产落地度 4.0”仍高估。

---

## 9. 备注

- 行号以本次三基线 commit 为准；Spec 分支只新增文档。
- 未连接生产、未执行压测/故障注入；“默认开/关”指 `application.yml` 与注解静态默认，不代表生产 profile。
- 未复述任何数据库、Redis、第三方账号或密钥值。
