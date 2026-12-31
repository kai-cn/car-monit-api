# 76 - COPY FREEZE 零 WAL 装载、去 dim 三菜单 50M 重测与 produce 千万轨迹优化实测方案（2026-12-31）

> 本文为用户要求的「先制定实测方案」交付物。参考依据：
> - `docs/flink/59-feerecords-ext造数索引极限优化-20261227.md`（`3e996974` / `87_freeze_200m.sh`）
> - `docs/flink/59-2亿trail_fitting造数索引与查询实时轨迹性能实测-20261227.md`
> - 提交 `0adf52634a5eb64358cdadf5a69e7f942c9707eb` 及本地分支后续演进的 `96a/96b/97/98` 系列脚本
> - 50M 对比基线：`docs/flink/57-5000万三表性能实测与优化复测-20261227.md`

---

## 1. 目标与范围

1. **produce 模式 1000 万轨迹性能优化与测试**：在 4 vCPU / 8 GiB cgroup 硬配额下，继续优化 produce→Kafka→Flink→PG 的端到端吞吐与版本/patch 写放大，完成一轮 1000 万全量落库与质量抽检，并针对新定位热点做受控 A/B 与（若 A/B 有效）优化后全量复测。
2. **COPY FREEZE 零 WAL 装载 5000 万规模数据**：覆盖 `fee_records + fee_ext`（各 50M 且 1:1）、`zdata_trail_fitting`（50M）、`ods_rt_szdn_snapshot_flow_addcode`（snapshot，50M）。记录装载吞吐、WAL 增量、all-visible 比例、索引构建耗时与内存安全（`oom_kill=0`）。
3. **去 dim 三菜单查询性能重测**：在 3 表各 5000 万行下，验证去 dim 后直连 `ods_szdn_*` 字典表的三菜单查询（列表/导出/SQL `EXPLAIN`），分 **A 组（当前 opt3 索引）** 与 **B 组（doc 57 覆盖索引 + pg_trgm + doc 59 轨迹调优索引）**，与 doc 57/59 同口径指标对比。

## 2. 环境与前置疑点核查（已实机核查）

| 核查项 | 实测结果 | 对方案的影响 |
|---|---|---|
| 沙箱配额 | `/sys/fs/cgroup/cpu.max=400000 100000`（4 核），`memory.max=8589934592`（8 GiB），overlay 256 GB | 所有并发参数、索引内存预算按 4 核 / 8 GiB 计算；`nproc` 显示的宿主核数不可信 |
| `snapshot` 是否维护了分区 | `ods_rt_szdn_snapshot_flow_addcode`：**未分区**（`relkind='r'`，子分区数 `0`），PK `pk_opt2_flow_gantry(big_id)`，UK `uq_opt2_flow_gantry_datauuid(datauuid)` | 非分区表可直接单事务 `TRUNCATE + COPY FREEZE`，无需 leaf 路由 |
| `fee` / `fee_ext` 是否分区 | 均为普通表（`relkind='r'`，0 子表）；`fee` 有 PK `big_id` + UK `cid`，`fee_ext` 有 PK `big_id` | 同 doc 59 `87_freeze_200m.sh`，保留 PK/UK，单线程 `--freeze=true` |
| `zdata_trail_fitting` 分区 | **已按月分区**，但分区键为 **`entime`**，子分区名 **`zdata_trail_fitting_v3_pYYYYMM`**（当前 12 个 leaf），PK **`(cid, entime)`**（`_pkey`），二级索引 `_cid_idx` / `_extime_idx` / `_plate_extime_idx` | 旧 `90/91/98` 脚本按 `extime` 建无 `_v3_` 分区、PK `(big_id,extime)`，**禁止直接执行**，必须做 codev3 适配 |
| `wal_level` | 当前 `logical`（供 CDC 逻辑复制槽使用），`full_page_writes` 当前压测期为 `off` | 零 WAL 必须切 `minimal` + `max_wal_senders=0` 并**重启 PG**；期间停 CDC/SearchSync/OutboxRelay/三端 |
| `cid` 列类型 | 主表与 `fee` 的 `cid`、`snapshot` 的 `datauuid` 均为 **`uuid`** | bulk 必须 `--copy-format=binary`；默认 text COPY 会把 `byte[]` 写成 `\x` bytea 文本导致 uuid 报错 |

### 2.1 关于 snapshot 分区维护的结论与边界

当前代码契约（Flink `RawOdsJdbcSink` 实时写入 SQL、去 dim 后 `OdsRtSzdnSnapshotFlowAddcodeMapper.xml`）都直接引用非分区单表 `jl_data01.ods_rt_szdn_snapshot_flow_addcode`。若给 snapshot 加月分区（键 `snapshottime`），PG 要求 PK/UK 必须包含分区键，现有 `big_id` 单字段 PK 与 `datauuid` 全局 UK 必须改为 `(big_id, snapshottime)` / `(datauuid, snapshottime)`，会影响幂等去重与按 `big_id` 单键查询契约。**本轮实测保持 snapshot 非分区现状**，如实记录该结论；3 年 80 亿行场景的分区改造作为后续独立评估项（需同步改幂等键与查询条件）。

### 2.2 COPY FREEZE 零 WAL 的硬前提与「追加」关系说明

1. `COPY ... WITH (FORMAT binary, FREEZE)` 只有在目标表（或 leaf 分区）**在同一个事务内被 `TRUNCATE`** 时才真正冻结新页并享受堆页 all-visible；对非空表追加无法触发 FREEZE 语义。
2. 零 WAL 必须 `wal_level=minimal` + `max_wal_senders=0`；仅 `wal_level=replica/logical` 下即便 FREEZE，索引维护仍写 WAL（59 报告实测 5M 写 3,744.9 MB）。
3. 装载+建索引全过程**不能发生 checkpoint**（否则 relfilenode 被 checkpoint 落盘后，后续建索引重新写 WAL）。`TableChannel`/`PipelinedCopyTarget` 在写事务内先执行 `TRUNCATE` 再 `COPY`，提交后不 checkpoint 直接建二级索引即可保持零 WAL；靠 `checkpoint_timeout=24h`、`max_wal_size=64GB` 阻断自动 checkpoint。
4. 因此本轮 50M 装载采用**受控全量重建至精确 50,000,000**（与 doc 57 同口径），而不是对非空表追加。仓库同时保留 `deploy/repro/opt3/27_bulk_append_50m.sh`（普通 binary COPY 追加模式）供「不清表追加」场景使用，并在报告中对比两者 WAL/可见性差异。

## 3. 对参考方案的 codev3 适配修正（已落代码/脚本）

1. **`BulkDataGenerator` trail leaf FREEZE 路由键修正**：原 `PartitionFreezeChannel` 按 `plan.getExitTime()`（extime）选分区，在 codev3 按 `entime` 分区的表上跨月行程（约 0.4%）会报 `row is out of bounds`。已改为按 **`plan.getEntryTime()`** 路由，且 `TrailPartition.contains` 固定使用 `Asia/Shanghai`（与 `FastTime.OFFSET_SECONDS=+8h` 写入墙钟严格一致）。
2. **新增 `--trail-partition-months=yyyyMM,yyyyMM,...`**：leaf FREEZE 只加载并打开目标月份 leaf 的连接（默认会把全部 12 个预建分区各自 `TRUNCATE` 并各开一条 COPY 事务）。本轮只传 `202509,202510,202511`，不触碰 202611 之后的预建空分区。
3. **二级索引构建与挂载**：不沿用旧 `97_trail_parallel_indexes.py` 的 `size>=1MB` 过滤与父表 `CREATE INDEX IF NOT EXISTS`（父索引已存在时不会挂载新子索引）。改为：
   - PK 约束（`zdata_trail_fitting_v3_pkey (cid, entime)`）保留不动，避免 `ATTACH PARTITION` 的唯一约束绑定限制；
   - 非 PK 二级索引在父表 DROP（自动清理所有子索引）→ 装载后逐目标 leaf 并行 `CREATE INDEX`（受控 `concurrency × maintenance_work_mem`）→ 父表显式 `ALTER INDEX ... ATTACH PARTITION` 挂载子索引（或子索引名与父定义严格匹配后用父表 DDL 自动挂载并逐分区 `pg_index` 核验 `indisvalid`）。
4. **trgm GIN 防 OOM**：GIN 不支持并行 worker；8 GiB cgroup 下采用 **`maintenance_work_mem=512MB`、`max_parallel_maintenance_workers=0`**，跨分区并发上限 2 路（峰值排序内存约 1 GB），建索引期间停止 API/Backend/前端/Flink 等大 JVM（吸取 doc 59 两次 OOM 教训），全程检查 `memory.events` 的 `oom_kill=0`。
5. **`zdata_location_dict(standard_code)` 普通 btree 索引**：`opt2_trailpoints_json` 解码 UDF 依赖该索引（doc 59 实测加索引后 1000 行解码 2.5s→0.69s），纳入 B 组核验与索引项。

## 4. 阶段 A：produce 模式 1000 万轨迹优化与测试

### 4.1 A0 当前 10M 全量运行（执行中）

- Flink v21（group `flink-trail-opt3-v21-10m`）+ producer `--mode=produce`：
  - `--trips=10000000 --duration=86400 --rate=5000 --time-scale=600 --drain-seconds=120`
  - 已叠加代码优化：`TimeSupport.parse` 零异常快路径、`DictionaryBroadcastFunction` 去每事件 Kryo 反序列化、`Opt2OdsMapper`/`TableSchema`/`EnvelopeParser` Map 直读与预编译、`RawOdsJdbcSink` 与 `TrailFittingJdbcSink` 单模板 `addBatch()` 重写、关 `sink.raw.predelete.enabled`、`trail.close.debounce.ms=10000` 闭合防抖（20 万趟对比中把 `version_no=1` 从 2.3% 提升到 95.8%，patch 降 95%，平台时间从基线 ~383s 降到 ~257–262s）。
  - PG：`wal_buffers=256MB`、`wal_compression=pglz`、`synchronous_commit=off`；Kafka `device-raw-data` `retention.ms=6h` 防积压误删。
- 监控口径：轻量 `pg_stat_user_tables.n_tup_ins` + 轨迹 `cid_anchor` 增量 + Kafka offset；每 10 分钟检查 `oom_kill`、磁盘余量、checkpoint 状态；落库追平后做一次精确 `count(*)`。
- 产出：精确 10M 落库行数、produce/纯消费/端到端 trails/s、WAL 与 CPU/CFS throttling、版本分布（v1/v2/v3）与 patch 数量、`TrailQualityVerifier.java` 抽检 JSON（`trailpoints_bin` 解码、pointUuid 唯一性、时间有序、速度异常、锚点覆盖、8 态分布）。

### 4.2 A1 新定位热点的优化与受控 A/B

在 A0 长跑中实测观察到两点：
- 早期新写入且未 ANALYZE 的月分区（如 `p202612`）在 `selectCurrentBatchStmt` 去掉 `entime` 条件后，`cid = ANY(?)` 通用计划退化为 Seq Scan（该分区累计 `seq_tup_read` 曾达 93 亿行；近期 ANALYZE 后已恢复索引扫描，但跨月新分区仍可能复发）。同时 `cid = ANY(?)` 不带 `entime` 范围会让规划器 Append **全部 12+ 个月分区**（每批 500 cid 触发 12+ 次索引探测）。
- 4 核 CFS 下 producer 与 Flink 争用（并发期 producer ~1.18 核、Flink ~1.73 核、PG ~0.6 核），JDBC sink 的往返次数与单批大小影响 PG 每行开销。

**优化项 O1（跨分区 `cid` 反查加分区裁剪宽窗口）**：在 `TrailFittingJdbcSink` 的 `batchLookupCurrents` 恢复**宽窗口 `entime` 过滤**（按批次 `minEnt - 62 天` 至 `maxEnt + 62 天`，窗口跨度约 5 个月分区）：
- 分区裁剪把 Append 从 12+ 个分区缩到 2~5 个活跃分区，杜绝在无关空/冷分区上生成 Seq Scan 通用计划；
- 62 天缓冲远大于行程时长与常规跨月修订（跨月修订 IT 场景 `2026-12-20 → 2027-01-05` 仅 16 天），保留 `cid` 主过滤不丢修订；并补跑 `TrailFittingPatchDrillIT`（`drill.rows=5000`）验证 `version_no` 与跨月 patch 不漏。
- 配套：sink 初始化时对新写入月分区执行一次轻量 `ANALYZE` 或依赖现有 autovacuum 触发阈值核验。

**优化项 O2（JDBC 批次吞吐参数调优）**：对比 `jdbc.batch.size=4000, chunk-rows=500`（A0 参数）与 `jdbc.batch.size=8000, chunk-rows=1000`（减少 `executeBatch` 网络往返与 ODS 批量提交次数），同时测 `trail.close.debounce.ms=10000` 保持版本稳定。

**A/B 方法**：清理回 682 基线后，固定 `--rate=5000 --time-scale=600 --trips=1000000`（100 万趟受控对比，约 25–30 分钟/轮），对比纯消费 ODS events/s、trails/s、E2E 平台时间、PG CPU 与 `seq_tup_read` 增量。若 A/B 有显著正收益（≥5%），将胜出版本用于 **1000 万轨迹优化复测**（或并入下一次 10M 窗口），形成「优化前 10M vs 优化后 10M」对比；若受 4 核物理瓶颈收益 <5%，如实记录负结果不硬凑。

## 5. 阶段 B：50M COPY FREEZE 零 WAL 装载与去 dim 性能重测

### 5.1 前置清理与磁盘预算

- A 阶段完成取证后：
  1. 停止 Flink trail 作业、OutboxRelay、CDC/SearchSync、API(9902)、Backend(9989)、前端(8080)，保留 `cmt-pg18`、`cmt-kafka`、`redis-single`（Redis 可在建索引关键期也短暂停掉，跑 API 基准前启动）。
  2. TRUNCATE 非目标压测残留（10M 的 8 主 ODS + 4 ext + anchor + patch + outbox），`TRUNCATE` trail 非 legacy 或随 trail leaf FREEZE 清空目标月分区；重建 Kafka `device-raw-data` topic 清空约 60GB 历史消息（此时 CDC 已停、无消费者依赖）。
  3. 记录清理后 `df -h` 与 `pg_database_size('traffic')`。预算：50M 四表 heap+索引约 85–110 GB（snapshot ~18G、fee ~13G、fee_ext ~27G、trail 50M 含索引 ~35–45G），清理后磁盘可用 >170 GB，安全余量充足。
- 备份 `zdata_trail_fitting` 682 行 legacy 基线（`COPY TO` 文件存证据目录）以备后续 legacy 对照恢复（本轮 trail 目标行数以精确 **50,000,000** 为准）。

### 5.2 PG 零 WAL 装载参数窗口

```sql
ALTER SYSTEM SET wal_level = minimal;
ALTER SYSTEM SET max_wal_senders = 0;
ALTER SYSTEM SET autovacuum = off;
ALTER SYSTEM SET full_page_writes = off;
ALTER SYSTEM SET checkpoint_timeout = '24h';
ALTER SYSTEM SET max_wal_size = '64GB';
ALTER SYSTEM SET maintenance_work_mem = '1GB';
ALTER SYSTEM SET max_parallel_maintenance_workers = 2;
```
执行后 `docker restart cmt-pg18`（`shared_buffers=1536MB` 保持不动），确认 `SHOW wal_level='minimal'`。记录起点 `pg_stat_wal.wal_bytes`、`pg_wal_lsn_diff(pg_current_wal_lsn(), '0/0')` 与磁盘用量。
在零 WAL 窗口内**禁止手动 CHECKPOINT**，并用 `pg_stat_activity` 确认无其他会话对这四表做写入。

### 5.3 三张表装载步骤与顺序

1. **fee + fee_ext 各 50M（非分区表，1:1）**
   - 先删 `fee` 的非 PK/UK 二级索引（`ix_opt2_flow_fee_time`、`ix_opt2_flow_fee_plate_time`、`ix_opt2_flow_fee_gantry_time` 等，按 `pg_indexes` 动态列出非 PK/UK 删除），保留 `pk_opt2_flow_fee` 与 `uq_opt2_flow_fee_cid`；`fee_ext` 保留 `pk_opt2_fee_ext`。
   - 运行参数：
     ```
     --mode=bulk --opt2=true --tables=fee --seed-trails=false
     --table-rows=fee=50000000,fee_ext=50000000 --rows=50000000
     --days=90 --end=2025-11-30T15:59:59Z
     --threads=1 --commit-rows=0 --copy-format=binary --freeze=true --skip-analyze=true
     --seed=20261272
     ```
     （依据 59 报告：`--threads=1` 非流水线单事务 FREEZE 最快，278k 行/s；`fee` 与 `fee_ext` 由 `Opt2RowWriter` 1:1 写入，但注意 `TableChannel` 非流水线模式单线程下 `Opt2RowWriter` 内部 `writeFeeFast` 为 fee 与 fee_ext 各开 `RowTarget` 通道——两表各自在各自连接事务内 `TRUNCATE`+`COPY FREEZE`，满足单写者。）

2. **snapshot 50M（非分区表）**
   - 删非 PK/UK 二级索引（保留 `pk_opt2_flow_gantry` 与 `uq_opt2_flow_gantry_datauuid`）。
   - 运行参数：`--tables=gantry --seed-trails=false --table-rows=gantry=50000000 --freeze=true --threads=1 --commit-rows=0 --copy-format=binary --skip-analyze=true`（同 seed 或独立 seed 均可，`Opt2OdsMapper` 雪花 `big_id` 按 worker 与时刻发号，独立运行无 PK 冲突；`datauuid` 由自然键+时间推导，固定 `--end` 下若与 fee 独立运行，snapshot 与 fee 表之间无跨表唯一约束，安全）。

3. **trail_fitting 50M（codev3 月分区，leaf 直写 FREEZE）**
   - 目标月份 `202509,202510,202511`（`--end=2025-11-30T15:59:59Z`、北京墙钟、`days=90` 覆盖 `2025-09-01 ~ 2025-11-30` 北京墙钟，确保 100% 落入这 3 个月分区）。
   - 保留 3 个目标 leaf 的 `_pkey`（`cid, entime`）主键索引；父表 DROP 3 个非 PK 二级索引 `ix_trail_v3_cid` / `ix_trail_v3_extime` / `ix_trail_v3_plate_extime`（级联清理各子分区对应索引）。
   - 运行参数（leaf 分区多路并行编码+每 leaf 单写线程）：
     ```
     --mode=bulk --opt2=true --tables=trail --seed-trails=true
     --table-rows=trail=50000000 --rows=50000000
     --days=90 --end=2025-11-30T15:59:59Z
     --threads=4 --vehicle-pool=200000 --copy-format=binary --commit-rows=0 --skip-analyze=true
     --freeze=true --freeze-pipeline=true --trail-partition-freeze=true
     --trail-partition-months=202509,202510,202511 --seed=20261273
     ```
   - 先用 `TRAIL_FREEZE_SMOKE_ROWS`（如 `trail=20000` 冒烟 30 秒）验证 leaf 路由与 binary COPY 无 `out of bounds` / 类型错误，再跑满 50M（冒烟脚本独立在 `traffic` 中验证后重新 TRUNCATE 正式装载，正式装载确保同子事务 TRUNCATE 重新生成新 relfilenode）。
   - 若 `threads=4` 在 4 核上受编码争用不如 `threads=2`/`threads=1`，记录实测吞吐并选用更快组正式跑（正式跑前重设参数保证干净零 WAL）。

### 5.4 索引构建（A/B 两组）与 WAL / all-visible 核验

- 装载完成后立即在**同一零 WAL 窗口**内建索引并记录 `pg_stat_wal` 差值：
  - **fee / fee_ext / snapshot（非分区表 btree 支持内部并行）**：
    - A 组：按当前 opt3 现状重建 `ix_opt2_flow_fee_time`、`ix_opt2_flow_fee_plate_time`、`ix_opt2_flow_gantry_plate_time`、`ix_opt2_flow_gantry_time`（注意当前 `ix_opt2_flow_gantry_time` 是 BRIN 还是 btree 以 `pg_get_indexdef` 实测记录为准）等 A 组原索引，`maintenance_work_mem=1GB`、`max_parallel_maintenance_workers=2`。
    - B 组：在 A 组基础上追加 doc 57 覆盖索引 `ix_opt2_flow_gantry_gantry_time (gantry_id, snapshottime) INCLUDE (section_id, plate_color, car_type)` 与 `ix_opt2_flow_fee_gantry_time (gantry_id, transtime) INCLUDE (plate_color, trade_type, trans_type, vehicle_class, vehicle_type)`。
  - **trail（分区 leaf 并行建 + 父表挂载）**：
    - A 组：逐 3 个目标 leaf 并行建 `_cid_idx (cid)`、`_extime_idx (extime)`、`_plate_extime_idx (plate, extime)`（`concurrency=3`、`maintenance_work_mem=512MB`、`max_parallel_maintenance_workers=1`），随后父表 `CREATE INDEX` 自动挂载并检查 `pg_index.indisvalid` 与子索引 attachment 数 = 目标分区数。
    - B 组：在 A 组之上加 `pg_trgm` GIN `(plate gin_trgm_ops)`（`concurrency=2`、`maintenance_work_mem=512MB`、`max_parallel_maintenance_workers=0`，全程监控 cgroup memory）+ doc 59 入口/车型调优索引（按三菜单实际用例选择必要项，避免无关索引膨胀磁盘）+ `CREATE INDEX IF NOT EXISTS ix_zdata_location_dict_standard_code ON jl_data01.zdata_location_dict(standard_code)`。
- 每组索引建完只做 **`ANALYZE`**（不做全量 VACUUM），查询 `relpages`/`relallvisible` 计算可见率（预期 ≈100%），记录 `Heap Fetches` 指标。
- **顺序安排**：先在 A 组索引下跑 `28_menu3_50m_bench.py`（`TAG=A_opt3_idx`）→ 再追加 B 组索引并 ANALYZE → 跑 `TAG=B_doc57_idx`（追加索引不影响 A 组已落盘 JSON）。两组之间如需严格「冷态」由脚本内 `docker restart cmt-pg18` 实现（重启不改 `wal_level=minimal`；全部基准跑完后再统一恢复 PG 参数）。

### 5.5 去 dim 三菜单基准用例与对比基线

| 菜单 | 前端页面 / 接口链路 | 主要实测用例 | 对比基线 |
|---|---|---|---|
| 门架牌识流水 | `views/base/snapshotflow` → `/base/snapshotflow/list`、`listToExport` | `snapshot_time_90d`、`snapshot_plate_90d`、`snapshot_typ_gantry_section_90d`、`snapshot_gantry_platecolor_cartype_90d`、1 万行导出 | doc 57 §5.1/5.2（`snapshot` 50M） |
| 门架交易流水 | `views/base/feerecords` → `/base/feerecords/list`、`listToExport`（并抽测 `fee_ext` 1:1） | `fee_time_90d`、`fee_plate_90d`、`fee_typ_gantry_section_90d`、`fee_gantry_platecolor_tradetype_90d`、1 万行导出 | doc 57 §5.1/5.2 + doc 59-fee §7 |
| 车辆历史轨迹 | `views/manager/routeinfo` → Backend `/manager/cartrackinfo/listByCarByTime` → API `/base/sysutil/carTrackQueryByCarNo`（ES 未启用走 PG `getHistoryTrail`）；附 `/base/fitting/list` | `trackByCarNo_plate_90d`、`trackByCarNo_plate_7d`、`fitting_time_7d`、`fitting_envehicleid_like_90d`、`fitting_envehicleid_like_7d` + Backend `listByCarByTime` | doc 57 §5.1/5.4 + doc 59-trail §6.1/6.2 |

- 所有列表接口验证 `http=200`、`total` 合理、返回行数正确；`EXPLAIN (ANALYZE, BUFFERS)` 检查执行计划**只引用 ODS 主表与 `ods_szdn_*` 字典表，不含任何 `dim_*` 表**。
- 明确环境差异说明：本轮为 **4 vCPU cgroup / 8 GiB cgroup / `shared_buffers=1536MB` / `max_parallel_workers_per_gather=0`（或按 doc 59 在 B 组会话内测默认并行参数对比）**；doc 57 为 5 vCPU / `shared_buffers=3GB`，doc 59-fee/trail 部分为 6~7GB 容器 / `shared_buffers` 2~3GB。横向对比时逐项注明口径差异，不把跨硬件差异误记为 SQL 优化收益。

## 6. 阶段 C：收尾恢复（生产安全硬约束）

1. 零 WAL 装载与全部 50M 基准完成后恢复 PG 持久配置并重启容器：
   - `wal_level=logical`、`max_wal_senders=10`、`full_page_writes=on`、`autovacuum=on`；
   - `checkpoint_timeout=30min`、`max_wal_size=4GB`、`maintenance_work_mem=512MB`（按生产交接配置记录）；
   - 执行一次 `CHECKPOINT;` 并在之后确认生产写入走正常 WAL。
2. 重建逻辑复制槽（基于保留的 `search_sync_v2_pub`），启动 `cmt-es`、SearchSync 与 CDC，做**增量变更 CDC→ES** 验证；另起独立小流量开启 `sink.outbox.enabled=true` 验证 **OutboxRelay→Kafka→ES** 增量链路并留证。
3. 启动 API(9902)、Backend(9989)、Frontend(8080)，实测 `/captchaImage`（9989）、`/`（8080）、`/dev-api/captchaImage`（8080）均 HTTP 200；确认 `02_start_stack.sh` 的 `MODE=prod` 参数说明完整。
4. 精简证据目录（只保留最终 JSON、关键 SQL EXPLAIN、装载/索引/WAL 汇总日志，删除中间失败堆栈噪音但保留事故摘要）；编写 `77` 号实测结果与交接报告；通过 GitHub API 推送代码与文档（PAT 仅读文件、不落仓库、不打印，`/etc/hosts` 不变）。

## 7. 风险与回滚预案

| 风险 | 触发条件 | 预案 |
|---|---|---|
| `wal_level=minimal` 重启后 CDC 无法启动 | 装载后忘记恢复 `logical` | 脚本 `trap` 与检查清单双重兜底；恢复后重建逻辑槽并验证增量事件 |
| 装载中途 checkpoint 导致 WAL 非零 | `max_wal_size` 超阈值或手动 CHECKPOINT | 装载前已 TRUNCATE，单表失败可安全重跑该表（重跑前再 TRUNCATE 保证 FREEZE 前提） |
| 建 GIN 时 cgroup OOM | `oom_kill > 0` 或 PG backend signal 9 | 立即停止其他 JVM/进程，重启 PG，将并发降到 1、`maintenance_work_mem` 降到 384MB 单分区续建（其余已建索引保留） |
| trail leaf 跨月路由报 `out of bounds` | 分区边界与 `entime` 写入值不一致 | 已修代码按 `entime` + 北京墙钟路由；先用 2 万行冒烟验证 3 个 leaf 边界后正式跑 |
| 磁盘逼近满盘 | `df` 可用 < 40 GB | 立即停止新装载，清理已完成验证的 Kafka 历史段或压缩/转储证据，再续跑 |
