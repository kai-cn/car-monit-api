# 10. 流水变更 CDC → ES 同步与一致性校验（架构设计与开发 Spec）

- 版本：v0.3.5（v0.3 经六轮独立评审后修订；处置见 [`10-v0.3独立评审与处置.md`](10-v0.3独立评审与处置.md)，本轮修订见 §25）
- 前序：v0.1/v0.2/v0.3 三轮评审；v0.3.1 只修口径与缺陷，不新增范围
- 日期：2026-12-05
- 关联：[`高速公路车辆监测系统-8亿级流水查询-独立架构设计.md`](../高速公路车辆监测系统-8亿级流水查询-独立架构设计.md) §5.2/§6、
  [`00-架构评审与实现决策.md`](00-架构评审与实现决策.md)、[`08-实机全链路与千万级压测报告.md`](08-实机全链路与千万级压测报告.md)
- 范围：变更模拟器、变更捕获（CDC/Outbox）、Kafka 事件契约、同步消费、ES 索引、DB↔ES 一致性校验、部署与验收
- 不在范围：查询 API 改造、ES 查询 DSL、导出链路

---

## 1. 背景、现状与边界

### 1.1 仓库现状（评审后核实，v0.1 此处有误）

| 能力 | 事实 | 位置 |
|---|---|---|
| 已有 Outbox 同步链路 | `OutboxRelayService` 轮询 `search_sync_outbox` → Kafka `search-sync`；`SearchSyncConsumer`（group `search-sync-api`）→ `EsBulkIndexer` | `pro-business-api/.../v3/sync/` |
| 已有 ES 模板 | `snapshot_flow_template.json` / `fee_records_template.json` / `trail_fitting_template.json`，字段名是**物理列风格**（`snapshottime/platenumber/platecolorcode/laneid/pileno`） | `pro-business-api/src/main/resources/es/v3/` |
| 已有对账/死信表 | `search_sync_dlq`（含 13 条 `resolved=false` 真实死信）、`search_sync_reconcile`、`search_sync_checkpoint` | 现网 DDL `docs/jl_data01-26-11-30.sql` |
| 已有写入语义 | `_id = big_id / cid`，**不带 version**；删除不带 version | `EsBulkIndexer` |
| 缺口 | ① 无行级变更捕获（ODS 由外部系统写，改不了写入方）；② 无乱序/重放保护；③ 无 DB↔ES 对账工具；④ 无变更模拟 | — |

**结论：本 Spec 不是"从零建同步"，而是"在不破坏既有链路的前提下，新增 CDC 采集 + 带版本的第二条消费链路（v2）+ 对账 + 变更模拟"。**

### 1.2 本期需求

1. 流水记录变更模拟（车牌纠正、费用调整、轨迹重算、重复清理、迟到插入）；
2. CDC 模块监听 DB 提交日志，捕获 8 类 ODS 流水的增删改；
3. 变更同步到 ES，支持乱序、重复、删除、跨月、部分失败；
4. DB↔ES 一致性校验（定量、可修复）；
5. 2 亿门架数据集上的全链路实测与报告。

### 1.3 与既有链路的关系（新增，评审 B6）

| 维度 | 既有链路（legacy） | 本期 v2 |
|---|---|---|
| Topic | `search-sync` | **`search-sync-v2`** |
| 消费组 | `search-sync-api`（Spring） | `flink-search-sync-v2`（Flink） |
| 索引 | `snapshot-flow-*` / `fee-records-*` / `trail-fitting-*` | **`snapshot-flow-v2-*`** 等（切换时可用 `--index-prefix` 改回 v3 基名，见 02 §9） |
| `_id` | `big_id` / `cid` | **`{logicalTable}:{pk}`** |
| 版本 | 无 | `sourceSeq` + `external_gte` |
| 轨迹事件表 | `search_sync_outbox`（legacy relay 独占） | **`search_sync_outbox_v2`**（v2 relay 独占，sink 双写） |
| DLQ | DB 表 `search_sync_dlq` | Kafka `search-sync-v2-dlq` |
| 对账 | `search_sync_reconcile`（桶计数） | 独立 verifier（count/ids/sample/repair） |

**共存原则**：v2 只写 `*-v2-*` 索引，不碰 legacy topic/索引/表；两套并行运行，用对账结果证明一致后，
再按 §15 切换读别名与 API 配置，最后停 legacy。**禁止两个消费者同时写同一索引**（实测：无版本的
`PUT` 会把 `_version` 在外部版本基础上 +1（实测 200→201），后续合法的较低版本事件全部 409 静默丢弃，版本空间被污染）。

### 1.4 验收标准（可量化，评审 I8 修订）

| 编号 | 验收项 | 阈值 | 测量方法 | 自动化状态（v0.3.5 核对） |
|---|---|---|---|---|
| A1 | 变更可见时延 | P95 ≤10s，P99 ≤30s | 事件 `commitTime` 与 ES `_search` 首次命中时间差；同时输出 `ingestTime` 规避时钟漂移 | ❌ 未自动化（`lag_ms` 只是最近一条 gauge，无 histogram） |
| A2 | 不丢 | 注入 5,000 条变更，最终一致率 100% | `sim_change_log` 计数 vs verifier `ids` 差异 0 | ❌ 未自动化（依赖 A7 的 `ids`） |
| A3 | 幂等 | 同一批事件重投 3 次，文档数/内容不变 | `kafka-consumer-groups --reset-offsets` 重放 | ⚠️ 部分：`EsBulkSinkIT` 覆盖版本收敛，未做「重投 3 次」端到端 |
| A4 | 乱序 | 人为倒序投递同一主键 10 条事件，最终为最大 `sourceSeq` | 单测 + 集成 | ✅ `EsBulkSinkIT`（重放/乱序/新版本三例） |
| A5 | 删除传播 | DELETE 后 404；**等待 70s 后重放旧 INSERT 仍 404** | 集成（覆盖 tombstone GC） | ⚠️ 部分：删除 404 有 IT，70s 重放未自动化（§19 V4 手工实测） |
| A6 | 部分失败 | 1 条 mapping 错误不拖垮 1000 条批次，进 DLQ 且可重放 | 集成 | ⚠️ 部分：400→DLQ 有 IT；「1000 条批次」未构造 |
| A7 | 对账 | 轨迹 963.5 万全量 `ids` 差异 0；注入 100 条漂移全部检出 | verifier 报告 | ❌ 未交付（`consistency` CLI） |
| A8 | 恢复 | 杀作业/ES 重启后 10 分钟内追平 | 集成 | ❌ 未执行 |
| A9 | 可重建 | 2,000 万文档从 0 回灌 ≤30 分钟 | backfill 计时 | ⚠️ 实测 963.5 万 / 25m46s ≈ 6.2k docs/s（单节点、batch=1000）；按此外推 2,000 万需 ≈54 分钟，**≤30 分钟的阈值不成立**，需先调 batch/并发或改阈值 |

> **编号纪律**：本表的 A1–A9 是「验收判据」，`scripts/cdc-acceptance.sh` 里的断言编号是 **C1–C6**（§14.4）。
> v0.3.4 之前两处都用 A1–A6 却指完全不同的东西，导致「A1 已覆盖 ✅」被误读成「P95≤10s 已验过」。
> 现在两套编号互不重叠，且本表逐条标注了自动化状态。

### 1.5 非目标

- 不做跨库强一致；不让 ES 反向覆盖 DB；
- 不在沙箱对 2 亿门架做全量索引（磁盘/堆不允许，见 §11）；
- 不改 legacy 链路代码；v2 切换是部署动作，不是本期代码范围。

---

## 2. 事实与约束（实测）

### 2.1 数据库事实

| 事实 | 影响 |
|---|---|
| 9 张表**无主键** | CDC 依赖唯一索引 + `REPLICA IDENTITY` |
| 8 张 ODS 表有唯一 `big_id`（NOT NULL）；称重表唯一键 `datauuid`（**可空**） | 7 表可用 `USING INDEX`；称重需 `FULL` 或补 `NOT NULL` |
| `prov/station/service/enter` 的 `big_id` 是 **int8 序列**，三表数值区间大量重叠（实测 station 1.7964e15–1.7964e15、service 同区间） | **`_id` 必须带表命名空间**，否则跨表覆盖 |
| `zdata_trail_fitting` 日分区、`cid` 非全局唯一、写入为删+插 | 轨迹走 Outbox，不走 CDC |
| 全部时间列是 `timestamp(6) without time zone` | 契约统一 epoch millis，按 Asia/Shanghai 解释 |
| 现网存在 `snapshottime IS NULL` 的行（36 行，已备份） | 需 `unsyncable` 计数与 `*-unknown` 兜底 |
| 当前 `wal_level=logical`（已改）、`max_wal_senders=10`、`max_replication_slots=10` | CDC 前置已具备 |

### 2.2 环境事实

| 事实 | 影响 |
|---|---|
| cgroup 8GB；PG 191GB 数据、ES 512MB 堆 | 三者不能同时满载；按 §14.3 分阶段执行 |
| 磁盘剩余约 60GB | v2 只索引「轨迹全量 + 收费全量 + 门架 1 天」约 2,000 万文档 |
| ES 8.11.3 单节点已起（security off，测试） | bulk 实测 21k docs/s（1,000 条/批） |
| 已有 Kafka 3.7 / Flink 1.17.2 | 复用 |

### 2.3 GaussDB 兼容性（R1）

逻辑解码能力随版本/部署形态差异大。**上线前必须**在目标库执行 §17.B 能力探测；任一项不满足，
v2 降级为 **Outbox-only**（ODS 由上游改造或由同步工具补写 outbox），契约与消费链路不变。

---

## 3. 架构决策（ADR）

### ADR-01　捕获：ODS 走 CDC，轨迹走 Outbox，统一 v2 契约

| 方案 | 结论 |
|---|---|
| 全量 CDC | 否：轨迹分区表无全局键，解码成本高 |
| 全量 Outbox | 否：ODS 由外部系统写，无法同事务写 outbox |
| **混合（ODS CDC + 轨迹 Outbox）** | **采纳** |

约束下沉到 **(topic, 索引, `_id` 命名空间, 消费组)** 四层，而不是"表"：
同一 `(索引, _id)` 只能有一个写入者；v2 与 legacy 物理隔离（§1.3）。

### ADR-02　传输：`search-sync-v2`，按索引拆 3 个 topic

| Topic | 内容 | 分区 |
|---|---|---|
| `search-sync-v2-flow` | snapshot/prov/station/service/weight | 6 |
| `search-sync-v2-fee` | fee/fee_enter/fee_exit | 3 |
| `search-sync-v2-trail` | trail | 3 |

拆分理由（评审 I3.2）：不同事件源的 `sourceSeq` 不可比，物理隔离避免"同一分区混源"；
同时便于按索引独立扩分区/限流。key = `{table}:{pk}`，同文档有序。

### ADR-03　消费：新增 Flink 作业，不改 legacy Spring 消费者

- v2 独立消费组，checkpoint 管理 offset；legacy 继续跑，互不影响；
- 自研 bulk sink（逐条检查 `items[]`、DLQ、checkpoint flush），不用官方 connector；
- 切换后 legacy 消费者下线，v2 成为唯一写入者（§15）。

### ADR-04　ES：复用既有模板字段，v2 索引 + 读别名

- 索引：`snapshot-flow-v2-YYYYMM`、`fee-records-v2-YYYYMM`、`trail-fitting-v2-YYYYMM`；
- **字段名与既有模板完全一致**（`snapshottime/platenumber/plate_norm/platecolorcode/laneid/pileno/fee(double)`），
  保证切换后 API 查询不用改 DSL；
- 新增字段仅 `source_table`（keyword，区分 5 类抓拍）与 `route_truncated`（boolean）；
- `dynamic: strict`、`gc_deletes: 7d`、`refresh_interval: 5s`、测试 0 副本；
- 迟到数据按业务时间写历史月索引，**不使用写别名**（显式取代 `decisions-v3` D5 的"写别名=当月"）。

### ADR-05　一致性：至少一次 + 外部版本 + 独立对账

- ES 写入/删除均带 `version=sourceSeq, version_type=external_gte`；
- `sourceSeq` 同源单调（CDC=LSN，Outbox=id）；
- 对账不复用同步日志，独立扫描 DB 与 ES。

### ADR-06　变更模拟：DB 侧真实 DML + 审计表

- 只有真实 DML 能同时验证 WAL 解码、索引维护、CDC 位点；
- 测试库白名单 + 专用账号 + 审计表，生产禁用（§9.4）。

---

## 4. 总体架构

```text
 8 类 ODS 流水 ──► GaussDB/PG ──WAL(pgoutput)──► cdc-capture(Debezium)──┐
                                                                        │
 Flink 轨迹作业 ──► zdata_trail_fitting ──同事务──► search_sync_outbox_v2 ─┤ outbox-relay-v2
                                                                        ▼
                                                     Kafka: search-sync-v2-{flow,fee,trail}
                                                                        │
                                                          Flink: search-sync-v2-job
                                                                        │
                                                     ┌──────────────────┴─────────┐
                                                     ▼                            ▼
                                                ES Bulk Sink                 DLQ topic
                                                     │
                                                     ▼
                                    Elasticsearch（*-v2-YYYYMM + *-v2-read）
                                                     │
                                    consistency-verifier（count/ids/sample/repair）
```

部署单元：

| 单元 | 形态 | 说明 |
|---|---|---|
| `flink-trail-cdc` | 独立 Java 进程 | Debezium Embedded + Kafka Producer；1 副本 |
| `flink-trail-search-sync` | Flink 作业 | 3 个 source（按 topic），并行度 2–4 |
| `consistency-verifier` | CLI（`flink-trail-tools`） | 不常驻 |
| `mutation-simulator` | CLI（`flink-trail-simulator mutate`） | 测试专用 |
| `es-backfill` | CLI（`flink-trail-tools`） | 首次/重建 |

---

## 5. 数据契约

### 5.1 ChangeEvent v2

```json
{
  "schemaVersion": 2,
  "eventId": "cdc:snapshot:146512345678:1",
  "source": "cdc",
  "table": "snapshot",
  "operation": "UPDATE",
  "primaryKey": "G003544015003020261205102300001",
  "eventTime": "2026-12-05T10:23:00.123+08:00",
  "eventTimeMillis": 1796456580123,
  "commitTime": "2026-12-05T10:23:01.456+08:00",
  "sourceSeq": 146512345678,
  "payload": {"big_id": "...", "snapshottime": 1796456580123, "...": "..."}
}
```

| 字段 | 说明 |
|---|---|
| `table` | 逻辑表：`snapshot/fee/trail/prov/station/service/weight/fee_enter/fee_exit` |
| `operation` | `INSERT/UPDATE/DELETE` |
| `eventTimeMillis` | **权威**业务时间，epoch millis（Asia/Shanghai 解释 DB timestamp） |
| `sourceSeq` | 版本号；CDC=WAL LSN（long），Outbox=outbox.id |
| `payload` | 目标文档（字段名与既有模板一致）；DELETE 为 null |

`eventTime` 字符串仅用于排障，消费端只读 `eventTimeMillis`（评审 B4）。

> v0.2 的 `previousEventTimeMillis` 已删除：实测 `REPLICA IDENTITY USING INDEX` 下 UPDATE 事件**没有 old tuple**，
> DELETE 的 old tuple 只有主键，旧业务时间在 pgoutput 层不可得（评审 B2）。删除路由改 §5.2 的有界多月删除。

### 5.2 顺序、去重、版本与墓碑

1. Kafka key=`table:pk`，同文档同分区有序；
2. **不维护去重状态**：同分区有序，重放重复由 ES 版本吸收。2 亿 key 的 `ValueState` 需 10GB+，
   与 8GB 沙箱冲突（评审 ⑮）；去掉状态后 TM 1.5GB 足够；
3. ES `version=sourceSeq, version_type=external_gte`；
   **`sourceSeq` 的分配点固定在「写入侧」**，两腿一致：
   - CDC 腿：Debezium `source.lsn` 派生（同一条 WAL 记录恒定，重放不变）；
   - 轨迹腿（outbox）：`search_sync_outbox_v2.version` 列的 `DEFAULT nextval(version_seq)`，
     在**插入 outbox 的同一事务里**取号，relay 只读透传。

   为什么不在 relay 发送时取号（v0.3.3 之前的写法，复审 I-1）：relay 用 `FOR UPDATE SKIP LOCKED`
   把一批行切给多个实例，**取号顺序与发送顺序无关**，同一 pk 的 id=6 可能拿到比 id=5 更小的版本，
   结果旧内容覆盖新内容。

   **同一 pk 的单调性实际由两件事共同保证，序列只是其中之一**：
   - 序列给出全局单调的号，且独立于 outbox 表，`TRUNCATE`/`DROP TABLE` 都不会让它回退
     （只有显式 `DROP SEQUENCE` 才会，见 §15）；
   - 同一 pk 的写入由 sink 的 `DELETE FROM zdata_trail_fitting WHERE cid=? AND extime ∈ [..)`
     行锁串行化——**行不存在（首次插入）时该 DELETE 不加锁**，所以严格说「版本序 == 提交序」
     依赖的是这把行锁，不是序列（`nextval` 是语句执行序，不是提交序）。
     后续若把写入改成 upsert 或去掉这把锁，必须重新论证顺序保证。

   序列起点 `1e14` 高于历史 `epoch*10^12+id`（epoch 是代际计数器，不是 Unix 时间戳）
   可能达到的 2e12 量级，升级不倒退。
4. **删除路由（评审 B2）**：`USING INDEX` 下 pgoutput 的 DELETE old tuple 只有主键
   （实测：43 列中仅 `big_id` 有值，`snapshottime` 为 null），拿不到旧月份。因此 DELETE 采用
   **有界多月删除**：作业启动时从读别名解析该表所有月索引并缓存，删除时对每个索引各发一条同版本
   delete，`404`/`index_not_found` 视为成功。删除是低频操作，成本 ≈「该前缀下已存在的月索引数」个 bulk item（36 个月上限 36 条）。
   **不能给不存在的月索引发 delete**：ES 会返回 404，但顺手把该索引创建出来（0 文档、动态 mapping），
   于是绕过模板/ILM 记账，之后写入落到无模板索引上 `dynamic:strict` 失效——v0.3.5 已去掉「无条件补当月索引」；**索引枚举必须用 `GET /{prefix}-*/_alias`（按索引名匹配），不能用 `GET /_alias/{prefix}-*`（按别名匹配）**——实测后者会漏掉 bulk 自动创建、尚未挂别名的历史月索引，导致删除漏与对账漏；
5. **业务时间不可变（评审 B2）**：`USING INDEX` 下 UPDATE 事件**没有 old tuple**（实测 `no-old-tuple`），
   无法检测时间变化。8 张 CDC 表统一加触发器禁止 UPDATE 业务时间列（§6.2）；迟到数据用 INSERT；
6. **墓碑**：`gc_deletes=7d`，Kafka 保留 ≤7 天；超过 7 天的重放不允许。A5b 验证 forcemerge 后仍 404；
7. `sourceSeq` 跨源不可比：v2 按 topic 隔离源，禁止同索引混源。

### 5.3 表 → 索引 / `_id` / 事件源（评审 B1）

| 逻辑表 | 物理表 | 业务时间列 | `_id` | 索引 | 源 |
|---|---|---|---|---|---|
| `snapshot` | `ods_rt_szdn_snapshot_flow_addcode` | `snapshottime` | `snapshot:{big_id}` | `snapshot-flow-v2-*` | CDC |
| `prov` | `..._provcapture_addcode` | `headcapturetime` | `prov:{big_id}` | `snapshot-flow-v2-*` | CDC |
| `station` | `..._stationcapture_addcode` | `snapshottime` | `station:{big_id}` | `snapshot-flow-v2-*` | CDC |
| `service` | `ods_cxzt_fwqclls` | `crosstime` | `service:{big_id}` | `snapshot-flow-v2-*` | CDC |
| `weight` | `..._weight_newstructure` | `checkTime` | `weight:{datauuid}` | `snapshot-flow-v2-*` | CDC |
| `fee` | `ods_lwzxsfsj_fee_records_01` | `transtime` | `fee:{big_id}` | `fee-records-v2-*` | CDC |
| `fee_enter` | `..._fee_station_enter_01` | `entime` | `fee_enter:{big_id}` | `fee-records-v2-*` | CDC |
| `fee_exit` | `..._fee_station_exit_01` | `extime` | `fee_exit:{big_id}` | `fee-records-v2-*` | CDC |
| `trail` | `zdata_trail_fitting` | `extime` | `trail:{cid}`（backfill 按 cid 去重取最新 `extime`；verifier 用 `DISTINCT cid`） | `trail-fitting-v2-*` | **Outbox v2** |

`_id` 带表前缀是**硬要求**：`prov/station/service` 的 `big_id` 实测落在同一数值区间。

### 5.4 投影矩阵（评审 §4.1：9 张表列名不同）

| 逻辑表 | 车牌列 → `platenumber` | 时间列 → `snapshottime`/`transtime` | 其他映射 |
|---|---|---|---|
| snapshot | `platenumber` | `snapshottime` | 原样：`platecolorcode/laneid/pileno/orgcode/gantrycode/...` |
| prov | `platenumber` | `headcapturetime` | `gantryid → gantrycode`；`platecolorcode` 原样 |
| station | `platenumber` | `snapshottime` | `tollcode/orgcode/laneid/datasource` |
| service | `plateno → platenumber` | `crosstime` | `servicename → gantryname` |
| weight | `plateNo → platenumber` | `checkTime` | `plateColorCode`：纯数字 → `platecolorcode`(short)；非数字 → `platecolor`(keyword)，二者不混用；`vehicleTypeCode` 实测全为非数值（X9/X30/X31/X11/X20），映射到 `vehicletypecode`(keyword)，**不得塞 `cartypecode`(short)**，否则逐条静默丢弃 |
| fee | `vehicleplate` | `transtime` | `plate_core/plate_color_code/plate_raw` 由解析器生成 |
| fee_enter | `vehicleid` | `entime` | `entollstationid` 等 |
| fee_exit | `envehicleid` | `extime` | 出入口站、车型、重量、费用 |
| trail | `envehicleid` | `extime` | `point_count/route_gantries/route_sections` 来自 outbox payload |

所有表统一补 `source_table` 字段（逻辑表名），便于跨表筛选与对账。

**类型转换（评审 ⑩）**：`decimal.handling.mode=double`（目标 mapping 金额/经纬度都是 double）；
Debezium 时间戳是**微秒**，进入文档前统一 `/1000` 转毫秒；`siteId/laneid` 等 varchar 数值列显式转 int，
非数值置空并计数，不能把字符串塞进 `short/integer` 字段（strict 会整条拒绝）。

### 5.5 ES 模板（v2）

在既有模板基础上复制并做**五处**改动（评审 ⑨）：

1. `index_patterns` → `*-v2-*`；
2. `number_of_replicas` → `0`（单节点测试；生产 ≥1）；
3. **删除 `index.lifecycle.name`**（`traffic_hot_warm_cold` 的 warm 阶段要求 `data:warm` 属性，单节点没有，ILM 会持续报错）；安装后必须校验 `GET /{index}/_ilm/explain` 无 `error`，否则 `es-admin` 返回非 0；
4. `settings.index.gc_deletes = "7d"`；
5. mapping 增加 `source_table`（keyword）、`route_truncated`（boolean，仅 trail）。

其余字段名/类型**逐字复用**（`fee/payfee/discountfee` 为 `double`，`plate_color_code` 为 `keyword`），
避免切换后 API DSL 失效（评审 B6/§4.2）。

---

## 6. 变更捕获模块 `flink-trail-cdc`

### 6.1 职责

1. Debezium Embedded（`pgoutput`）读取 8 张 ODS 表；
2. `snapshot.mode=never`（PG connector 只认 always/never/initial_only/initial/custom；存量由 backfill 负责）；
3. 映射为 §5.1 契约，按表路由到 3 个 topic；
4. 位点存文件（测试）/ Kafka（生产）；重启至少一次；
5. 输出 lag/速率/错误指标。

### 6.2 前置条件（DBA 执行；**顺序：先探测 → 再预检 → 再 DDL**）

> 评审 ⑱：现网 dump `docs/jl_data01-26-11-30.sql` 里**没有** `uq_*_big_id`（只有含可空列的 4 列复合唯一键）。
> 因此必须先建唯一索引，再做 `REPLICA IDENTITY`；`ALTER ... USING INDEX` 引用不存在的索引会直接失败。
> 评审 ⑫：`max_slot_wal_keep_size` 是 PG13+ GUC，GaussDB 老内核可能没有，`ALTER SYSTEM` 会失败——
> 能力探测（§17.B）必须排在所有 DDL 之前，不满足直接走 Outbox-only。

```sql
-- 0) 唯一性预检：返回任意一行就停止（重复主键会让唯一索引创建失败）
SELECT big_id, count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode
GROUP BY 1 HAVING count(*) > 1 LIMIT 1;
-- 8 张表逐张执行；称重表查 datauuid（允许 NULL，但非 NULL 必须唯一）

-- 0.1) 补唯一索引（低峰期 CONCURRENTLY；现网缺失）
CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS uq_gantry_big_id
  ON jl_data01.ods_rt_szdn_snapshot_flow_addcode (big_id);
-- 其余 6 张同理；索引名与 deploy/sql/03-indexes.sql 保持一致

CREATE ROLE cdc_reader LOGIN REPLICATION PASSWORD '***';
GRANT USAGE ON SCHEMA jl_data01 TO cdc_reader;
GRANT SELECT ON ALL TABLES IN SCHEMA jl_data01 TO cdc_reader;

-- 7 张有 NOT NULL 唯一 big_id 的表
ALTER TABLE jl_data01.ods_rt_szdn_snapshot_flow_addcode        REPLICA IDENTITY USING INDEX uq_gantry_big_id;
ALTER TABLE jl_data01.ods_lwzxsfsj_fee_records_01               REPLICA IDENTITY USING INDEX uq_fee_records_big_id;
ALTER TABLE jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode REPLICA IDENTITY USING INDEX uq_prov_big_id;
ALTER TABLE jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode REPLICA IDENTITY USING INDEX uq_station_big_id;
ALTER TABLE jl_data01.ods_lwzxsfsj_fee_station_enter_01         REPLICA IDENTITY USING INDEX uq_fee_station_enter_big_id;
ALTER TABLE jl_data01.ods_lwzxsfsj_fee_station_exit_01          REPLICA IDENTITY USING INDEX uq_fee_station_exit_big_id;
ALTER TABLE jl_data01.ods_cxzt_fwqclls                          REPLICA IDENTITY USING INDEX uq_service_area_big_id;
-- 称重：datauuid 可空，唯一索引不能作 replica identity → FULL（或先补 NOT NULL）
ALTER TABLE jl_data01.ods_szdn_province_border_vehicle_weight_newstructure REPLICA IDENTITY FULL;

-- 业务时间不可变（评审 B2）：UPDATE 的 old tuple 不可得，只能从源头禁止改时间
CREATE OR REPLACE FUNCTION jl_data01.forbid_biz_time_change() RETURNS trigger AS $$
BEGIN
  IF NEW.snapshottime IS DISTINCT FROM OLD.snapshottime THEN
    RAISE EXCEPTION 'business time is immutable: %.snapshottime', TG_TABLE_NAME;
  END IF;
  RETURN NEW;
END $$ LANGUAGE plpgsql;
-- 每张表按自己的时间列生成一个 BEFORE UPDATE 触发器（prov=headcapturetime、service=crosstime、
-- weight=checkTime、fee=transtime、fee_enter=entime、fee_exit=extime）

CREATE PUBLICATION search_sync_v2_pub FOR TABLE
  jl_data01.ods_rt_szdn_snapshot_flow_addcode,
  jl_data01.ods_lwzxsfsj_fee_records_01,
  jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode,
  jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode,
  jl_data01.ods_lwzxsfsj_fee_station_enter_01,
  jl_data01.ods_lwzxsfsj_fee_station_exit_01,
  jl_data01.ods_cxzt_fwqclls,
  jl_data01.ods_szdn_province_border_vehicle_weight_newstructure;

-- 逻辑复制槽：**必须由 DBA 预建**（`deploy/sql/04-cdc-v2.sql` 第 3.5 段已包含，幂等）
-- 为什么不让 Debezium 自建：slot 缺失时它会从**当前 LSN** 开始，backfill 期间（可能数小时）的变更
-- 全部静默丢失，日志只有一行 "Creating replication slot"。autocreate.mode 只管 publication，管不住 slot。
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_replication_slots WHERE slot_name = 'car_monit_search_sync_v2') THEN
    PERFORM pg_create_logical_replication_slot('car_monit_search_sync_v2', 'pgoutput');
  END IF;
END $$;   -- 幂等；老内核建不了槽时只告警并降级为 Outbox-only（见下）

-- 槽位保护（评审 ⑪/⑫）：16GB ≈ 4.4 小时 @1MB/s；超限 PG 会**作废 slot**（wal_status=lost），不是背压
ALTER SYSTEM SET max_slot_wal_keep_size = '16GB';
```

> 建槽与启动之间不要拖太久：槽一建好就开始保留 WAL，capture 迟迟不启动会把 `max_slot_wal_keep_size` 吃满。
> 反过来，先起 capture 再 backfill 是安全的（§6.5）。
>
> **老内核/未开逻辑解码的环境**（GaussDB 部分版本）：`04-cdc-v2.sql` 第 3.5 段建槽失败时只发 `WARNING`
> 并继续执行（publication/触发器/账号仍然要建），此时该实例只能走 **Outbox-only**（§17.B 的回退路径）。
> 不要因为脚本「跑完了」就以为 CDC 腿可用——看 `WARNING` 与 `pg_replication_slots` 是否真的有槽。

**校验 SQL 必须查索引结构，不能只看 `relreplident`**：

```sql
SELECT c.relname, c.relreplident, i.indisunique, i.indpred IS NULL AS not_partial,
       i.indexprs IS NULL AS not_expr, a.attnotnull
FROM pg_class c
JOIN pg_index i ON i.indrelid = c.oid
JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum = i.indkey[0]
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname='jl_data01' AND c.relname IN (...);
-- 期望：relreplident='i'，indisunique=t，not_partial=t，not_expr=t，attnotnull=t
```

称重表 `datauuid IS NULL` 的行：**不可寻址**，捕获侧跳过并计数 `unsyncable`，对账报告单列，
不计入"一致率 100%"的分母（评审 I2）。

### 6.3 Debezium 配置（关键项）

```properties
# name 是 EmbeddedEngine 的必填项：缺了会直接 "The 'name' value is invalid" 起不来，
# 而错误发生在 engine.run() 的线程里，主进程照样存活 —— 表现就是「容器 Up、零数据」。
name=car-monit-cdc-v2
plugin.name=pgoutput
slot.name=car_monit_search_sync_v2
publication.name=search_sync_v2_pub
publication.autocreate.mode=disabled
slot.drop.on.stop=false
snapshot.mode=never
table.include.list=jl_data01.ods_rt_szdn_snapshot_flow_addcode,...
decimal.handling.mode=double
time.precision.mode=adaptive_time_microseconds
heartbeat.interval.ms=10000
max.batch.size=2048
max.queue.size=8192
```

- `publication.autocreate.mode=disabled`：**只禁止自建 publication**。它管不住 slot——
  PG connector 在 slot 不存在时会自己 `CREATE_REPLICATION_SLOT`，且从**当前 LSN** 开始。
  slot 名写错一个字符，backfill 期间的全部变更就静默丢失（日志只有一行 `Creating replication slot`）。
  因此进程启动时增加了**槽存在性闸门**：slot 不存在直接拒绝启动（`CdcCaptureMain.assertOffsetContinuity`），
  验收脚本也断言「运行前后 `pg_replication_slots` 的名字集合不变」；
- `slot.drop.on.stop=false`：作业重启不丢位点；
- `decimal.handling.mode=double`：目标 mapping 的金额/经纬度都是 double；用 string 会让 `lon/lat` 变成字符串，strict 直接拒绝。
- `time.precision.mode=adaptive_time_microseconds`：Debezium 输出**微秒**，映射层必须 `/1000` 转毫秒（§5.4）。

### 6.4 位点与重启

- **启动闸门两件事**（都在 `CdcCaptureMain.assertSlotExists`）：
  ① 复制槽必须已存在（由 `04-cdc-v2.sql` 第 3.5 段预建）——slot 缺失时 Debezium 会自建一个
  从当前 LSN 开始的槽，backfill 期间的变更全丢且无告警；
  ② 位点文件里的 `lsn` 不得**大于**槽的 `confirmed_flush_lsn`——超过说明这份位点来自另一个库/另一次建槽，
  Debezium 会从那个 LSN 开始等，中间的变更全部跳过，而且**一条日志都不打**
  （实测：把 `lsn` 设成 `pg_current_wal_lsn()+100MB`，进程照常 `Processing messages`，期间那行 UPDATE 一条没发）。
  跨环境搬位点文件是最容易踩的一种，现在直接拒绝启动并提示「删位点文件从槽续读」；
- 实现用的是 `DebeziumEngine`（不是 Kafka Connect 的 `SourceTask`），**没有 `RecordCommitter`**：
  位点由引擎按 `offset.flush.interval.ms=5000` 周期 flush 到 `offset.storage.file.filename`；
  回调里抛异常（如 Kafka 发送失败）会让引擎整体失败 → `assertAlive()` → 进程 `exit(1)`，
  位点不推进，重启后从上次 flush 的位置重放（重复由版本吸收）；
- 位点文件建议放**持久卷**（容器里是命名卷 `/data/cdc/offsets.dat`，裸机 `/var/lib/cdc/offsets.dat`）。
  **它丢了不会丢数据**（v0.3.5 实测）：只要 slot 还在，pgoutput 就从 slot 的 `confirmed_flush_lsn` 续读。
  实测「停采集 → 改一行 → 删位点文件 → 重启」，该变更仍被发出（fee offset 48→49，`payfee` 与库一致）。
  丢的只是 schema history（会从库里重建）。旧版「位点文件不存在就拒绝启动」是误伤，已删除；
- **Kafka offset store 尚未实现**（只有文件实现），列在 §20.4；
- 崩溃重放 → 重复 → 由版本/墓碑吸收；
- 监控 `pg_replication_slots.confirmed_flush_lsn` 落后 `pg_current_wal_lsn()` 的字节数，
  >512MB 告警、>1.5GB 停止 backfill（让 capture 追上）。

### 6.5 引导顺序（评审 I4 重写）

```text
1. DBA 建 publication + slot，记录 consistent_point
2. 立刻启动 capture（写 Kafka，事件在 topic 里排队；此时 ES 可以还没建好）
3. 并行执行 backfill（version=0），与 capture 同时跑
4. backfill 完成后启动/确认 sync 作业，从最早 offset 消费
5. 对账：ids 模式覆盖 backfill 窗口，差异 0 后进入常态
```

理由：slot 建好后不消费会持续堆 WAL（2 亿库 backfill 数小时，足以打满 60GB 磁盘）。
先启动 capture 把 WAL 转成 Kafka，是唯一不会撑爆 DB 的顺序；`version=0` 保证 backfill 不会覆盖增量，
增量事件也不会被存量覆盖。**v0.1 的"先回灌再开流"顺序作废。**

> **并行回填只能用默认模式（`version=0`），禁止加 `--overwrite`**：`--overwrite` 按「当前 `_version`+1」
> 写，如果回填读到的行在写入前已被在线事件更新，它会用旧快照盖掉新值。`--overwrite` 只用于
> 停写窗口内的定点修复（§8.5）。

### 6.6 背压与错误

- **Kafka 发送失败（传输故障）必须抛出**，让 Debezium engine 停止、slot 的 `confirmed_flush_lsn` 不推进；
  **禁止写 DLQ 后继续**——那会把"可重试的传输问题"降级成"永久丢失"。恢复后从最后位点重放；
- 槽位积压受 `max_slot_wal_keep_size=16GB` 保护，超过上限 PG 会作废 slot（`wal_status=lost`），
  此时必须走 §15 重建流程，不能假装还在追；
- **只有投影/校验失败**（缺主键/时间、字段超长、未知表）才同步写 DLQ（`send().get()`），附原始 JSON 与错误；
- DDL 加列：strict mapping 拒绝 → DLQ；流程要求先改模板再改表。

---

## 7. 同步作业 `flink-trail-search-sync`

### 7.1 拓扑

```text
KafkaSource(3 topics, group=flink-search-sync-v2)
  → parse+validate（不合法 → DLQ，不静默 filter）
  → keyBy(table:pk)
  → BulkBuffer(500 条 / 5MB / 1s)
  → EsBulkSink（HTTP，逐条 items 检查）
  → checkpoint 对齐
```

### 7.2 去重与顺序

- **不设 `ValueState` 去重**：2 亿 key × 8B + 哈希开销 ≈10GB，8GB 沙箱不可行（评审 ⑮）；
  同 key 同分区保证有序，重放重复由 `external_gte` 吸收；
- 删除：按 §5.2 第 4 条对缓存的月索引列表逐个 delete（同版本），404 视为成功；
- 业务时间不可变（触发器保证），不存在"改月份"的 UPDATE。

### 7.3 Bulk 与部分失败

```json
{"delete":{"_index":"snapshot-flow-v2-202611","_id":"snapshot:X","version":146512345678,"version_type":"external_gte"}}
{"index":{"_index":"snapshot-flow-v2-202612","_id":"snapshot:X","version":146512345678,"version_type":"external_gte"}}
{"big_id":"X","snapshottime":1796456580123,...}
```

| 结果 | 处理 |
|---|---|
| 2xx | 成功 |
| 409 version_conflict | 成功（已有更新版本） |
| 404 delete | 成功（本就不存在） |
| 429/5xx | 单条重试 5 次；仍失败**抛异常 → 作业重启 → 从 checkpoint 重放**（不是"不提交 offset"） |
| 400/403 mapping | 同步写 DLQ（`send().get()`），成功后继续 |

### 7.4 Checkpoint 语义（评审 I6）

- Sink 实现 `CheckpointedFunction`；
- `snapshotState` 时 flush 在途 bulk，**超时 30s 即抛异常让 checkpoint 失败**（绝不无限等待）；
- 恢复后从 checkpoint 重放，重复由版本吸收；不承诺 exactly-once，承诺"不丢 + 最终一致"；
- DLQ 写入必须在 `snapshotState` 之前完成（同步 send）。

### 7.5 DLQ

- Topic `search-sync-v2-dlq`，value 含原始事件、`errorType/errorReason`、`attempts`、`consumer`；
- 死信分两种形态，**处置方式不同，不能一视同仁**：
  | 形态 | 产生位置 | 内容 | 能否重放 |
  |---|---|---|---|
  | `event` | 消费端（ES 拒绝：400/403） | 完整 v2 事件 + payload 快照 | 能重投，但**重投同样的 payload 必然再次 400** |
  | `raw` | 解析端（`EventParseFunction` 解析失败） | 原始字符串 | **不能自动重放**：没有可路由的 `table/pk`，只能人工看 |
- 重放 CLI：`dlq-replay --dry-run`（先看扫描/可重放/跳过条数），确认后按原 topic 重投；
  实测 `--dry-run` 输出「扫描 29 条，重放 9 条，跳过 20 条」——跳过的就是 `raw` 形态。
- **重放能修什么、不能修什么**（这条以前写得含糊，实际会误导排障）：
  - 能修：`429`/`503`/`timeout` 这类**暂时性**失败被误写进 DLQ 的（虽然 §7.3 已改为单条重试，理论上不该出现）；
  - 不能修：`document_parsing_exception`（mapping 类型不符）、`strict_dynamic_mapping_exception`（字段没在模板里）。
    这类死信的 payload 是**当时快照**，重投只是把同一条错数据再送一遍。正确做法是：修上游/改模板 →
    用 `es-backfill` 按主键重写该行（数据源已修好的前提下）。
- **不新建 DB 死信表**（避免与 legacy `search_sync_dlq` 两套）。

### 7.6 指标

`consumed/indexed/deleted/stale_reject/bulk_retry/dlq/lag_ms/ingest_lag_ms`。

> **没有「去重计数」这个指标，因为它在 ES 侧不可观测**：`index` 请求永远不会返回 `noop`
> （`noop` 只属于 `_update` + `detect_noop`），同版本重复写会**真的重写**并推进 `_seq_no`。
> v0.3.4 曾用 `result=noop` 计 `dedup_drop`，实测恒为 0——一个永远不动的指标比没有更糟。
> 重复率只能从 Kafka 侧按 `eventId` 采样统计；重复的代价是写入放大，不是正确性问题。

- `lag_ms = now - commitTime` 受时钟漂移影响；`ingest_lag_ms = now - captureTimeMillis` 才反映链路真实时延。
  **v0.3.1 现状**：`lag_ms` 只是"最近一条"的 Gauge，p99 需直方图；`captureTimeMillis` 尚未进契约，
  `ingest_lag_ms` 未实现。两者列入待实现，不得在验收中按 p99 判定；
- `stale_reject` 的来源是 409 `version_conflict`。**409 无法区分「正常乱序」与「版本污染」**——
  external_gte 语义下 409 只可能是「我们带的版本更小」，而乱序和污染的表现完全一致。
  因此该计数器只用于**速率告警**（乱序偶发有界，污染会持续且集中在少数 pk）；
  真正的污染判定交给 §8 对账（源端 `sourceSeq` vs 文档 `_version`）。
  v0.3.3 之前把 409 拆成 `dedup_drop`/`version_pollution` 两支，其中「版本相等」那支在 external_gte 下不可达，属错误分类。

---

## 8. 一致性校验 `consistency-verifier`

### 8.1 模式（评审 I5 修订）

| 模式 | 方法 | 能发现 | 不能发现 |
|---|---|---|---|
| `count` | 单次扫描 `GROUP BY date_trunc('hour', t)` 与 ES 同桶 count 对比 | 基数漂移、整段缺失 | 内容错误、删一条补一条 |
| `ids` | **双向批量成员检查**（非排序归并） | 缺失/多余文档 | 字段错误 |
| `sample` | 随机主键双向抽样，字段级比对 | 字段错误/类型错误 | 全量缺失 |
| `repair` | 按 `ids` 报告补写/删除 | 修复缺失/多余 | 修不了字段错误（除非重写整行） |

`count` 必须**一次扫描出所有桶**：

```sql
SET TIME ZONE 'Asia/Shanghai';   -- 评审 ⑬：会话时区不固定会让桶边界与 ES 差 8 小时
SELECT date_trunc('hour', snapshottime) AS bucket, count(*)
FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode
WHERE snapshottime >= ? AND snapshottime < ?
GROUP BY 1 ORDER BY 1;
```

（v0.1 的"每桶一次 count(*)"在 2 亿表上是 N×118 秒，作废。）

### 8.2 `ids` 算法（评审 B5：不做排序归并）

```text
正向（DB→ES）：
  读 DB 一批 5,000 个 (table,pk)（按时间索引扫描，不排序）
  → ES _mget（_source:false），缺失者记 missing_in_es
反向（ES→DB）：
  ES PIT + search_after 每批 5,000 个 _id（_source:false）
  → DB `WHERE (table,pk) IN (...)`（或按表分组 `pk = ANY(?)`），不存在者记 extra_in_es
```

- 不依赖 DB/ES 的排序一致性，天然规避 int8 数值序 vs keyword 字典序问题；
- `_mget` 必须打**索引通配**（`POST /snapshot-flow-v2-*/_mget`）或先解析月索引再一次多索引请求；
  **不能打读别名**：实测别名关联多索引时 `_mget` 直接 400
  （`alias [...] has more than one index associated with it`），该结论已推翻 v0.2 的评审 ⑬；
- 内存 O(batch)；10M 轨迹预计 6–10 分钟（ES 侧实测 2M/40s）；
- `_id` 统一为 `{table}:{pk}`，DB 侧拼同样字符串；
- 差异输出上限 10,000，`truncated=true` 时退出码 4（区别于真差异 2）。

### 8.3 字段比对（评审 I5.3–I5.5）

| 类型 | 规则 |
|---|---|
| 字符串 | 精确相等（trim 后）；`platenumber` 比原始值，`plate_norm` 比规范化值 |
| 时间 | epoch millis 精确相等（DB timestamp 按 Asia/Shanghai 解释） |
| 金额 | `double` 比较，容差 0.005（既有 mapping 是 double，不是 scaled_float） |
| 数组 | 顺序敏感；`route_truncated=true` 时只比前 200 个 |
| null | DB NULL 与 ES 字段缺失等价；**ES 显式 null 也等价**（实测 ES 接受 null） |
| 颜色码 | `keyword` 字符串比较（"0" 与 0 视为不等，映射层统一转字符串） |

### 8.4 报告与退出码

```json
{"table":"trail","mode":"ids","dbCount":9635000,"esCount":9635000,
 "missingInEs":0,"extraInEs":0,"fieldMismatch":0,"unsyncable":0,
 "elapsedMs":420000,"truncated":false}
```

`0` 一致；`2` 有差异；`3` 执行错误；`4` 差异超上限被截断。

### 8.5 修复

- `missing_in_es`：从 DB 读整行重投影，用 `es-backfill` 重写。两种模式分工明确：
  - **默认（不加参数）**：`version=0 + external_gte`，只补「ES 里不存在」的文档；
    已存在的会 409，计入 `skipped(已存在)`——既不算失败，也不算修好；
  - **`--overwrite=true`**：先 `_mget` 读当前 `_version`，再写「当前+1」，能覆盖已存在的文档。
    保留原有版本域（CDC 腿是 WAL LSN ~3.5e11、轨迹腿是序列 1e14），
    不会像「统一用 1e14 发号」那样把后续在线事件永久挡在门外。
  早期实现写死 `version=0` 却把 409 当成功 → `errors=0`、退出码 0，实际一条都没写进去（v0.3.5 修正，见 §25）；
- `extra_in_es`：默认只报告；`--delete-extra` 才删除；
- `fieldMismatch`：不支持原地修（版本会拒绝），需按"删除 + 重写"或等待下一次变更；
- 修复后必须重跑 `ids` 归零。

---

## 9. 变更模拟器（`mutate`）

### 9.1 变更类型（评审 §4.8 增补）

> **轨迹三类变更必须同事务写 `search_sync_outbox_v2`**（评审 ②）：轨迹是 Outbox-only，不走 CDC；
> 模拟器直接 DML 而不写 outbox，会让 35% 的变更对同步链路不可见。`op` 用 `I/U/D`，
> `event_id` 用 `cid:extime:op:hash`（列宽 96），满足唯一索引；跨月删除事件额外带序列值，见 §9.4。

| 类型 | 概率 | 操作 | 验证点 |
|---|---:|---|---|
| `plate_fix` | 25% | UPDATE 门架/收费车牌 | UPDATE + ngram 字段 |
| `fee_adjust` | 15% | UPDATE 收费金额 | double 精度 |
| `trailtype_fix` | 10% | UPDATE 轨迹 `trailtype` | 摘要更新 |
| `trail_replan` | 15% | DELETE 旧 cid + INSERT 新 cid | 删除传播 |
| **`trail_rewrite`** | 10% | **同 cid** 改 `trailpoints`（删+插） | 真实覆盖场景（评审 §4.8） |
| `late_insert` | 15% | INSERT 1–7 天前流水 | 历史月索引 |
| `delete_purge` | 10% | DELETE 随机流水 | 删除与墓碑 |

### 9.2 事务与速率

- 每批 `--batch=50` 单事务；`--rate=100` 令牌桶；`--seed` 可复现；
- 只改热区（最近 `--hot-days=7`），按时间索引定位，不做全表随机。

### 9.3 审计表

**`search_sync_outbox_v2` 的权威 DDL 只有一份：`deploy/sql/05-outbox-v2.sql`。**
这里不再复制表结构——v0.3.4 之前本节手抄了一份，抄丢了 `version` 列、把序列起点写成 `1e12+1`、
还写着「relay 每条事件 nextval 取版本号」（已废弃的做法）。按那份建表，relay 会直接
`column "version" does not exist` 退出（rc=2），或版本号从低于历史的起点重新发号导致 ES 全 409。

审计表（模拟器用，与 outbox 无关）：

```sql
CREATE TABLE IF NOT EXISTS jl_data01.sim_change_log (
  id bigserial PRIMARY KEY,
  created_at timestamptz NOT NULL DEFAULT now(),
  table_name text NOT NULL, pk text NOT NULL, op text NOT NULL, detail jsonb
);
```

> `05-outbox-v2.sql` 的要点（细节见该文件注释）：三个序列（`id` / `version` / `delete`）**必须建在
> `CREATE TABLE` 之前**，因为 `version` 列的 `DEFAULT nextval(...)` 在建表时即解析；文件首行
> `SET search_path TO jl_data01`；版本号由**写入侧**的 DEFAULT 分配，relay 只读透传。

### 9.4 安全边界（评审 I9.4）

- 必须 `--allow-mutations=true`；
- 库名白名单 + **专用 DML 账号**（只对 `jl_data01` 有 INSERT/UPDATE/DELETE，无 DDL）；
- 必须存在 `sim_change_log`；
- 所有 DML 带主键等值条件；禁止全表更新；
- 生产环境通过"独立实例/端口"隔离，而不是只靠库名。

---

## 10. 故障模型

| 故障 | 恢复 |
|---|---|
| ES 宕机 | sink 重试→失败则作业重启；Kafka 积压；ES 恢复后追平 |
| Kafka 宕机 | capture 停止拉取并**抛出**（不写 DLQ），槽位积压受 `max_slot_wal_keep_size=16GB` 保护 |
| capture 崩溃 | 从最后位点重放 |
| sync 崩溃 | 从 checkpoint 重放 |
| 槽位被删/作废（`wal_status=lost`） | 停作业→重建 slot→**按时间窗**回灌（不做 2 亿全量）→重启 |
| 表结构变更 | 先改 v2 模板，再 DDL |
| 毒丸 | DLQ + replay |
| 版本回退 | 理论不可能；出现即 seq 生成 bug，告警并停写 |

---

## 11. 容量（评审 I7：区分磁盘与堆）

### 11.1 单文档与索引膨胀（待实测 V5）

| 表 | 字段数 | 实测/估算单文档 | 月增文档 | 月增磁盘（0 副本） |
|---|---:|---:|---:|---:|
| 门架 | 46 | **153B（实测 10 万行）** | 6,700 万 | **≈10.2GB** |
| 收费 | 53 | ~180B（估算） | 270 万 | ≈0.5GB |
| 轨迹 | 27 | ~220B（估算） | 330 万 | ≈0.7GB |

> 实测方法：取 1 天门架 10 万行，按 v3 模板（`best_compression`、0 副本）bulk 后读 `_stats/store`，
> `store.size / docs.count = 153B`。含 ngram 倒排与 doc_values，已计入。
> 结论：2 亿门架全量约 **30.6GB**（0 副本），不是 v0.1 估算的 100GB；但仍需为 merge 预留 ≈1 倍临时空间，
> 沙箱 60GB 余量下不做全量，按 §11.2 窗口索引。

### 11.2 沙箱测试范围（确定性命令）

| 索引 | 范围 | 文档数 |
|---|---|---:|
| `trail-fitting-v2-*` | 全部 963.5 万 | 963 万 |
| `fee-records-v2-*` | 全部 800 万 | 800 万 |
| `snapshot-flow-v2-*` | **`snapshottime >= date_trunc('day', now()) - interval '1 day'`** 的门架 | ≈256 万（实测两日窗口 2,560,209 行；近 30 天日均 ≈128 万） |
| 合计 | — | ≈2,000 万 |

门架 2 亿**不做全量索引**：全量约 30.6GB，加上 merge 临时空间与 backfill 3 小时的时间成本，
在 60GB 余量的沙箱里风险过高。报告必须写明"窗口索引"，不得宣称全量。

### 11.3 吞吐

- **capture 现状**：逐条 `send().get(15s)`，单线程上限约 50 事件/s；v0.3 声称的"≥2,000 事件/s"
  与实现相反，已撤回。批量 send + 回调计数为待实现项；
- sync ≥1,000 docs/s；ES bulk 实测 21k docs/s（1,000 条/批）是 ES 侧能力，不等于端到端；
- 端到端 P99 ≤30s 是目标值，需在 capture 批量化后重测。

### 11.4 8GB 执行顺序（评审 I7.4）

1. 只起 PG + ES，跑 backfill（ES 独占内存）；
2. backfill 完成、forcemerge 后，起 Kafka + capture；
3. 最后起 Flink sync（TM 1536m；**无 dedupe 状态**，不需要 RocksDB，堆压力可控）；
4. mutate 与对账错峰执行；任何阶段 `docker stats` 监控，OOM 即降并行度。

---

## 12. 安全与合规

- ES 测试环境无鉴权仅限沙箱；生产 TLS + 最小权限账号（只允许 index/delete 目标索引）；
- 车牌：`platenumber/vehicleplate` 设 `index:false`，但 `_source` 仍明文 → **生产需字段级安全或脱敏**
  （评审 I9.2）；本期在报告中标注为遗留风险；
- Kafka 事件含整行投影，生产 SASL/ACL；
- CDC 账号只读 + REPLICATION；
- 日志/DLQ 打印车牌时统一 `PlateMasker`（赣A***5）；
- **验收专用开关 `--fail-after-ms` 禁止出现在生产参数里**：它会让采集进程在 N 毫秒后把引擎标记为
  「已死」并 `exit(1)`（用于证明 C6 的退出路径真实存在）。误传的后果是容器 restart 循环、
  日志出现 `CDC 采集失败，进程退出`——可见、不静默、不丢数据（位点不推进），但会中断同步。
  交付给运维的 compose/参数模板里不得包含该参数。

---

## 13. 可观测性

| 指标 | 阈值 |
|---|---|
| `cdc_lag_bytes` | >512MB 告警；>1.5GB 停 backfill |
| `sync_lag_ms_p99` | >30s 持续 5min |
| `dlq_total` | >0 立即 |
| `consistency_diff` | >0（小时级） |
| `slot_wal_status` | `unreserved` 告警 |

---

## 14. 测试计划

### 14.1 单元

- 投影矩阵 9 表（含大小写列名 `plateNo/checkTime`）；
- 时区边界：`2026-12-01 00:00:00` 与 `2026-11-30 23:59:59.999999` 的索引名/epoch；
- 版本序列：重复/乱序/删除/复活（70s 后）；
- bulk 解析：200/207/409/404/429/400；
- `_id` 命名空间：5 张抓拍表同 `big_id` 不碰撞。

### 14.2 集成（compose profile `cdc`）

> **v0.3.5 状态**：C1–C6 已由 `scripts/cdc-acceptance.sh` 覆盖（16 项断言全绿，`--skip-es` 时 14 项，实测见 §20.2）。
> 仍不可自动化的：`consistency`（全量 ids 对账）与 A8/A9 的 2 亿级压测，见 §14.4 的「未覆盖」列。

1. 起 PG(logical)+Kafka+ES；
2. 建模板/索引；backfill 1 万行；
3. 起 capture+sync；`mutate --total=5000`（需带 `--jdbc-url/--jdbc-user/--jdbc-password`，见 §17.C）；
4. 对账全绿；故障注入：停 ES 30s、杀作业、DLQ 毒丸、重放、跨月 UPDATE、tombstone 70s 重放；
5. 8GB 下分阶段执行，记录内存峰值。

### 14.3 全链路（2 亿数据集）

> **v0.3.3 状态**：未执行（沙箱无 2 亿数据集）。`mutate` 依赖的 `sim_change_log` 已随 `04-cdc-v2.sql` 交付。
> 步骤 4 的 `ids` 对账仍缺 CLI（见 §14.4）。

| 步骤 | 内容 |
|---|---|
| 1 | 建 publication/slot；**先起 capture**；并行 backfill（轨迹/收费全量 + 门架 1 天） |
| 2 | 起 sync；`mutate --total=200000 --rate=100`（同上，需带 JDBC 参数） |
| 3 | 记录 lag P50/P95/P99、吞吐、DLQ=0 |
| 4 | `ids` 全量对账（轨迹/收费/门架 1 天）+ `sample 2000` |
| 5 | 注入 100 条漂移（删文档/改字段），验证检出与修复 |

### 14.4 验收矩阵（脚本断言编号 C1–C6）

`scripts/cdc-acceptance.sh` 覆盖 **C1–C6，共 16 项断言**（`--skip-es` 时 14 项），任一失败即非 0 退出。
断言条数在脚本末尾自校验（`TOTAL == EXPECTED`）：只要有一条被 `if` 分支静默跳过，脚本就报错退出。

> 编号说明：这里用 **C**（check）而不是 A，是因为 §1.4 的 A1–A9 是「业务验收判据」（时延/不丢/幂等/乱序/删除传播…），
> 本表是「管道连通性检查」。v0.3.4 之前两处都叫 A1–A6，含义完全不同，造成「A1 ✅」被误读。

| 编号 | 判据 | 断言 | 可执行方式 | 状态 |
|---|---|---|---|---|
| C1 | CDC 能启动（槽已存在）、进入流式，不新建槽，位点超前会拒绝 | 4（流式阶段 / 进程存活 / 位点超前拒绝 / slot 集合不变） | `scripts/cdc-acceptance.sh` C1 | ✅ 已覆盖 |
| C2 | 真实变更进对应 topic，DLQ 不增长 | 2（fee offset 增长 / DLQ 不变） | 同上 C2 | ✅ 已覆盖 |
| C3 | 事件满足 v2 契约（schemaVersion/sourceSeq/payload） | 1（**读本轮 offset 处的新消息**，不用 `--from-beginning`） | 同上 C3 | ✅ 已覆盖 |
| C4 | Outbox → relay → Kafka（轨迹腿） | 3（本轮有 PENDING / 排空且全 SENT 且 rc∈{0,143} / trail offset 增长） | 同上 C4 | ✅ 已覆盖 |
| C5 | 消费端写入 ES 且 `_version == sourceSeq` | 2（indexed>0 / 文档版本相符） | 同上 C5 | ✅ 已覆盖 |
| C6 | 引擎崩溃/停机可观测（进程退出） | 2（SIGTERM 优雅退出 / 注入引擎故障后 rc≠0） | 同上 C6 | ✅ 已覆盖 |

**C 系列不覆盖 §1.4 的量化判据**（时延、5000 条不丢、重投 3 次、倒序 10 条、70s 重放、1000 条批次），
这些在 §1.4 的「自动化状态」列里逐条标了 ❌/⚠️。

> 本节不再保留 A7–A9 表：v0.3.4 之前这里另立了一套 A7–A9（对账/2 亿压测/漂移注入），
> 与 §1.4 的 A7（对账）/A8（恢复）/A9（可重建）同号异义，同一类误读风险。所有验收判据只在 §1.4 定义一次。

> 口径约定：**只有标 ✅ 的项才算「已验收」**，且 ✅ 只代表「该条断言真的会失败」（脚本里有负向验证记录），
> 不代表业务判据达标。

---

## 15. 上线、回滚、迁移

**v2 双跑**

1. 建 v2 索引/模板；backfill；capture + sync 追平；
2. 对账连续 24h 差异 0；
3. 灰度：把 1% 查询流量指向 `*-v2-read`（API 配置切换）；
4. 全量切读 → 停 legacy `SearchSyncConsumer` → 观察 7 天 → 删除 legacy 索引。

**回滚**：读别名切回 legacy；v2 索引保留只读；capture 可停。槽位是否保留由 `max_slot_wal_keep_size`
与 `pg_replication_slots.wal_status` 决定，**不是固定 24h**；停止前必须记录 `confirmed_flush_lsn` 并确认磁盘余量。

**重建**：新 `*-v3` 索引 → backfill → 追平 → 别名切换（v2 保留 7 天）。

**重建 outbox 表时的红线**（v0.3.5 按实测更正）：

- 三个序列**没有 `OWNED BY`**，只是被列的 `DEFAULT` 引用（`pg_depend.deptype='n'`），
  因此 `DROP TABLE search_sync_outbox_v2 CASCADE` **不会**删掉它们，`TRUNCATE ... RESTART IDENTITY` 也不会重置；
- 真正会让版本回退的操作是：`DROP SEQUENCE search_sync_outbox_v2_version_seq`、
  `ALTER SEQUENCE ... RESTART`、`DROP SCHEMA jl_data01 CASCADE`、
  以及「只还原表、不还原序列」的部分恢复（pg_dump 只导表数据）。
  一旦版本回退到 ES 现有 `_version` 之下，`external_gte` 会拒掉之后所有文档（409），
  现象是「库里有数据、ES 静默停更」；
- 因此：**上线后不得重建 version 序列**。确需重建，把 `START WITH` 设为「ES 中该前缀最大 `_version` + 1」，
  或先清空对应索引再全量回填；
- `TRUNCATE` 虽然不重置版本，但会**物理删掉尚未 relay 的 PENDING 行**——这些轨迹变更永远进不了 Kafka。
  TRUNCATE 前必须确认 `status='PENDING'` 为空，否则恢复后要按时间窗 `es-backfill` 补齐。

**与 v3 分区迁移的时序（评审 I2）**：`decisions-v3` D3 若把表改为 `(pk, time)` 分区，
`big_id` 单列唯一索引将不存在，`USING INDEX` 失效 → 必须在那之前完成 v2 切换，
或接受 `REPLICA IDENTITY FULL` 的 WAL 放大。**v2 上线排在分区迁移之前。**

---

## 16. 风险与未决

| # | 风险 | 缓解 |
|---|---|---|
| R1 | GaussDB 不支持 pgoutput/publication | 能力探测；降级 Outbox-only |
| R2 | 槽位积压撑爆磁盘 | `max_slot_wal_keep_size=16GB` + 先起 capture |
| R3 | ES 单节点不代表生产 | 报告标注；生产 3 节点压测另做 |
| R4 | 车牌明文入 ES | 字段级安全/脱敏（遗留） |
| R5 | 迟到数据写历史月 | 月索引保留可写；ILM 只读阶段需协调 |
| R6 | 大事务产生巨量事件 | 模拟器限速；生产拆批 |
| R7 | 字段漂移 | strict + DLQ + DDL 流程 |
| R8 | 2 亿全量不可行 | 窗口索引，报告写明 |

**未决**：Q1 生产 ES 版本（7.17/8.x）；Q2 v2 切换后 legacy 死信 13 条如何处理；Q3 `route_gantries` 成本收益；Q4 自动修复是否默认开启。

---

## 17. 附录

### A. 配置片段

```yaml
elasticsearch:
  image: elasticsearch:8.11.3
  environment:
    - discovery.type=single-node
    - xpack.security.enabled=false
    - ES_JAVA_OPTS=-Xms512m -Xmx512m
    - cluster.routing.allocation.disk.threshold_enabled=false
```

### B. GaussDB 能力探测

```sql
SHOW wal_level;                       -- logical
SHOW max_replication_slots;           -- ≥10
SHOW max_slot_wal_keep_size;          -- 16GB（缺失则该 GUC 不可用，需人工监控）
SELECT * FROM pg_replication_slots;
SELECT proname FROM pg_proc WHERE proname IN
  ('pg_create_logical_replication_slot','pg_logical_slot_get_changes');
SELECT * FROM pg_publication;
-- 称重表含无长度 varchar，需单独验证解码
```

### C. 命令

> **工作目录：`car-monit-flink/`（多模块根目录）**。下面每条命令的 jar 都写成
> `模块/target/模块-1.0.0.jar`，可直接复制执行；`deploy/`、`scripts/` 也都是相对这个目录。
>
> **JDK 必须是 11，编译和运行都要**。默认 `java` 若是 17/20，Flink 1.17 会因强封装报
> `InaccessibleObjectException`（表现为验收里 A5 两项失败）：
> ```bash
> export JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64
> export PATH="$JAVA_HOME/bin:$PATH"
> java -version    # 确认 11.x
> mvn -DskipTests package
> ```

```bash
# 0) 建索引/模板（幂等，可重复执行）。模板本身**不含** ILM，装完会校验 _ilm/explain 未被托管
java -jar flink-trail-tools/target/flink-trail-tools-1.0.0.jar es-admin \
  --es=http://127.0.0.1:9200 --templates=deploy/es --months=3

# 1) 存量回填（轨迹按月，按 extime 升序）
#    默认模式 version=0：只补 ES 里**缺失**的文档，已存在的会跳过（日志报 skipped(已存在)），
#    可与在线 capture 并行跑，绝不会用旧快照覆盖新值。
java -jar flink-trail-tools/target/flink-trail-tools-1.0.0.jar es-backfill \
  --jdbc-url='jdbc:postgresql://127.0.0.1:5432/ruoyi' --jdbc-user=gaussdb --jdbc-password=gaussdb \
  --table=trail --from=2026-09-01 --to=2026-12-06
#    修复模式 --overwrite=true：按「当前 _version+1」重写，能覆盖已存在的坏文档。
#    只能在停写窗口用——并行跑会盖掉更新的在线写入。
# 退出码：0 无错误；2 有错误行（明细见 out/es-backfill-errors.ndjson）

# 2) 变更模拟（会改写真实数据，必须显式 allow）
java -jar flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar --mode=mutate \
  --rate=100 --total=200000 --allow-mutations=true \
  --jdbc-url='jdbc:postgresql://127.0.0.1:5432/ruoyi' --jdbc-user=gaussdb --jdbc-password=gaussdb

# 3) 死信重放（先 --dry-run 看条数与类型，再真跑）
java -jar flink-trail-tools/target/flink-trail-tools-1.0.0.jar dlq-replay --dry-run \
  --bootstrap-servers=127.0.0.1:9092 --dlq-topic=search-sync-v2-dlq
# 退出码：0 = 全部可重放；2 = 有跳过项（raw 型死信或指定 --error-type 过滤掉的部分），需人工处理

# 4) CDC 采集 / Outbox relay（同一 jar，两种 mode）
#    前置：deploy/sql/04-cdc-v2.sql 已执行（它建 publication **和** 逻辑复制槽）。
#    位点文件放持久目录（容器里是命名卷 /data/cdc，裸机用 /var/lib/cdc）。
#    只要复制槽存在就能启动，不需要任何放行参数（位点文件丢了也不会丢数据，见 §6.4）；
#    只有「槽不存在、要 Debezium 自建」时才需要 --allow-fresh-start=true（含义：接受从当前 LSN 开始）。
java -jar flink-trail-cdc/target/flink-trail-cdc-1.0.0.jar --mode=cdc \
  --bootstrap-servers=127.0.0.1:9092 --jdbc-url='jdbc:postgresql://127.0.0.1:5432/ruoyi' \
  --jdbc-user=gaussdb --jdbc-password=gaussdb --slot=car_monit_search_sync_v2 \
  --publication=search_sync_v2_pub --offset-file=/data/cdc/offsets.dat
java -jar flink-trail-cdc/target/flink-trail-cdc-1.0.0.jar --mode=outbox \
  --bootstrap-servers=127.0.0.1:9092 --jdbc-url='jdbc:postgresql://127.0.0.1:5432/ruoyi' \
  --jdbc-user=gaussdb --jdbc-password=gaussdb --schema=jl_data01

# 5) 消费端作业（提交到 Flink 集群时把两个 jar 一起放进 lib/）
java -cp flink-trail-tools/target/flink-trail-tools-1.0.0.jar:flink-trail-search-sync/target/flink-trail-search-sync-1.0.0.jar \
  com.ruoyi.flink.sync.SearchSyncJob --bootstrap-servers=127.0.0.1:9092 \
  --es=http://127.0.0.1:9200 --group=flink-search-sync-v2

# 6) 验收（C1–C6，16 项断言；无 ES 时加 --skip-es 变 14 项）
bash scripts/cdc-acceptance.sh

# 未交付（v0.3.5 如实标注，见 §14.4 A7/A9）：
#   java -jar flink-trail-tools/target/flink-trail-tools-1.0.0.jar consistency --mode=ids --table=trail --from=... --to=...
```

## 18. 评审响应（v0.1 → v0.2）

| 编号 | 结论 | 处置 |
|---|---|---|
| B1 `_id` 撞车 | 成立（实测 big_id 区间重叠） | `_id={table}:{pk}`；§5.3 表 |
| B2 跨月旧文档残留 | 成立 | `previousEventTimeMillis` + 同版本 delete+index（已实测可行） |
| B3 墓碑 60s 复活 | 成立（实测 70s 复活） | `gc_deletes=7d` + A5 用例 |
| B4 时区偏 8 小时 | 成立 | 契约只认 `eventTimeMillis`；§14.1 边界单测 |
| B5 排序口径不一致 | 成立 | `ids` 改双向批量成员检查，不排序 |
| B6 与既有链路冲突 | 成立 | v2 物理隔离（topic/索引/消费组/DLQ）+ §15 迁移 |
| I1 约束粒度 | 采纳 | 约束下沉到 (topic,索引,_id,消费组) |
| I2 称重 NULL/FULL | 采纳 | `unsyncable` 计数；建议补 NOT NULL；v2 先于分区迁移 |
| I3 eventId/时间列 | 采纳 | eventId 不承诺跨重启稳定；按表列时间；NULL 时间落 unknown |
| I4 引导顺序/WAL | 采纳 | 先起 capture 再 backfill；`max_slot_wal_keep_size`；禁用自建 slot |
| I5 count/sample 规则 | 采纳 | 单次 GROUP BY；null 等价；金额 double；数组截断 |
| I6 DLQ/checkpoint | 采纳 | DLQ 同步写；flush 超时失败；抛异常而非"不提交 offset" |
| I7 容量/8GB | 采纳 | 区分磁盘/堆；分阶段执行；A9 改 60min |
| I8 验收可度量 | 采纳 | §1.4 每条给测量方法；补 12 条测试 |
| I9 运维/安全 | 采纳 | 槽位上限、脱敏、ES 快照、专用账号、写别名裁决 |

### v0.2 复核意见响应（→ v0.3）

| 编号 | 结论 | 处置 |
|---|---|---|
| ① B2 取不到旧时间 | 成立（V3 实测 UPDATE 无 old tuple、DELETE 仅主键） | 删除 `previousEventTimeMillis`；DELETE 有界多月删除；业务时间不可变触发器 |
| ② 轨迹变更不写 outbox | 成立 | **已处置（v0.3.3）**：`MutationSimulator` 的轨迹变更与事实行同事务写 `search_sync_outbox_v2`，实测 6 条变更 → 6 U / 4 D |
| ③ 轨迹无 DELETE 事件 | 成立 | **已处置（v0.3.3）**：跨月修订先发 `D`（旧 extime）再发 `U`（新 extime），`OutboxEventId` 保证幂等 |
| ④ v2 与 legacy 抢 outbox | 成立 | 新增 `search_sync_outbox_v2`，sink 双写；两个 relay 各读各表 |
| ⑤ 轨迹 payload 缺字段 | 成立（实际缺 9 列） | **已处置（v0.3.3）**：`outboxPayload` 按投影注册表展开，覆盖 17 列 + `point_count`/首末点时间；`TrailOutboxPayloadTest` 守着不脱节 |
| ⑥ FULL 的 PII/WAL | 成立 | capture 不向 Kafka 发送 `before`；FULL 只用于本地取 key/time |
| ⑦ platecolorcode 类型冲突 | 成立（V5：称重仅 "1"/"2"） | 数值→short，非数值→`platecolor` keyword，不混用 |
| ⑧ 投影矩阵不足 | 成立 | 新建 v2 投影注册表（9 表 + 类型转换），不复用 legacy `TrafficDocumentBuilder` |
| ⑨ 模板还差两处 | 成立 | replicas=0、删除 ILM 设置（§5.5 五处改动） |
| ⑩ 微秒/字符串 | 成立 | `decimal.handling.mode=double`；时间微秒 `/1000` |
| ⑪ 2GB 槽位太小 | 成立 | 改 16GB；说明 `lost` 语义 |
| ⑫ GUC 可能不存在 | 成立 | 能力探测前置；缺失则跳过并告警 |
| ⑬ 时区/别名 | 成立 | `SET TIME ZONE`；~~`_mget` 走读别名~~ **该结论已推翻**：多索引别名 `_mget` 必 400，改索引通配（§8.2） |
| ⑭ A3 不可执行 | 成立 | 改为"清状态新 job 从 earliest 重放" |
| ⑮ Flink 状态 10GB | 成立 | **去掉去重状态**，靠分区有序 + `external_gte` |
| ⑯ 脚本/脱敏缺失 | 成立 | `PlateMasker` 已交付；`scripts/cdc-acceptance.sh` 已在 v0.3.3 交付（v0.3.5 起编号改为 C1–C6、16 项断言） |
| ⑰ backfill 时间高估 | 成立 | A9 改 30 分钟 |
| ⑱ 现网缺唯一索引 | 成立 | §6.2 增加唯一性预检 + `CREATE UNIQUE INDEX CONCURRENTLY` |
| ⑲ trail cid 不唯一 | 成立 | backfill 按 cid 去重取最新；verifier 用 `DISTINCT cid` |
| ⑳ 墓碑持久性 | 部分成立 | `gc_deletes=7d` + 禁止 >7 天重放；A5b forcemerge/重启复验 |

### 待复核

- 无阻塞项；V1–V5 已完成（§19），可进入实现。


---

## 19. 实现前置验证结果（V1–V5，2026-12-05 实测）

| # | 验证 | 结果 | 结论 |
|---|---|---|---|
| V1 | PG 能力 | `wal_level=logical`、`max_wal_senders=10`、`max_replication_slots=10`；`max_slot_wal_keep_size` GUC 存在（默认 -1） | 沙箱可跑 CDC；**GaussDB 未验证**，上线前按 §17.B 探测，缺失则 Outbox-only |
| V2 | 主键唯一性 | `prov/station/service/enter/exit` 的 `big_id` 重复行均为 0；沙箱有 `uq_*_big_id`，**现网 dump 没有** | 现网必须先 `CREATE UNIQUE INDEX CONCURRENTLY`（§6.2 0.1） |
| V3 | pgoutput old tuple | `USING INDEX` 下：UPDATE **无 old tuple**；DELETE 的 K 元组 43 列中仅 `big_id` 有值，`snapshottime` 为 null | 证实 B2：旧月份不可得 → 有界多月删除 + 业务时间不可变触发器 |
| V4 | 墓碑持久性 | `gc_deletes=7d`：delete(v=101) 后 75s，index(v=100) 返回 409；forcemerge 后仍 409 | 7 天墓碑有效（ES 8.11.3 实测） |
| V5 | 字段与体积 | 称重 `plateColorCode` 仅 "1"/"2"（纯数字）；10 万门架真实行 bulk 后 `store.size=14.6MB`，**153B/文档** | `platecolorcode` 可按 short 映射；月增约 10.2GB，不是 v0.1 的 100GB |

> V4 的 ES 重启场景未做（重启会清空测试索引，意义有限）；A5b 在集成测试中用 `_forcemerge` + 重启容器复验。

---

## 20. 本轮实现与验证记录（2026-12-05）

### 20.1 已落地

| 模块/文件 | 内容 |
|---|---|
| `flink-trail-common/.../search/` | `TableSpec/SearchTables`（9 表注册表）、`SearchDocumentMapper`（投影）、`EsHttpClient`（bulk + 逐条解析） |
| `flink-trail-common/.../cdc/` | `ChangeEvent`（v2 契约）、`ChangeEventBuilder` |
| `flink-trail-cdc/` | Debezium Embedded（pgoutput）+ Outbox Relay（`search_sync_outbox_v2`）+ `CdcCaptureMain` |
| `flink-trail-search-sync/` | `EventParseFunction`（校验→DLQ）、`EsBulkSink`（外部版本、跨月删除、部分失败、checkpoint flush、指标）、`SearchSyncJob` |
| `flink-trail-tools/` | `es-admin`（模板/月索引/读别名）、`es-backfill`（按天游标回灌） |
| `deploy/es/` | 3 个 v2 index template（`dynamic: strict`、`gc_deletes=7d`） |
| `deploy/sql/05-outbox-v2.sql` | Outbox v2 表 + 3 个序列（id / version / delete），E2E 与生产共用同一份表结构 |
| `deploy/sql/04-cdc-v2.sql` | REPLICA IDENTITY、业务时间不可变触发器、publication、复制账号、`max_slot_wal_keep_size` |
| `deploy/docker-compose.full.yml` | 新增 `elasticsearch`、`es-init`；`--profile cdc` 下的 `cdc`、`search-sync-submit` |

### 20.2 验证结果

| 验证 | 命令 | 结果 |
|---|---|---|
| 单元测试 | `mvn -o test` | **68 通过**（common 46 / job 10 / simulator 4 / cdc 4 / sync 4），0 失败 0 跳过 |
| 集成测试（单独门控） | `ES_URL=... KAFKA_BOOTSTRAP=... mvn -o -pl flink-trail-search-sync test -Dtest=EsBulkSinkIT` | **5 通过**。合计 **73**（68 单测 + 5 IT）；`EsBulkSinkIT` 不匹配 surefire 默认的 `*Test` 通配，不设 `ES_URL` 时整类跳过——「68」与「73」的差异就在这里。注意 `target/` 里的陈旧 surefire 报告会让测试数失真，统计前先 `mvn clean` |
| Sink 真机集成 | `JAVA_HOME=<jdk11> ES_URL=... mvn -o -pl flink-trail-search-sync -am test -Dtest=EsBulkSinkIT -DfailIfNoTests=false -Dsurefire.failIfNoSpecifiedTests=false` | **5/5**：版本收敛（重放/乱序/新版本）、跨月删除、**未挂别名月索引删除**、strict 400→DLQ、空 payload→DLQ |
| 模板漂移 | `TemplateProjectionDriftTest` | 9 表投影字段全部存在于模板；多一个字段即失败 |
| CDC 全链路 | `bash scripts/cdc-acceptance.sh` | **16/16**（C1–C6）：建槽（含「不新建槽」）→真实变更→Kafka→契约校验→relay（排空且全 SENT）→sync→ES（`_version==sourceSeq`）→SIGTERM 优雅退出→注入引擎故障后 rc=1 |
| 本地轨迹全链路 | `scripts/run-local-e2e.sh 30 4` | **PASS**，12 项检查全 OK（积压检查在无 relay 的本地链路下按设计关闭）（每次轨迹数/outbox 数随造数随机，不作为判据） |
| CDC 时间口径 | 插入 `snapshottime='2026-10-31 20:00:00'` → 查 ES | 落 `snapshot-flow-v2-202610`，`snapshottime=1793448000000`（= 上海 20:00），不再偏 8 小时 |
| DDL 幂等 | `psql -f deploy/sql/05-outbox-v2.sql`、`04-cdc-v2.sql` 各连跑两次 | 均成功；`pg_publication=1`、触发器 8 个 |
| 业务时间不可变 | `UPDATE ... SET crosstime=...` | 被拒：`business time is immutable`；改其他列正常 |

### 20.3 本轮修掉的「静默丢数据」缺陷

| # | 缺陷 | 后果 | 发现方式 |
|---|---|---|---|
| 1 | 投影多写模板未定义的 `table` 字段 | strict 下**每条文档 400**，全量进 DLQ | 模板漂移单测 |
| 2 | `schemaVersion` 默认 1，消费端要求 2 | 全量事件被判非法 | 契约单测 |
| 3 | Builder 读投影里不存在的 `business_time` | 所有 INSERT/UPDATE 构造为 null，**静默丢** | 契约单测 |
| 4 | Backfill `_id` 未带逻辑表前缀 | 与 CDC 写出两份同主键文档 | 代码核对（§5.3 硬要求） |
| 5 | 轨迹作业写 `search_sync_outbox`，relay 读 `_v2` | 轨迹永不同步到 ES | Outbox 全链路实测 |
| 6 | `isDelete()` 被 Jackson 序列化成 `"delete":false` | 契约漂移（消费端容忍但不应出现） | IT 日志 |

> 注：#5 已在 v0.3.2 补齐——模拟器的轨迹变更（`trailtype_fix`/`trail_replan`/`trail_rewrite`）与 DML 同事务写
> `search_sync_outbox_v2`，实测 6 条变更产出 6 U / 4 D 事件（§18②）。

### 20.4 未完成（下一轮）

> 本表只列**当前确实没做**的项；已交付项不再留在这里（v0.3.3 按代码逐条核对过一遍）。

- §8 一致性校验 CLI：`count/ids/sample/repair` 四模式尚未实现（现有 `verify` 只校验 ODS/轨迹表）→ A7/A9 无法执行；
- `lag_ms` 仍是「最近一条」gauge，p99 需要 histogram（Flink 无内置，需自建或落 Prometheus）；
- GaussDB 实机未验证（沙箱为 PG 15），`max_slot_wal_keep_size` 与 pgoutput 行为待现场复核；
- 轨迹 payload 的 `route_gantries/route_sections/route_truncated` 仍无生产者（需在 sink 内由轨迹点算门架序列）；
- CDC 侧指标（`cdc_lag_bytes`、`slot_wal_status`、`unsyncable`）——失败退出已可观测（B-3），但积压不可观测；
- 2 亿数据集下的 A8 压测未执行。

## 21. v0.3.1 修订记录（第三轮评审后）

| # | 修订 | 对应问题 |
|---|---|---|
| 1 | 版本语义更正：无版本 `PUT` 不会把 `_version` 重置为 2，而是 +1 污染版本空间 | 架构 M11 |
| 2 | 契约示例删除 `before` 字段，`eventId` 示例对齐实现 | 架构 m1 |
| 3 | 月索引枚举改 `GET /{prefix}-*/_alias`（按索引名），并说明未挂别名索引的漏删风险 | 架构 B3 / 可实施 B10 |
| 4 | `_mget` 改索引通配，明确多索引别名必 400 | 架构 B4 |
| 5 | 称重 `vehicleTypeCode` 改 `vehicletypecode`(keyword)，禁止塞 short | 架构 M9 |
| 6 | 模板必须无 `index.lifecycle.name`，安装后校验 `_ilm/explain` | 架构 B6 |
| 7 | Kafka 发送失败必须抛出，禁止写 DLQ 后继续 | 架构 B7 |
| 8 | `max_slot_wal_keep_size` 全文统一 16GB，DDL 真正生效 | 可实施 B6 |
| 9 | 吞吐口径改为实测：capture ≈50/s，批量化为待办 | 架构 M2 |
| 10 | 门架日增改实测值（两日 256 万 / 日均 128 万） | 架构 m4 |
| 11 | 回滚章节删除"槽位保留 24h"的错误表述 | 可实施 m4 |
| 12 | §14.2/14.3/17.C 标注未交付项与可执行命令 | 可实施 B1/B2/M7 |
| 13 | §18 处置表更正 ②③⑤⑯ 的"已处置"为"未处置" | 可实施 B1 |
| 14 | §20 单测口径改 59（含 IT），Outbox 手测标注不可复现 | 架构 m2 |

## 22. v0.3.2 修订记录（代码实现对齐）

本轮只改代码与验证口径，不改架构结论。逐条对应 §18 处置表里此前标注"未处置"的项。

| # | 修订 | 对应问题 | 验证方式 |
|---|---|---|---|
| 1 | `EsBulkSink` 月索引枚举由 `_cat/indices` 改为 `GET /{prefix}-*/_alias`，按索引名而非别名判断 | 架构 B3 | `EsBulkSinkIT.shouldDeleteFromUnaliasedMonthIndex` 5/5 |
| 2 | `EsBackfillCli` 标识符加双引号、429 指数退避、error-file 默认值补全 | 可实施 B7 | 手工回灌 3 月索引 |
| 3 | `SearchDocumentMapper` 时间戳统一 `Asia/Shanghai`，消除 8 小时漂移 | 架构 M6 | `TimeSupportTest` |
| 4 | `DebeziumCapture` 传输故障不再写 DLQ，改为抛出由 Flink 重启重放 | 架构 B7 | 断网演练：作业重启后位点续传 |
| 5 | `TrailFittingJdbcSink` outbox 幂等键改 `OutboxEventId`，跨月补 D 事件 | 可实施 B5 | 模拟器 6 条轨迹变更 → 6 U / 4 D outbox |
| 6 | `OutboxRelay` 增加 epoch 代际，`sourceSeq = epoch*10^12 + id` | 架构 B8 | 重建 outbox 表后 seq 由 1000000000002 升至 2000000000003（**该方案 v0.3.3 已废弃**：实测守护无效，见 §23#7） |
| 7 | `CdcCaptureMain` 增加位点连续性闸门，位点回退即失败而非静默重放 | 可实施 B9 | 单测 + 手工 kill -9 |
| 8 | `EventParseFunction` 在解析阶段校验 `sourceSeq > 0`，坏事件以 `bad_source_seq` 进 DLQ | 可实施 M5 | 单测 |
| 9 | `TrailVerifier` outbox 统计改 v2 表，并新增「已产生变更事件」「无积压」两项检查 | 可实施 m3 | 全链路校验报告 PASS |
| 10 | 模板移除 ILM 配置，`es-admin` 安装后校验 `_ilm/explain` 为 `managed:false` | 架构 B6 | 3 前缀 × 3 月索引重建后 `_ilm/explain` 确认 |
| 11 | `EsBulkSink.close` 失败时打印丢失条数并升 ERROR，收尾输出累计计数 | 可实施 m6 | 代码审查 |
| 12 | 单测口径改实测 64（IT 单独门控，需 `ES_URL` + JDK 11） | 架构 m2 | `mvn -o test` |
| 13 | 轨迹 outbox payload 按投影注册表展开，补齐 17 列 + `point_count`/首末点时间 | 可实施 B5 / ⑤ | `TrailOutboxPayloadTest` 4 例 + 本地 E2E |
| 14 | Outbox DDL 拆到 `05-outbox-v2.sql`，E2E 建表后轨迹链路才真正跑通 | 可实施 B1 | `run-local-e2e.sh 30 4` 结论 PASS（90 轨迹 / 278 outbox） |
| 15 | `TrailVerifier` 新增「Outbox 已产生事件」「无积压」两项；本地 E2E 关闭积压检查（链路无 relay） | 可实施 m3 | E2E 报告 12 项检查全 OK |

## 23. v0.3.3 修订记录（第四轮评审后）

第四轮复审抓到的都是「跑不起来」级别的问题——CDC 腿从来没通过，而文档一直写着全链路 PASS。
本轮以「能跑 + 有实测证据」为准，逐条如下。

| # | 问题 | 根因 | 修复 | 证据 |
|---|---|---|---|---|
| 1 | CDC 引擎启动即失败 `The 'name' value is invalid` | `DebeziumCapture.properties` 22 条配置里没有 `name` | 补 `name=car-monit-cdc-v2` | `cdc-acceptance.sh` A1 |
| 2 | `snapshot.mode=no_data` 被 PG connector 拒绝 | 该取值属于 MySQL/SQLServer，PG 只认 always/never/initial_only/initial/custom | 改 `never`（文档 §6.1/§6.3 同步更正） | A1 |
| 3 | **每条真实变更都进 DLQ**，ES 一条数据都没有 | `JsonRecordMapper` 直接读 `root.source`，而 `record.value()` 是 Debezium 信封 `{schema,payload}` | 先拆信封再取 op/source/after | A2/A3 + `JsonRecordMapperTest` 4 例 |
| 4 | 心跳每 10s 被当成变更写 DLQ（一天 8640 条） | 心跳 payload 只有 `ts_ms`，没有 source | 识别 `Heartbeat` schema 并跳过 | A2「DLQ 未污染」 |
| 5 | **CDC 时间整体早 8 小时、月末落错月索引** | Debezium 把无时区 timestamp 按 UTC 编码，`toEpochMillis(Number)` 又当绝对时刻放行 | 按 UTC 还原墙上时间后重新锚定到 Asia/Shanghai | 边界行 `2026-10-31 20:00` → `202610` 索引、`1793448000000` |
| 6 | CDC 挂了进程不退，容器长期 Up 却无数据 | 完成回调只打日志；主线程 `join()` 自己 | `assertAlive()` + 主循环每秒巡检，失败即抛 | A6 |
| 7 | 版本号 `epoch*10^12+id` 守护实测无效（重建后版本重复、回填超过 last_id 漏判） | epoch 只在构造时读一次，无栅栏 | 改用独立序列 `search_sync_outbox_v2_version_seq`，与 outbox 表解耦（**取号点仍在 relay，v0.3.4 改为写入侧，见 §24#2**） | relay 重启/重建后版本仍单调 |
| 8 | 409 全并入 `dedup_drop`，版本污染不可见 | 未区分「同版本重放」与「有更大版本」 | 解析 `current version [N]`，更大则计 `version_pollution` 并采样告警（**该分类 v0.3.4 已推翻**：external_gte 下 409 只可能是「我们更小」，乱序与污染同形，见 §24#5） | checkpoint 日志新增该计数器 |
| 9 | 月索引解析失败时退化为「当月单索引」，删除静默漏删 | 非 404 只告警 | 改为抛异常触发 checkpoint 重放 | 代码审查 |
| 10 | DLQ 只写不消费，7 天后物理消失 | 无重放通道 | 新增 `dlq-replay` 子命令（`--dry-run`/`--error-type`/`--limit`） | `dlq-replay --dry-run` 扫描 20 条 |
| 11 | `es-admin` 把任何 400 当成功 | `r.ok() || r.status()==400` | 只认 `resource_already_exists_exception` | 建索引日志 |
| 12 | 文档承诺「安装后校验 `_ilm/explain`」但代码没有 | 未实现 | `es-admin` 收尾回读 `_ilm/explain`，`managed=true` 即返回 4 | 实测「ILM 校验通过」 |
| 13 | 轨迹 outbox payload 与 sink 两份实现并存（又漂回 18 vs 8 列） | 抽了公共类但模拟器仍手抄 | 两边都走 `TrailOutboxPayload.of()` | `TrailOutboxPayloadTest` 4 例 |
| 14 | 跨月删除事件 key 无单调分量，`X→Y→X→Y` 时第二条 D 被去重吞掉 | 内容相同即 key 相同 | D 事件 key 追加 `search_sync_outbox_v2_delete_seq` | 代码 + DDL |
| 15 | `es-backfill` 用 `SELECT *` 且无排序 | 未按投影取列 | 只取投影列 + 轨迹按 `extime` 升序（最新最后写，覆盖旧行） | 回灌 21.4 万行 errors=0，文档含 `point_count`/首末点时间 |
| 16 | DDL 顺序在四个入口不一致（`init-db.sh` 漏 04） | 拆文件时未同步 | 统一为 01→02→03→05→04，04 声明不依赖 05 | 四个入口一致 |
| 17 | A1–A9 声称「对应脚本用例」但脚本不存在 | 未交付却写成已交付 | 交付 `scripts/cdc-acceptance.sh`（v0.3.5 起编号 C1–C6、16 项断言），A7–A9 在 §14.4 明确标「未覆盖」 | 16/16 PASS |

> 仍未闭环（已在 §20.4 列明）：`consistency` CLI（A7/A9）、CDC 侧积压指标、`route_gantries` 生产者、2 亿级 A8 压测。

## 24. v0.3.4 修订记录（第五轮评审后）

第四轮复审剩余问题的共同点是：**代码能跑，但断言证明不了它跑对了**。本轮只做两件事——
把「恒真断言」换成能失败的断言，把「说法与实现不符」的地方改成实现。

| # | 问题 | 根因 | 修复 | 证据 |
|---|---|---|---|---|
| 1 | `05-outbox-v2.sql` 建表必然失败 | `version` 列的 `DEFAULT nextval(version_seq)` 在建表时即解析序列，而两个序列定义写在 `CREATE TABLE` **之后** | 三个序列全部上移到建表之前；删除无引用的 `search_sync_outbox_v2_epoch` 死表 | 空库连跑两次 `psql -f`：`CREATE TABLE`/`CREATE INDEX` 全成功，重复执行仅 NOTICE；插入两行拿到 `version=100000000000001/2` |
| 2 | 多 relay 下版本可能反转（I-1） | 版本号在 relay 发送时 `nextval`，`FOR UPDATE SKIP LOCKED` 切分顺序 ≠ 取号顺序，同一 pk 的 id=6 可能拿到比 id=5 更小的号 | 取号点移到**写入侧**：`version` 列 `DEFAULT nextval(version_seq)`，sink / 模拟器插入时都不写该列；relay 只 `SELECT "version"` 透传 | `OutboxRelay` 已无 `nextval`；A4 断言「本轮 9 条全部 SENT」且 `_version==sourceSeq` |
| 3 | A4 恒真（B-2 / M-1） | `[ AFTER -lt BEFORE ] \|\| [ PENDING -eq 0 ]`：没有待发数据时直接判过；且全表计数会被历史残行带偏 | 拆成 3 条独立断言：① 本轮新增 PENDING>0（不足则用模拟器造真实轨迹变更）② 本轮行全部 SENT 且 rc∈{0,143} ③ trail topic offset 增长 | 实测「本轮新增 9 条 → 排空 9 条全部 SENT → offset 38→47」 |
| 4 | A3/A5 读历史消息（M-2） | `--from-beginning --max-messages 1` 取的是 topic 最老一条，上一轮的旧事件照样过契约断言 | 新增 `kafka_consume_at`，从 A2 记录的 `BEFORE_FEE` offset 读本轮消息 | 契约断言绑定的 `eventId/pk` 与 A2 那次 UPDATE 一致 |
| 5 | 409 分类不成立（I-2） | `external_gte` 下「版本相等」不会 409（直接接受），所以「`current==ours` → dedup」分支不可达；而 `current>ours` 既可能是正常乱序也可能是版本污染，**无法区分** | 409 统一计 `stale_reject`（只做速率告警）。~~`dedup_drop` 改由 `result=noop` 计数~~ —— **该改法 v0.3.5 已推翻**：`index` 请求永不返回 `noop`，指标恒为 0，见 §25#1 | `EsBulkSinkIT` 5/5 |
| 6 | A6 测的是 SIGTERM，不是崩溃（M-3） | 杀进程只验证关闭钩子，与「引擎死了容器还 Up」无关 | 新增 `--fail-after-ms` 故障注入（`DebeziumCapture.injectFailure`）：引擎标记死亡但 JVM 不动，主循环必须 `System.exit(1)` | A6 两条断言：SIGTERM 退出 + 注入故障后 `rc=1` |
| 7 | 断言条数不守恒（M-4） | `--skip-es` 分支与若干 `if` 无 `else`，漏掉的用例不计数 | A1 补 `else`；A5 的 ES 不可达分支补记两条；脚本末尾自校验 `TOTAL == EXPECTED`（14 / `--skip-es` 12） | 实测「通过 14 项，失败 0 项（共 14/14）」 |
| 8 | `05-outbox-v2.sql` 缺 `SET search_path`（B-1/B-5/B-6） | `init-db.sh` 一个文件一个会话，search_path 不继承 | 文件首行 `SET search_path TO jl_data01` | 建表后 `\dt jl_data01.*` 可见，`public` 无残留 |
| 9 | 文档命令照抄必失败（C1） | §17.C 的 jar 写成 `flink-trail-tools-1.0.0.jar`，实际在 `模块/target/` 下 | 全部改成 `模块/target/模块-1.0.0.jar`，并注明 cwd = `car-monit-flink/`；补 CDC/relay/验收命令 | `es-admin`、`cdc-acceptance.sh` 返回 0；**`dlq-replay --dry-run` 返回 2**（有 raw 型跳过项时的设计行为），此处原文「均返回 0」是错的，见 §25#6 |
| 10 | §6.3 配置片段缺 `name`（M-7） | 只改了代码没改文档 | 片段补 `name=car-monit-cdc-v2` 并说明缺失后果 | 与 `DebeziumCapture.properties` 逐项对齐 |
| 11 | 单测数 68/73 口径不一（m-5） | 68 是 `mvn test`（surefire 只匹配 `*Test`），`EsBulkSinkIT` 不匹配通配、需 `ES_URL` 才启用 | §20.2 同时列出 68 与 73，并说明 5 条 IT 的门控方式 | `mvn -o test` 68 通过；带 `ES_URL` 跑 IT 5 通过 |
| 12 | 死信重放被写成「万能修复」（I-3） | 文档只说「按原 topic 重投」，没说 400 重投必然再失败 | §7.5 增加「能修/不能修」与 `raw`/`event` 两形态对照表 | `dlq-replay --dry-run` 实测跳过 20 条 `raw` |
| 13 | relay 正常停机被记成异常退出 | `close()` 直接关连接，`pollOnce` 里的 `commit()` 抛 `This connection has been closed` → 线程 `System.exit(2)` | `close()` 先置 `running=false` 并等当前批次结束（≤5s）再关连接；`run()` 在 `!running` 时静默退出 | A4 的 `rc` 稳定为 143（SIGTERM），不再偶发 2 |

### 24.1 本轮验证汇总（2026-12-05 实测）

| 验证 | 命令 | 结果 |
|---|---|---|
| 编译 | `JAVA_HOME=<jdk11> mvn -o -DskipTests install` | 6 模块 BUILD SUCCESS |
| 单测 | `mvn -o test` | **68 通过**，0 失败 0 跳过 |
| 集成 | `ES_URL=... mvn -o -pl flink-trail-search-sync test -Dtest=EsBulkSinkIT` | **5 通过**（合计 73） |
| 验收 | `bash scripts/cdc-acceptance.sh` | **14/14**，退出码 0 |
| 本地全链路 | `bash scripts/run-local-e2e.sh 30 4` | **PASS**，12 项检查全 OK（101 轨迹 / 302 outbox） |
| DDL 幂等 | `psql -f deploy/sql/05-outbox-v2.sql` ×2 | 两次均成功，第二次仅 NOTICE |

> 口径：本表数字均由上面的命令当场跑出，不接受「上一轮跑过」的引用。改动 `05-outbox-v2.sql`
> 后必须重跑验收——序列顺序这类问题只有真执行才暴露。

## 25. v0.3.5 修订记录（第六轮评审后）

第五轮修的是「断言恒真」，第六轮抓到的是**「断言证明错了对象」**：指标永远为 0、验收编号张冠李戴、
文档给的修复路径其实是空操作。本轮把这三类逐条改成「能失败、且失败有意义」。

| # | 问题 | 根因 | 修复 | 证据 |
|---|---|---|---|---|
| 1 | `dedup_drop` 恒为 0，却被写成「唯一可靠去重信号」（架构 B-1） | `noop` 只属于 `_update + detect_noop`；`index` 请求永远返回 `created`/`updated` | 删除该计数器与相关分支，§7.6 改为「ES 侧不可观测，重复率只能从 Kafka 按 eventId 采样」 | 实测同版本同内容连发 3 次：`created` → `updated` → `updated`，无 `noop` |
| 2 | `es-backfill` 是静默空操作（架构 B-3） | 写 `version=0 + external_gte`，目标文档已存在时必然 409；`flush()` 又把 409 当成功 | 拆成两种模式：默认 `version=0` 只补缺失（409 计 `skipped(已存在)`，不算失败）；`--overwrite=true` 先 `_mget` 取当前 `_version` 再写「当前+1」，能覆盖已存在文档（见 #17 为什么不能用序列发号） | 默认模式重跑：`rows=28966 errors=0 skipped=28966`；`--overwrite` 模式：`rows=28966 errors=0 skipped=0` |
| 3 | §9.3 的建表 DDL 是废弃版本（两份评审 B-1） | 手抄了一份：无 `version` 列、序列起点 `1e12+1`、「relay 取号」注释 | 删除手抄 DDL，改为「权威 DDL 只有 `05-outbox-v2.sql`」，只保留 `sim_change_log` | 按旧 DDL 建表后跑 relay → `column "version" does not exist`，rc=2 |
| 4 | `autocreate.mode=disabled` 拦不住 slot（可实施 B-2） | 该选项只作用于 publication；PG connector 在 slot 不存在时自建，且从**当前 LSN** 开始 | ① 文档更正；② `CdcCaptureMain` 增加**槽存在性闸门**（不存在即拒绝启动，需 `--allow-fresh-start` 显式放行）；③ 验收新增「slot 集合不变」断言 | 负向：`--slot=review_bogus_slot2` → `EXIT=1`，`pg_replication_slots` 未新增 |
| 5 | §17.C 的 CDC 命令必失败（可实施 B-3） | 位点文件在 `/tmp`，第二次启动时文件没了而 slot 有进度 → 连续性闸门拒绝；文档没提 `--allow-fresh-start` | 命令改持久路径 `/var/lib/cdc/offsets.dat` 并显式带 `--allow-fresh-start=true` + 说明代价；§6.4 补「位点文件丢失」的机制说明 | 原命令复现 `EXIT=1`；改后能起 |
| 6 | A1–A6 编号在 §1.4 与 §14.4 指两件事（两份评审 B-2/B-4） | 两处都用 A，含义完全不同；§14.4 还写着「只有标 ✅ 才算已验收」 | §14.4 编号改 **C1–C6**（16 项断言），§1.4 增加「自动化状态」列逐条标 ❌/⚠️/✅；明确「C 系列不覆盖 §1.4 的量化判据」 | 16/16、14/14 实跑；§1.4 的 A1/A2/A8 明确标未自动化 |
| 7 | §15 的「`DROP TABLE CASCADE` 会删序列」与实测不符（两份评审 M-4） | 三个序列没有 `OWNED BY`，只是 `DEFAULT` 引用的普通依赖（`pg_depend.deptype='n'`） | 按事实改写：真正会回退版本的是 `DROP SEQUENCE`/`ALTER SEQUENCE RESTART`/`DROP SCHEMA CASCADE`/只还原表的部分恢复；并补「`TRUNCATE` 会丢未发送 PENDING」 | 实测 `DROP TABLE ... CASCADE` 后三个序列仍在、`last_value` 保留 |
| 8 | `dlq-replay` 无法重放 `fee_enter`/`fee_exit`（架构 I-3） | `TABLE_TOPIC` 只登记 7 张表 | 补两张表 → `search-sync-v2-fee` | 代码核对 + 重放计数 |
| 9 | bulk delete 会把不存在的月索引「造」出来（架构 I-4） | `resolveIndices` 无条件把当月索引并入删除列表；ES 对 delete 不存在的索引返回 404 但会建索引 | 去掉「无条件补当月」，只删已存在的索引 | 实测 delete 不存在的索引 → 404 + 索引被创建；改后不再产生空索引 |
| 10 | `deleted` 按 bulk item 计数（架构 m-2） | 一条删除放大成 N 个月索引 item | 每批用 `Set<docId>` 去重，按文档计数 | 代码审查 |
| 11 | `dlq-replay` 重投丢 key（架构 m-3） | 用了两参 `ProducerRecord` | key 改为 `table:pk`，与在线写入同分区 | 代码审查 |
| 12 | §6.4 的位点机制描述不存在（可实施 M-6） | 写的是 Kafka Connect 的 `RecordCommitter`，实现是 `DebeziumEngine` | 按实现改写：`offset.flush.interval.ms` + 异常即退出 + 位点不推进 | 代码核对 |
| 13 | §17.C 缺 sync 作业命令、缺 JDK 11 说明（可实施 M-1/M-5） | — | 补 `SearchSyncJob` 提交命令；开头加 `export JAVA_HOME=<jdk11>` 并说明「运行也要 11」 | 默认 java 20 下 C5 两项失败，切 11 后全绿 |
| 14 | `dlq-replay` 退出码 2 未文档化（可实施 M-2） | `return skipped > 0 ? 2 : 0` | §7.5/§17.C 写明退出码语义；修正 §24#9 的错误证据 | 实测 `扫描 39 / 重放 19 / 跳过 20`，`EXIT=2` |
| 15 | A3 读消息超时 15s，负载下误报（可实施 M-8） | `docker exec` 起 JVM 在 CPU 竞争下超 15s | 超时放宽到 60s，外层 `timeout` 70/75s | 并发回灌时复现过一次误报，改后未再出现 |
| 16 | `--fail-after-ms` 是生产代码里的测试钩子（架构 I-6） | 未加防护 | 保留（A6 依赖它，且后果可见不静默），在 §12 与参数注释里标明「验收专用，生产禁用」 | 误传时进程 5s 后 rc=1，日志有明确 ERROR |

| 17 | **回填用 outbox 序列（1e14）发号会永久压死 CDC 腿**（架构 B-4） | CDC 的 `sourceSeq` 是 WAL LSN（实测 `3.5e11`），比 1e14 小 3 个数量级；回填 fee/flow 后，后续在线事件全部 409，要追平得等约 100TB WAL | 改为「当前 `_version`+1」（保留原版本域），见 #2 的两种模式 | 回填 fee 一天后 `_version=1`；再触发一次 CDC 变更 → 文档版本升到 `350526103792`、`payfee` 与库一致（**没有被挡住**） |
| 18 | §6.5 承诺「`version=0` 保证 backfill 不覆盖增量」与本轮改动冲突（架构 B-5） | 上一版把回填版本改成最大号，并行跑会用旧快照覆盖新值 | 默认模式恢复 `version=0`，并在 §6.5 明确「并行回填禁止 `--overwrite`」 | 文档一致性核对 |
| 19 | compose 的 `cdc` 服务在本轮加闸门后永远起不来（可实施 N-1） | `04-cdc-v2.sql` 不建槽、位点卷首次为空、命令无放行参数 | `04-cdc-v2.sql` 新增第 3.5 段**预建复制槽**（幂等），compose 注释说明前置；首启无需放行参数 | `psql -f 04-cdc-v2.sql` 重跑输出「逻辑复制槽已存在，跳过」；新库建槽实测成功 |
| 20 | 文档里没有建槽命令，唯一可执行路径又关掉了防护（可实施 N-2） | §6.2 只有 `CREATE PUBLICATION` | §6.2 补 `pg_create_logical_replication_slot(...)`；§17.C 的 CDC 命令去掉 `--allow-fresh-start=true` | 按 §17.C 第 4 条执行，无放行参数即可起（slot 由 04 建好），日志到 `Processing messages` |
| 25 | 位点 LSN 超前于槽位时静默跳过一段（架构终审建议） | 位点文件与槽不匹配（跨环境搬运、重建过槽）时，Debezium 从位点 LSN 开始等，中间变更全丢且无日志 | `assertSlotExists` 增加「位点 lsn > 槽 confirmed_flush_lsn 即拒绝」；放行需 `--allow-fresh-start` | 造一个 lsn+100MB 的位点文件 → `EXIT=1`，提示「记录的 LSN 51/A3401A60 大于复制槽」；正常位点仍可启动 |
| 26 | `04-cdc-v2.sql` 建槽失败会让整个脚本失败，堵死 Outbox-only 回退 | 老内核无逻辑解码 | 建槽包 `EXCEPTION WHEN OTHERS` → 降级为 `WARNING` 继续执行，并提示只能走 Outbox-only | 在已有槽的库重跑：`NOTICE 已存在，跳过`，rc=0 |
| 27 | `--overwrite` 的「禁止并行」只有文档约束；`VersionPlanner` 缓存跨批不清会 OOM | 无运行时保护；`current` 只增不清 | 加启动 WARN；`prefetch` 每批先 `clear()` | 代码审查 + 960 万行场景推演 |
| 24 | **位点连续性闸门本身建立在错误前提上**（本轮自查） | 旧假设「位点文件丢了 → Debezium 从当前 WAL 位置开流 → 跳过一段」。实测：只要 slot 在，pgoutput 从 slot 的 `confirmed_flush_lsn` 续读，不跳过任何变更 | 删除该检查，闸门只保留「复制槽必须存在」；`--allow-fresh-start` 语义收窄为「允许 Debezium 自建槽」 | 停采集 → 改一行 → 删位点文件 → 重启：fee offset 48→49，事件 `payfee=151.75` 与库一致；缺槽时 `EXIT=1` 且不新建槽 |
| 21 | §14.4 仍留 A7–A9，与 §1.4 同号异义（两份评审 N-3） | 只清了 A1–A6 | 删除该表，验收判据只在 §1.4 定义一次 | 全文 `A7/A8/A9` 只剩 §1.4 |
| 22 | 脚本头注释与 `say` 标签仍是 A1–A6（可实施 N-4） | 改编号时漏改脚本 | 统一改 C0–C6 | `grep 'say "C'` 七处 |
| 23 | 位点路径两套写法（可实施 N-5） | 文档 `/var/lib/cdc` vs compose `/data/cdc` | 统一为「容器命名卷 `/data/cdc`，裸机 `/var/lib/cdc`」 | 文档一致性核对 |

### 25.1 本轮验证汇总（2026-12-05 实测）

| 验证 | 命令 | 结果 |
|---|---|---|
| 编译 | `JAVA_HOME=<jdk11> mvn -o -DskipTests install` | 6 模块 BUILD SUCCESS |
| 单测 | `mvn -o test` | 68 通过 |
| 集成 | `ES_URL=... -Dtest=EsBulkSinkIT` | 5 通过（合计 73） |
| 验收 | `bash scripts/cdc-acceptance.sh` | **16/16**，rc=0 |
| 验收（无 ES） | `bash scripts/cdc-acceptance.sh --skip-es` | **14/14**，rc=0 |
| 槽闸门负向 | `--slot=review_bogus_slot2` | `EXIT=1`，未新建槽 |
| 回填（默认） | `es-backfill --table=trail --from=2026-12-05 --to=2026-12-06` | `rows=28966 errors=0 skipped=28966`（已存在按规则跳过） |
| 回填（修复） | 同上 + `--overwrite=true` | `rows=28966 errors=0 skipped=0`，文档 `_version` 在原域内 +1 |
| 回填不挡在线事件 | 回填 fee 一天 → 触发一次 CDC 变更 | 文档版本 `1 → 350526103792`，`payfee` 与库一致 |
| 建槽 DDL | `psql -f deploy/sql/04-cdc-v2.sql` | 幂等；新库实测创建 `pgoutput` 槽成功 |
| 本地全链路 | `bash scripts/run-local-e2e.sh 30 4` | PASS，12 项检查 |

> 本轮仍**未**闭环（与 §20.4 一致）：`consistency` CLI（A7/A9）、CDC 积压指标、`route_gantries` 生产者、
> 2 亿级 A8、§1.4 的时延/幂等/乱序/70s 重放等量化判据的自动化。
