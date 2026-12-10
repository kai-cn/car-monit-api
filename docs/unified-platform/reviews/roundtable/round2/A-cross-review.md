# A · Round 2 交叉审核报告

> 环境重置后重建（等价版本）：保留与 B/C 的共识、分歧裁决、最终 P0 清单与自我修正；部分行号引用压缩，结论不变。

- 角色：独立会话 A（架构对抗审核员）
- 输入：`round1/A-architecture-review.md`、`round1/B-spec-review.md`、`round1/C-redteam-review.md`、Spec 01–05、三仓代码
- 日期：2026-12-10

---

## 1. 本轮新增交叉核验

```bash
grep -n "master:" -A4 BE/ruoyi-admin/src/main/resources/application-druid.yml
sed -n '60,100p' BE/ruoyi-quartz/.../PartitionMaintenanceTask.java
sed -n '15,30p' API/car-monit-flink/flink-trail-search-sync/.../BulkRequestBuilder.java
ls API/car-monit-flink/flink-trail-search-sync/src/main/java/com/ruoyi/flink/sync/
grep -n "LOG_RETENTION_HOURS" API/car-monit-flink/deploy/docker-compose.full.yml API/car-monit-flink/scripts/upgrade-stack.sh
```

新增事实：

1. **Backend 基线数据源是 MySQL `carmonitdb`**（`BE/.../application-druid.yml:10`），不是 API 的 GaussDB `jl_data01`。
2. **`PartitionMaintenanceTask` 用 PG 方言**（`CREATE TABLE ... PARTITION OF`、`pg_inherits`、`::regclass`，`:60-100`），对 MySQL 大概率每次失败；不能断言它在维护 SoR 分区。
3. **ES `_id` 确实包含 cid**：`BulkRequestBuilder.docId()` 返回 `logicalName + ":" + primaryKey`，轨迹表主键是 `cid`（`BulkRequestBuilder.java:21-23`；`SearchTables.java:164-165`）。
4. **ES 由 Flink `flink-trail-search-sync` 写入**（`EsBulkSink.java:174-195`），不是只靠 API 的 `traffic.sync.enabled`。
5. **Kafka 保留期有仓库配置**：compose 168h、升级脚本 24h（`docker-compose.full.yml:72`、`upgrade-stack.sh:99`），但无生产值。

---

## 2. 与 B/C 的共识

1. **归档完整性是最大单点风险**：现有归档不保留修订（`event_id` 主键 + `ON CONFLICT DO NOTHING`，`02-trail-tables.sql:78`；`RawOdsJdbcSink.java:126-130`）。
2. **归档写入与在线写入未解耦**：同连接、同事务（`RawOdsJdbcSink.java:238-241,340-352`）。
3. **用户级鉴权缺失**：C 进一步指出 `/base/**` 无鉴权（`InternalEndpointGuardConfig.java:59`），是对既有 P0-02 的必要扩大。
4. **plateKey/HMAC 会破坏 cid 及三处读模型**（`PlateNormalizer.java:69`、`Hashing.java:83-84`、`BulkRequestBuilder.java:21-23`、`RedisLiveTrailSink.java:110`）。
5. **Portal↔API 目前没有集成，M1 实质是新建链路**；B 给出更完整的超时/连接/DTO 缺口。
6. **ES 不是默认主路径**：`traffic.query.engine=legacy`（`application.yml:323`）；但“ES 无数据/不可用”不成立。
7. **指标字典与双跑阈值缺失**：B 估算约 160 条指标语义端点；A 从 Gold 域缺口补充（逃费/稽核/收入/预警）。
8. **迁移开关名与现有 `FeatureSwitchService` 不一致**（`:36,123,152`）。
9. **多语言实现有行为分叉，但“是否生产部署”无证据**：应降 P1 + 部署盘点门禁。

---

## 3. 分歧与回应

### 3.1 C 对 A-P0-3（archiveColdData）

**接受降级：P0→P1。** 事实：`archiveColdData()` 无调用方、无 `@Scheduled`，当前是死代码。但保留：① 三个 `*_archive` 表用 `LIKE ... INCLUDING ALL` 创建，不继承分区（`progressive_architecture_indexes.sql:146-156`）；② 无读路径，启用即静默丢历史。P1 关闭标准应是“删除该能力”。

### 3.2 C 对 A-P0-6（多语言）

**接受降为 P1。** Go/Python 目录体量真实（Go 1,014 文件、Python 565 文件），`car-monit-api-go/deploy/k8s.yaml` 有部署清单；但无证据表明作为生产入口在跑。`common.go:37-40` 的“total 900→251”是历史测试差异，不能证明当前生产分叉。P1 关闭标准：“部署清单 + 路由/权限/总数 parity 门禁”。

### 3.3 C 对 A-P1-2（容量）

**维持 P1，修正表述。** 1,000 万/日 ≈116 条/s；5,000–10,000 条/s 是日均 43–86 倍；相对 2,000–3,000 万/日高峰（231–347 条/s）为 14–43 倍。`01:290` 的“2 倍峰值、5 倍突发”与 `01:305` 的 5k–10k/s 不是同一量纲。C 的实测（600–1,000 ev/s、5,546–6,400 ev/s）应写入现状基线。本条是“容量口径与实测脱节”，P1 合理。

### 3.4 B 对“Backend 双写”的补充

B 的证据（`BigScreenStatsService.java:73-79,94-116` 在 `orgCode` 非空或 api-first 关闭时直查本地库；`03:214` 允许 hybrid legacy）成立，但描述的是**读侧回退到 Backend 本地 MySQL 业务库**（`car_confim_free` 等），与 API 的 GaussDB 事实表不是同一库。

我的 A-P0-1 描述的是**写侧/采集侧**：Backend 消费 `ods-rt-szdn-snapshot-flow` 写 MySQL 月分表、并写独立 ES 索引 `snapshot-flow`（`SnapshotFlowKafkaConsumerV2.java:43,88-89,227,241,251`）。两者应合并为“Backend 是第二数据面”，但证据分开写。

### 3.5 对 B 一处结论的反驳

B §10 称“`cid` 用作 ES `_id` 未找到证据”。**错误**：`BulkRequestBuilder.docId()` 明确返回 `trail + ":" + cid`（`:21-23`），`SearchTables.java:164-165` 也把 `cid` 定为轨迹表主键。C 在此点正确。

### 3.6 对 C 两处表述的限定

- C 的“Kafka 7 天”是仓库 compose/脚本配置事实，不等同生产保留期；但足以证明 Spec 未绑定恢复窗口。
- C 的“Backend 直查事实库”应限定为“直查其本地 MySQL 业务库”；当前配置下与 API 事实库不重叠。

---

## 4. 最终 P0 候选清单（合并去重）

| ID | 问题 | 关键证据 | 为什么 P0 | 关闭标准 |
|---|---|---|---|---|
| **F-P0-1** | 现有归档不能承载 Bronze：同事务、`event_id` 去重丢修订、无分区/无保留、`plate_raw` 明文 | `RawOdsJdbcSink.java:126-130,239-240,319-353`；`02-trail-tables.sql:77-92`；`og/12-archive-table.sql:4-6` | 历史不可重建，归档失败反压在线；明文车牌形成第二份 PII | 独立 append-only Bronze（`event_id+source_version+operation+payload_hash`）、异步写、分区+保留+加密；MVE-1/2 通过 |
| **F-P0-2** | 用户级鉴权缺失，`/base/**`、`/api/v1/portal/**`、`/api/v1/large/sync/**` 无保护 | `InternalEndpointGuardConfig.java:15-26,52-59`；`pro-business-api/pom.xml` 无安全依赖；`TrafficApiHttpClient.java:47-79` | 新接口默认裸奔，现有查询面已无鉴权，共享 token 造成混淆代理 | BFF→短期 JWT→API 验签；`orgCodes` 求交；上述路径全防护；越权/代理/环回测试 |
| **F-P0-3** | `plateKey` HMAC 化会改 cid、ES `_id`、Redis 键，历史轨迹断裂 | `PlateNormalizer.java:69`；`Hashing.java:83-84`；`BulkRequestBuilder.java:21-23`；`RedisLiveTrailSink.java:110`；Spec `02:84,176` | 同车“变成两辆车”，三处读模型同时失效 | 在线 `plateGroupKey/cid` 不变；湖仓独立 `plateToken+keyVersion`；受控映射；双读窗口 |
| **F-P0-4** | “Kafka+CDC/归档可完整重建”未证明 | `docker-compose.full.yml:72`（168h）；`upgrade-stack.sh:99`（24h）；`docs/flink/08:387-392`（`wal_status=lost`）；`02-trail-tables.sql:18-39`（无 version）；`03-indexes.sql:91-92`（cid 仅普通索引） | Bronze/Silver 历史完整性不可证，决定湖仓是否成立 | retention/槽 WAL/最大中断三色表；丢槽 Runbook；`trajectoryId+version` 或声明 Silver 只从事件流重建；三路对账 |
| **F-P0-5** | Backend 是第二数据面：独立消费→MySQL ODS→独立 ES；另有本地业务库读回退 | `SnapshotFlowKafkaConsumerV2.java:43,88-89,227,241,251`；`application.yml:310-319,342-346,357-359`；`BigScreenStatsService.java:73-79,94-116` | “单一数据平面/Backend 只经 API”不成立，两套 ES 无对账 | 数据所有权矩阵+写路径清单；去写化或明确授权；两套 ES 合并/对账；证明与 API SoR 不重叠 |
| **F-P0-6** | 452 端点无全量处置矩阵（约 301 条空白） | `endpoints.csv`/`counts.txt`；Spec `03:41-56,164-179` | 迁移范围、验收、回滚不可定义 | 100% 处置码（数据端点逐条）；CI 校验无空值；空值不得进 M3 |
| **F-P0-7** | 指标字典与双跑阈值缺失，且漏掉逃费/稽核/收入/预警 | Spec `02:224-236`、`03:229,236`；`DwsEtlService.java:98-128`；`TollCloudServiceImpl.java:61-63`；`ServiceCloudServiceImpl.java:70-72` | 无法证明“同口径”，业务不能签收 | metric registry+阈值矩阵+固定样本+业务签字；四类 Legacy 指标单列 |
| **F-P0-8** | 新 metrics API 契约不可执行；旧 bigscreen 裸 JSON 与 envelope 冲突 | Spec `03:85-102,106-146`；`BigScreenStatsV3Controller.java:36-88`；`TrafficApiClient.java:56-64,358-420` | 无法开发/联调/契约测试；改 body 会破坏 Backend | OpenAPI 3.1+schema+分页/错误体/幂等/缓存键/freshness；旧路由冻结、元数据走 Header |

> API 多实例/无锁调度、ES 启用门禁、开关命名、成本/RTO 列为 P1。

---

## 5. 对 v0.2 的修订立场

**必须改**：① 01 §2/§4 重写为 As-Is 数据所有权矩阵；② 新增归档权威 ADR（Kafka/DB/Iceberg；Bronze append-only 复合键）；③ 新增鉴权 ADR（BFF JWT、`/base/**`/`/portal/**`/`/sync/**` 防护、`orgCodes` 求交、缓存 `permVersion`）；④ 02 §6 + ADR：plateKey 双键、cid 不重算；⑤ 04 §9/§5：RTO/RPO 分资产、retention/槽 WAL/最大中断、API 多实例前提。

**可延后**：Iceberg/Trino/Spark POC 与 Gold 物化；多语言 parity；成本模型细化；导出审批/持久化（但全字段导出须与鉴权同批修）。

**替代方案取舍**：采纳 B 的“Backend 去写化”为前置；采纳 C 的三层权威（Kafka/DB/Iceberg）；**撤回 Round1 的“Bronze 以 DB 归档为权威”**（`event_id` 主键+`ON CONFLICT DO NOTHING` 会丢修订）；采纳 API 多实例门禁与 ES 启用门禁，但不得声称“ES 不可用”。

---

## 6. 证据不足/应删除或降级的断言（含自我修正）

| 断言 | 处置 | 理由 |
|---|---|---|
| A-P0-1“同一张表两个写入者/两套分区维护” | 改写为“第二数据面（MySQL ODS+独立 ES）”；删除“同一物理表” | Backend 数据源是 MySQL，非 API GaussDB；分区任务 PG 方言对 MySQL 大概率失败 |
| A-P0-3 冷热搬移 | 降 P1 | 无调用方、无调度 |
| A-P0-5“ES 主路径不可用” | 降 P1 并改写为“查询默认 legacy” | Flink `search-sync` 存在并写 ES |
| A-P0-6 多语言 | 降 P1 | 无生产部署证据 |
| A-P1-1“无任何 retention 基线” | 改为“有 168h/24h 开发配置，但 Spec 未绑定生产恢复窗口” | compose/脚本证据 |
| A-P1-2 倍率 | 修正为 43–86 倍（日均）、14–43 倍（高峰区间） | 复算 |
| B“cid 未进入 ES `_id`” | 删除 | `BulkRequestBuilder.docId` 证伪 |
| C“Kafka 7 天/CDC 丢槽”作为生产事实 | 限定为仓库配置/测试报告 | 非生产实测 |
| C“Backend 直查事实库” | 限定为本地 MySQL 业务库 | 与 API GaussDB 不重叠 |
| Round1“Bronze 以 DB 归档为权威” | 撤回 | 现有表结构丢修订 |

---

## 7. 结论

A/B/C 在**归档、鉴权、plateKey、重建假设**四条上高度一致，应作为 v0.2 硬门禁。最大分歧不在事实，而在定级与边界表述：我修正了 3 条 P0（冷热搬移、ES、多语言），并接受 B 对读侧回退的补充、反驳其对 ES `_id` 的否定。

**投票倾向：CONDITIONAL**——同意作为 v0.2 输入，但 F-P0-1～8 未关闭前，不得宣布“湖仓可生产”、不得开放 `/api/v1/portal/**`、不得按 Spec 做 API 多实例部署。
