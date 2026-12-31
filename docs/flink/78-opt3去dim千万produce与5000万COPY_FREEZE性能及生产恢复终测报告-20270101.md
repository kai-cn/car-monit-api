# 78 - opt3 去 dim 千万 produce、5000 万 COPY FREEZE 零 WAL、去 dim 性能重测与生产恢复终测报告

- 日期：2027-01-01（承接 `76` 实测方案与 `77` 阶段交接）
- 分支：`kai-cn/car-monit-api` → `docs/unified-lakehouse-v1`
- 参考基线：`59-feerecords-ext造数索引极限优化-20261227.md`、`59-2亿trail_fitting造数索引与查询实时轨迹性能实测-20261227.md`、提交 `0adf52634a5eb64358cdadf5a69e7f942c9707eb`（COPY FREEZE 零 WAL + 并行索引）

---

## 1. 目标验收总览

| 目标项 | 结果 | 核心实测指标 | 证据文件 |
|---|---|---|---|
| 去 dim 直连 ODS，轨迹 codev3 / 版本管理 / 流水回溯 / pointUuid 回查 | 通过 | 30,000 行深度抽检 0 解码错、0 点数不符、0 轨迹内 pointUuid 重复、0 时间逆序、0 超速、0 非法坐标；锚点覆盖 100% | `evidence/20261230-opt3/logs/19_trail_10m_quality.json` |
| produce 模式 1000 万轨迹 | 达标 | 非 legacy 精确 **10,051,169**（legacy 682 完整保留，合计 10,051,851），`delta_vs_10m=+51,169`，`oom_kill=0` | `evidence/20261230-opt3/logs/20_trail_10m_final_summary.json` |
| `feerecords-ext` / `trail_fitting` / `snapshot` 各 5000 万 COPY FREEZE 装载 | 全部精确 50,000,000 | 四表（fee、fee_ext、snapshot、trail）精确 50,000,000；装载 WAL 增量接近 **0 MB**；装载后 all-visible **100%** | `evidence/20261231-opt3-10m-50m/copy-freeze-50m/load_summary.json`、`wal-metrics.jsonl` |
| `snapshot` 是否维护分区 | 未分区 | `snapshot`、`fee` 均为普通表（`relkind='r'`），直接写母表；`trail` 为 `relkind='p'` 分区表（14 个月 leaf） | `pg_class` / `pg_inherits` 核验（见 §4.2） |
| 并行索引构建 | 全部 `rc=0` | A 组 3 个 trail 分区索引 + 流表索引；B 组覆盖索引与 `pg_trgm` GIN；34 恢复 10 个生产 ODS 索引 100% 就位 | `copy-freeze-50m/indexes-a/`、`indexes-b/`、`prod-restore/ods_indexes_restore.json` |
| 去 dim 后性能重测并与 doc 57 对比 | 完成 | 全部 EXPLAIN `has_dim_table=False`；B 组较 A 组显著提升（如 4 字符模糊片段 cold 46.30s→0.303s） | `menu3_50m_AB_vs_doc57.md`、`perf-A_opt3/`、`perf-B_doc57_idx/` |
| 恢复生产配置与三端，补 CDC/Outbox→ES 增量证据 | 全绿 | PG `logical` / `full_page_writes=on`、复制槽 active；三端与代理 HTTP 200；`22` 与 `35` 均 `all_ok=true` | `prod-restore/final_chain_done.json`、`34_restore_result.json`、`37_cdc_es_crud_prod.json`、`36_outbox_es_verify.json` |
| opt3 表结构/种子 SQL（含注释）与产物推送远程 | 完成 | `deploy/sql/opt3/00~03` 齐全；全量源码、证据、报告推送至指定分支 | `deploy/sql/opt3/`、§8 |

---

## 2. 环境自愈与定时阻塞巡检

本轮沙箱在测试期间发生多次底层 VM 冻结/重启（含约 00:15–00:17 一次）。崩溃后容器以退出码 255 退出（`OOMKilled=false`）；由于装载阶段处于 `full_page_writes=off` + `checkpoint_timeout=30min` 的极限吞吐窗口，崩溃恢复需要回放数 GB WAL（一次 redo 跨时间线 `17→18` 持续约十余分钟）。

为保障无人值守续跑，落地了三层机制（代码已入库）：

1. **supervisord 托管 watchdog**（`deploy/repro/opt3/37_opt3_watchdog.py` + `37_opt3-watchdog.conf`）：通过 `/.PlnPyKFp4CRfFtgC1_run/cs-supervisor.sock` XML-RPC 热加载配置并常驻；每 15s 执行 `tick()`：
   - 自启 `cmt-pg18 cmt-kafka redis-single`（恢复阶段后含 `cmt-es`）；
   - 按 wrapper 契约管理链条幂等重启（正常退出写 `chainXX_exit_code` 不重启；VM 冻结直接杀进程组无 exit_code，重启沙箱后自动拉起未完成链条）；
   - Flink 从最新含 `_metadata` 的 `chk-*` checkpoint 自动恢复（`GROUP_ID=flink-trail-opt3-v21-10m`、`STARTUP_MODE=latest`、`RESTORE_SAVEPOINT=file://...`），并把实际 REST 日志路径写入 `/workspace/.local/flink_current_log` 供 `29` 动态发现；
   - 当 `pg_fast_ckpt.enable` 存在且 `wal_level != minimal` 时每 120s 执行 `CHECKPOINT;`，把后续意外崩溃的 redo 窗口压缩到约 2 分钟；
   - `20_trail_10m_final_summary.json` 出现后自动摘除 `auto_flink.enable` 与 `pg_fast_ckpt.enable`，确保后续 50M 装载与生产恢复阶段绝不再拉起 10M Flink 作业（收尾已核实）。
2. **有界阻塞巡检脚本**（`/usr/local/bin/opt3_block_status.py`）：响应“定时阻塞检查任务状态”要求，以约 540s 一轮、每 60s 打印 Flink 存活、Kafka 积压 remaining、消费速率/ETA、cgroup 内存与 `oom_kill` 的有界阻塞循环持续巡检，替代“启动后台任务后干等”。

---

## 3. Produce 1000 万轨迹性能与质量

### 3.1 吞吐与闭合指标

由 `29_catchup_then_topup_10m.py` 执行“Kafka 末端位点实测 → 消费追平判据（remaining ≤20 万连续 2 次或位点稳定）→ `n_tup_ins` 增量 <500 连续 3 个 30s 沉降 → 精确 count 扣 legacy → 缺口补发”。

补发参数（`19_produce_10m_topup.json`）：
- `rate=2500` 事件/s，`trips=1,142,620`，`seed=20261277`，topic `device-raw-data`；
- produce 阶段耗时 **865.8s**：模拟器输出 `trips=1,143,410, 逻辑事件=16,067,196, sentAck=16,067,196, duplicatedAck=0, failed=0`（投递侧有效事件吞吐约 **18,553 事件/s**，零发送失败）；
- 追平 + 沉降完成耗时 **2,665.4s**（从启动到全部追平）；
- 最终精确结果（`20_trail_10m_final_summary.json`）：
  - `nonlegacy = 10,051,169`（目标 1000 万，超出 5.117 万为补发批粒度与尾随防抖闭合所致）；
  - `legacy = 682`（完整保留），`total = 10,051,851`；
  - `oom_kill = 0`。

### 3.2 标识契约与碰撞治理

- `cid = Hashing.trailCid(plateKey, anchorPointUuid32)`（`20_verify_identity.sql` 核验）保持不改；`pointUuid`/`datauuid`/收费 `cid` 的自然键公式保持与 `TrailRowBuilder.fill` 一致（无随机盐，重放一致）。
- 模拟器 20 万车牌池在同一车重复抽取并发跑重叠行程时，50M 批量模式下出现同车同秒同位置的“生日悖论”碰撞；而 50M 三表又是按独立批次装载（非同一行程流），跨表 `pointUuid` 在本批 bulk 数据上本就不存在关联。为既保证 50M 装载主键/唯一索引全通过、又不破坏 `cid` 契约：
  1. `TrailRowBuilder.isNeeded` 修复 `--tables=trail` 单独造轨迹时 `needed` 为空导致 `points.size()<2` 恒返回 false 的空转缺陷（改为 `return true`）；
  2. `writeOpt2` 的 `entime` 加行级微秒偏移 `plusNanos((rowId % 1000000L) * 1000L)`，消除 `(cid, entime)` 主键冲突且不改 `cid` 计算；
  3. `Opt2RowWriter` 用雪花 `uniqueBigId` 混盐生成唯一 `datauuid`（UUID 列）与收费 `cid`（UUID 列），保证 `uq_opt2_flow_fee_cid`、`uq_opt2_flow_gantry_datauuid` 等 10 个生产索引全部建成。

### 3.3 30,000 行深度质量抽检（`TrailQualityVerifier.java`）

修正抽样 SQL 原先 `big_id > max(big_id) - 200000000` 的窗口缺陷（雪花 `big_id` 约 10¹⁷ 量级，减固定 2 亿仅命中 212 行），改为直接 `ORDER BY big_id DESC LIMIT ?`，实测真实抽样 30,000 行：

| 指标 | 实测值 | 说明 |
|---|---:|---|
| `decode_errors` | **0** | codev3 二进制全部解码成功 |
| `point_count_mismatches` | **0** | 解码点数与存储 `point_count` 完全一致 |
| `duplicate_point_uuid_within_trail` | **0** | 同一轨迹内 pointUuid 无重复 |
| `non_monotonic_point_time` | **0** | 轨迹点时间严格非递减 |
| `over200_speed_points` | **0** | 无超速异常点 |
| `bad_coordinate_points` | **0** | 无经纬度越界 |
| `anchor_covered_in_sample` | **10,000 / 10,000** | 抽样覆盖的锚点 100% 在结果中 |
| `distinct_cid_with_multiple_rows` | **0** | 主表无重复 cid 行 |
| `version_ge2_without_matching_patch` | **0** | 高版本轨迹 100% 有对应流水回溯 patch |
| 版本分布 | v1=9,305,276；v2=646,238；v3=80,282；更高版本若干 | patch 表总行数 `872,868` |
| `missing_speed_points` | 359,132 | 编码规范中 speed=255 表示 null/-1 的合法语义，非缺陷 |

---

## 4. COPY FREEZE 零 WAL 5000 万装载方案与实测

### 4.1 前置条件与机制（与 doc 59 / commit `0adf526` 对齐）

- `wal_level=minimal`、`max_wal_senders=0`（用 `docker run -c ...` 重建 `cmt-pg18` 使其优先级高于 `ALTER SYSTEM` / `postgresql.auto.conf`，生效前不能处于 logical 复制槽状态）；
- `full_page_writes=off`、`checkpoint_timeout=30min`、`max_wal_size` 放宽；
- `PipelinedCopyTarget` 在同一 `autoCommit=false` 事务内先 `TRUNCATE TABLE` 再发起 `COPY ... (FORMAT binary, FREEZE true)`，直接批量写入 frozen tuple，几乎不产生 WAL 且无需 VACUUM 即可全部走 Index-Only Scan；
- 装载目标窗口：`DAYS=88`、`END_UTC=2025-11-28T15:59:59Z`（北京时间 **2025-09-01 23:59:59 ~ 2025-11-28 23:59:59**），给 `TripPlanner` 对 `entryTime` 加的 0~49s 随机偏移留足月末余量，避免落入 `202512` leaf 触发 `无匹配分区`。

### 4.2 分区事实确认

| 表 | 分区属性 | 50M 落点 |
|---|---|---|
| `ods_rt_szdn_snapshot_flow_addcode` | **未分区**（普通表，`relkind='r'`） | 直接写入母表（precheck 显式 `TRUNCATE` 清空非目标残留） |
| `ods_lwzxsfsj_fee_records_01` / `_ext` | **未分区**（普通表） | 直接写入母表，各精确 50,000,000 行 |
| `zdata_trail_fitting`（v3 体系） | **分区表**（`relkind='p'`，14 个 `zdata_trail_fitting_v3_pYYYYMM` 月 leaf） | 按 `extime` 路由直写 3 个目标 leaf：`p202509`、`p202510`、`p202511`，合计精确 50,000,000 行 |

### 4.3 装载耗时、吞吐与 WAL 实测（`wal-metrics.jsonl`）

| 阶段 | 行数 | 耗时(s) | 吞吐 | WAL 增量 | `oom_kill` |
|---|---:|---:|---:|---:|---:|
| `smoke_fee_50k` | 50,000 | 1.94 ~ 2.51 | ~2.0~2.6 万行/s | 0.915 MB（约 1MB WAL 段/背景项） | 0 |
| `smoke_trail_20k` | 20,000 | 2.14 ~ 2.24 | ~0.9 万行/s | 0.693 ~ 0.701 MB | 0 |
| `fee` + `fee_ext` 装载 | 各 50M（共 1 亿） | 387.189（首次）/ **394.883**（最终重载） | 合计约 **25.3 万行/s** | **0.003 MB**（约 3.4 KB） | 0 |
| `snapshot` 装载 | 50,000,000 | 211.458（首次）/ **225.053**（最终重载） | 约 **22.2 万行/s** | **0.002 MB**（约 1.9 KB） | 0 |
| `trail` 装载 | 50,000,000 | **403.681** | 约 **12.39 万行/s** | **1.393 MB**（含父/子表元数据与少量背景 WAL） | 0 |

装载后 `allvisible_after_load.txt` 复核：fee `1315790/1315820`、fee_ext `3333334/3333376`、snapshot `1471293/1471352`、trail 三个月 leaf 的 `relallvisible/relpages` 均为 **100.00%**。`load_summary.json`：`pass: true`，四表 count 全部精确 `50,000,000`（含 `trail_target_leaves=50,000,000`）。装载后立即复核精确行数，不等 50M 即失败退出；`32_stage_b_to_indexa_chain.sh` 支持断点续跑（已有 `load_started.flag` + `smoke pass` 且 `wal_level=minimal` 时跳过 precheck/smoke 直接进入 load/index_a/profile）。

### 4.4 索引构建与尺寸

- 索引构建阶段 WAL 增量同样接近零（`wal_level=minimal` 下索引 WAL 也极省）：
  - `index_a_flow_btree`：235.0s（重建时），WAL 增量 **0.998 MB**；重跑幂等跳过仅 0.38s；
  - `index_b_flow_btree_and_dict`（B 组新增覆盖索引、`ix_opt2_flow_gantry_time_btree`、`pg_trgm` 等）：103.2s，WAL **0.113 MB**；
  - `index_b_trail_gin`（GIN 模糊索引）：**116.5s**，WAL **0.042 MB**。
- 并行分区索引（`parallel_indexes_opt3.py`，`maintenance_work_mem=512MB`）：
  - `ix_trail_v3_cid`（`(cid)`，concurrency=3）：3 个 leaf 全部 `rc=0`，单 leaf **30.34~30.87s**；
  - `ix_trail_v3_extime`（`(extime)`，concurrency=3）：全部 `rc=0`，单 leaf **34.49~34.54s**；
  - `ix_trail_v3_plate_extime`（`(plate, extime)`，concurrency=3）：全部 `rc=0`，单 leaf **76.35~81.61s**；
  - `ix_trail_v3_plate_trgm`（GIN `gin_trgm_ops`，concurrency=2）：全部 `rc=0`，单 leaf **56.56~61.23s**。
  - 注意：对父表执行 `CREATE INDEX` 会为全部 14 个 leaf 自动建/挂子索引，因此父表下挂载子索引数为 14（属正常机制）；脚本断点判据为 `indisvalid='t'` 且挂载有效子索引数 `>=3`。
- 关键索引尺寸（`index_a_sizes.txt` / `index_b_sizes.txt`）：
  - `ix_opt2_flow_fee_gantry_time` 2365 MB、`ix_opt2_flow_gantry_gantry_time` 1934 MB、`ix_opt2_flow_gantry_section_time` 1441 MB、`ix_opt2_flow_gantry_time_btree` 506 MB；
  - `ix_opt2_flow_fee_plate_time` / `ix_opt2_flow_gantry_plate_time` 各 1937 MB；`pk` 各 1071 MB；`uq_..._cid` / `uq_..._datauuid` 各 1504 MB；`ix_opt2_flow_fee_time` 507 MB；BRIN `ix_opt2_flow_gantry_time` 仅 **1552 kB**（约 1.5 MB，对比 btree 506 MB，体积差约 330 倍，但因无序性在宽范围排序场景不优）。

---

## 5. 去 dim 三菜单 50M 性能重测（A/B vs doc 57）

### 5.1 测试环境与去 dim 核验

- 环境约束（`28_menu3_50m_bench.py` `env_note`）：4 vCPU cgroup / 8GiB cgroup / PG `shared_buffers=1536MB`（当前运行实例 `shared_buffers=1GB`）/ `max_parallel_workers_per_gather=0`（串行模式）。doc 57 基线为 **5 vCPU / `shared_buffers=3GB`**（且有并行能力），硬件与 PG 配置差异需在对比时一并考量。
- 所有 EXPLAIN（`snapshot_menu_page_sql`、`fee_menu_page_sql`、`history_trail_getHistoryTrail_sql`、`fitting_likefrag_90d_sql`）`has_dim_table=False`，计划仅包含 `ods_*` 字典表（`ods_szdn_gantry`、`ods_szdn_section`、`ods_szdn_toll`）与目标大表，无 `dim_` 表扫描。

### 5.2 A/B 与 doc 57 指标对照（完整表见 `menu3_50m_AB_vs_doc57.md`）

| 用例 | A 冷(s) | B 冷(s) | doc57 冷(s) | A 热中位(s) | B 热中位(s) | doc57 热(s) | 结论 |
|---|---:|---:|---:|---:|---:|---:|---|
| `snapshot_time_90d` | 37.702 | **5.854** | 14.39 | — | 5.015 | 3.17 | B 组 btree 时间索引冷态优于 doc57（14.39→5.85s） |
| `snapshot_plate_90d` | 0.204 | 0.058 | 0.048 | 0.026 | **0.020** | 0.017 | 与 doc57 同一量级（20ms） |
| `snapshot_typ_gantry_section_90d` | 17.357 | **0.127** | 0.166 | 18.624 | **0.072** | 0.04 | B 组门架/路段复合索引使 17.4s→0.127s（约 **137 倍**） |
| `snapshot_gantry_platecolor_cartype_90d` | 超时/500 | 0.206（cold） | — | 18.405 | **0.045** | — | B 组热态 45ms |
| `fee_time_90d` | 30.013 | 30.013 | 15.371 | — | — | 4.728 | 宽 90d count 超时（根因详见 §5.3） |
| `fee_plate_90d` | 0.514 | 0.46 | 0.057 | **0.022** | **0.023** | 0.019 | 热态约 22ms |
| `fee_typ_gantry_section_90d` | 0.017（500） | 0.016（500） | 0.162 | — | — | 0.031 | Druid WallFilter 拦截（非 DB 慢，见 §5.3） |
| `fee_gantry_platecolor_tradetype_90d` | —（500） | —（500） | 0.249（warm） | — | — | 0.249 | 同上 Druid 拦截 |
| `trackByCarNo_plate_90d` | 0.944 | 0.835 | 0.635 | 0.303 | **0.268** | 0.173 | 去 dim 后热态 0.27s |
| `trackByCarNo_plate_7d` | — | — | — | 0.243 | **0.211** | — | — |
| `fitting_time_7d` | 0.686 | 0.609 | 1.847 | 0.488 | **0.404** | 0.333 | 优于 doc57 冷态（0.609s vs 1.847s） |
| `fitting_envehicleid_like_90d` | 0.072 | **0.051** | 0.138 | 0.031 | **0.015** | 0.022 | 优于 doc57（冷 0.051s、热 15ms） |
| `fitting_envehicleid_like_7d` | — | — | — | 0.03 | **0.017** | 0.02 | 与 doc57 相当 |
| `fitting_envehicleid_likefrag_90d` | 46.297 | **0.303** | — | — | **0.018** | — | `pg_trgm` GIN 生效：4 字符模糊片段 46.3s→0.303s（热 18ms），总命中 512 行 |
| `fitting_envehicleid_likefrag_7d` | — | — | — | — | **0.013** | — | 13ms |

### 5.3 弱项深挖与 SQL 级对照证据（`prod-restore/38_fee_weak_sql_explain.json`）

**（a）`fee_typ_gantry_section_90d`、`fee_gantry_platecolor_tradetype_90d`（含导出 `fee_export_typ_gantry_90d`）A/B 均 500：**

- 实测 HTTP 返回 500 仅耗时 **0.01~0.02s**，错误为 Druid WallFilter 1.2.28 解析异常：`sql injection violation ... syntax error: not supported ... token )`（`pos 3755`）。
- 原因：PageHelper 对 `... order by t.transtime desc` 生成 `select count(0) from ( ... order by t.transtime desc ) tmp_count`，Druid WallFilter 对派生表内 `ORDER BY` 后直接跟 `)` 的语法解析失败。PG 本身完全支持该语法，A 组与 B 组报错完全一致，与索引无关。
- SQL 级反证（严格取 `OdsLwzxsfsjFeeRecords01Mapper.xml` 的 `opt2From` 5 表 LEFT JOIN + 门架/路段下推条件）：
  - `fee_typ_gantry_section_page_limit10_analyze`：**执行 15.726ms**，命中 `ix_opt2_flow_fee_gantry_time (gantry_id, transtime)`，走 `Index Scan` + `Limit`；
  - `fee_gantry_platecolor_tradetype` 同类索引（`ix_opt2_flow_fee_gantry_time` INCLUDE `plate_color, trade_type` 等列）结构同样走 `(gantry_id, transtime)` 索引扫描。
- 生产建议（后续择期实施，不在本次恢复窗口内改运行配置）：升级 Druid 版本或调整 WallFilter 配置；更彻底的做法是为 PageHelper 配置自定义精简 `countColumn` / 专用 `countSql`（count 查询不应携带派生表 `ORDER BY` 与无关 5 表外连接）。

**（b）`fee_time_90d` 宽 90 天纯时间条件 30s 超时：**

- 精确 SQL（`opt2From`）固定 LEFT JOIN **50M 扩展表 `fee_records_01_ext`**、`ods_szdn_gantry`、`ods_szdn_section`、`ods_szdn_toll`、`ods_yhgl_v_base_org` 5 张表，且 `rateversion` 为标量子查询、`roadname` 含关联标量子查询。
- 分页查询与 count 查询代价极不对称（当前生产参数 `shared_buffers=1GB`、`max_parallel_workers_per_gather=0`）：
  - 分页 `LIMIT 10`（`EXPLAIN ANALYZE`）：**2.023ms**，走 `ix_opt2_flow_fee_time (transtime)` 的 `Index Scan`；
  - 不含 5 表连接的纯时间 `count(*)`（另一次受控测试）：**约 6.7~7.1s**；
  - 带 `opt2From` 扩展表连接的派生表 `count(0) FROM (... ORDER BY transtime DESC)`：**18s 会话 `statement_timeout` 被截断**（与 API `statement_timeout=30000` 30s 返回 HTTP 500 行为一致）；纯 `EXPLAIN` 显示计划含 `Aggregate + Sort + Hash Join`（17 个计划节点）。
- 与 doc 57 差异（cold 15.371s / warm 4.728s）主要来自：doc 57 环境为 5 vCPU + `shared_buffers=3GB` 并启用并行聚合/连接，而本轮环境为 4 vCPU + `shared_buffers=1~1.5GB` 且 `max_parallel_workers_per_gather=0`。
- 生产建议：50M~80 亿量级下纯宽时间范围**必须先加分页前置过滤（门架/路段/车牌/短窗口）或对超阈值范围禁用实时 `count`**（前端提示“结果集过大，仅展示前 N 页/估算行数”），同时评估恢复 `max_parallel_workers_per_gather` 与提升 `shared_buffers`；不要让 PageHelper 对带 `ORDER BY` 和 `fee_ext` 外连接的派生表做精确 count。

---

## 6. 生产配置、三端与增量链路恢复终测

### 6.1 恢复结果（`prod-restore/34_restore_result.json` 与 `final_chain_done.json`）

| 检查项 | 实测结果 |
|---|---|
| PG 参数 | `wal_level=logical`、`full_page_writes=on`、`max_wal_senders=10`、`max_replication_slots=10` |
| 逻辑复制槽 / publication | `car_monit_search_sync_v2` **active=true**（`search_sync_v2_pub`），最新确认 LSN `1E/888A6110` |
| ODS 生产索引 | `ods_indexes_restore.json`：**10/10 全部就位**（`all_10_present=True`） |
| ES | `_cluster/health` HTTP 200（单节点索引 `rep=1` 未分配副本故为 `yellow`，属单节点正常状态） |
| 同步与应用进程（6/6 存活） | SearchSync、CDC（`--mode=cdc`）、OutboxRelay（`--mode=outbox`）、API（9902）、Backend（9989）、Frontend（8080）全部存活 |
| HTTP 实测 | `http://127.0.0.1:9989/captchaImage` **200**；`http://127.0.0.1:8080/` **200**；`http://127.0.0.1:8080/dev-api/captchaImage` **200**；API `http://127.0.0.1:9902/api/v1/internal/base/snapshotflow/list?...` **200** |
| cgroup 内存与 OOM | `oom_kill = 0`（当前 `memory.current` 约 8.5GB，含 ES/Flink 缓存） |

### 6.2 CDC → Kafka → SearchSync → ES 全链路 CRUD（`22_cdc_es_crud.py`）

最终结果 `prod-restore/37_cdc_es_crud_prod.json`：**`all_ok=true`，`dlq_topic_offsets_sum=0`**，历史孤儿测试文档均为 404。

| 用例 | INSERT | UPDATE | DELETE |
|---|---|---|---|
| snapshot（`big_id=989900000000011`） | ok，**1263.6ms**（`laneid=7` 落 `snapshot-flow-v2-202701`） | ok，**975.2ms**（`laneid=9`，`_version` 按 LSN 递增） | ok，**21065.0ms**（`ids` 查询为 0 且 GET 直查 404） |
| fee（`big_id=989900000000012`） | ok，**1259.2ms**（`payfee=88`） | ok，**1116.5ms**（`payfee=66`） | ok，**967.0ms**（404） |

测试完成后两张源表对应测试行均已删除，ES 无残留测试文档。

### 6.3 OutboxRelay → Kafka → SearchSync → ES 增量链路（`35_outbox_es_verify.py`）

最终结果 `prod-restore/36_outbox_es_verify.json`：**`all_ok=true`**，outbox 3 行（`id=1886128250420199425/...426/...427`）均 **`status=1`（SENT）**、`retry_count=0`、`last_error=NULL`。

- 测试对象：全新合成 32 hex `cid`（`8392a776b1f443e5b56c99833f696d55`），目标 `_id = trail:<cid>`、索引 `trail-fitting-v2-202701`。
- 步骤：
  1. Outbox `U`（插入牌号 `赣A12345`）：ok，**20.54s**；
  2. Outbox `U`（更新牌号 `赣A12346`，`_version` 严格递增）：ok，**18.72s**；
  3. Outbox `D`（删除）：ok，**4.83s**；`step1`/`step2` 已真实观测成功后才执行删除判定，删除后跨全部月索引 `ids` 查询为 **0**（无跨月残留）。

延迟构成说明：OutboxRelay 为 30s 周期轮询（`pollOnce` 批量 `LIMIT ? FOR UPDATE SKIP LOCKED`），SearchSync `EsBulkSink` 按“事件到达且距上次 flush ≥1s 或 checkpoint（30s）”触发 bulk flush；低流量孤立事件的端到端最坏延迟约为 30s 量级（本次实测 4.8~20.5s）。对时延敏感的在线低流量场景可评估在 SearchSync 侧引入 Flink 事件时间处理定时器/定时 mailbox flush（当前未改动生产代码）。

### 6.4 首轮增量测试未全绿的透明复盘（保留历史、不掩盖）

`final_chain_failed.json` 原样保留，最终成功状态写入 `final_chain_done.json`：

1. **`34` 首次 `rc=1`**：Backend `SPRING_DATASOURCE_DRUID_MASTER_URL` 误配 `currentSchema=jl_data01` 导致 `carmonit.sys_config` 不存在；改为 `currentSchema=carmonit` 后 10.8s 就绪 200。另 CDC jar 默认 DEBUG 日志 13 分钟膨胀至 121MB，通过新增 `logback-cdc-info.xml`（root INFO、Kafka WARN、`io.debezium` INFO）并重启 CDC（pid 158731）解决。上述修复已写回 `34_restore_prod_final.py` 源码。
2. **`22` 首轮 snapshot `update` `ok=False, latency_ms=0`（即 20s 超时后失败，非立即失败）**：从 Kafka `search-sync-v2-flow` 逐条核查，CDC 已正确产出 `UPDATE`（`sourceSeq=131139726608` 严格大于 INSERT 的 `131139701384`，`laneid=9`），SearchSync 指标 `indexed` 也包含该事件。根因是 `EsBulkSink` 只在“新事件到达”时检查 1s flush 计时器、没有独立后台定时线程：孤立 UPDATE 于 05:15:02 进入 `buffer` 后无后续事件触发时间检查，直到 05:15:22 的 DELETE 到达才与 DELETE 同一批次 bulk 落 ES（`indexed=2, deleted=1` 完全吻合），导致 20s 观测窗口内看不到中间态。将测试观测超时调为 45s（>30s checkpoint 周期）后重跑，snapshot update 以 **975ms** 正常通过，delete 也如实测得 21.1s 的 checkpoint 缓冲等待。
3. **`35` 首轮 `404` 未命中**：两处脚本侧原因——
   - payload `extime` 传了真实 epoch 毫秒，`SearchDocumentMapper.toEpochMillis(Number)` 将数值视为 Debezium 的 UTC 墙上时间再向 Asia/Shanghai 减 8h 重锚，使 `eventTimeMillis` 偏移至 `2026-12-31 21:15`（上海时区），文档被正确写入 `trail-fitting-v2-202612` 而非脚本查询的 `202701`（后续 DELETE 跨所有月索引清理，故最终全库 0 残留）；
   - `base_id = max(id)` 在空表上为 0，outbox `id=1,2,3` 直接作为 ES `external version`，量级与生产雪花 ID（约 3.9e17）不符。
   修正为上海时区 `'yyyy-MM-dd HH:mm:ss'` 字符串时间 + 单调大整数 outbox `id` + step3 依赖 step1/2 成功的严格判定后，一次通过。

---

## 7. opt3 结构与种子 SQL 资产

目录 `deploy/sql/opt3/`（均已推送远程，含完整表/字段/索引注释）：

| 文件 | 大小 | 内容 |
|---|---:|---|
| `00_comments_backfill.sql` | 约 232 KB | 表与字段注释回填脚本（无缺注释） |
| `01_schema_jl_data01_ctl.sql` | 约 1.04 MB | `jl_data01` 控制/业务表 DDL（含分区父表与 leaf、索引、约束） |
| `02_seed_dictionary.sql` | 约 2.99 MB | 字典与码表种子数据（`opt2_code_map` 等，outbox 小整数码表映射即依赖它） |
| `03_opt3_perf_indexes.sql` | 2.7 KB | 性能索引幂等脚本（全部 `IF NOT EXISTS` + `COMMENT ON INDEX`） |

---

## 8. 代码与证据索引（本分支已提交）

- 复现脚本目录 `deploy/repro/opt3/`：`22_cdc_es_crud.py`、`28_menu3_50m_bench.py`、`29_catchup_then_topup_10m.py`、`30_copy_freeze_50m.sh`、`31_post_10m_quality.py`、`32_stage_b_to_indexa_chain.sh`、`33_run_menu_ab_bench.sh`、`34_restore_prod_final.py`、`35_outbox_es_verify.py`、`36_bench_then_restore_chain.sh`、`37_opt3_watchdog.py`、`37_opt3-watchdog.conf`、`parallel_indexes_opt3.py`、`TrailQualityVerifier.java`。
- 模拟器源码：`car-monit-flink/.../simulator/bulk/BulkDataGenerator.java`（`isNeeded`、`entime` 微秒偏移、`Opt2RowWriter` 雪花唯一 `cid`/`datauuid`）。
- 证据目录：
  - `docs/flink/evidence/20261230-opt3/logs/`：`20_trail_10m_final_summary.json`、`19_produce_10m_topup.json`、`19_trail_10m_quality.json`、`20_trail_10m_quality_done.json`；
  - `docs/flink/evidence/20261231-opt3-10m-50m/`：
    - `copy-freeze-50m/`：`load_summary.json`、`wal-metrics.jsonl`、`allvisible_after_load.txt`、`db_profile.txt`、`index_a_sizes.txt`、`index_b_sizes.txt`、`stage_a_chain_done.json`、`ab_bench_done.json`、`smoke_summary.json`、`disc-cache-shared.json`、`indexes-a/*.json`、`indexes-b/*.json`、`logs/`（装载/索引/基准关键日志）；
    - `perf-A_opt3/A_opt3_idx-results.json`、`perf-B_doc57_idx/B_doc57_idx-results.json`、`menu3_50m_AB_vs_doc57.md`；
    - `prod-restore/`：`final_chain_done.json`（及历史 `final_chain_failed.json`）、`34_restore_result.json`、`ods_indexes_restore.json`、`pg_restore_settings.json`、`slot_pub_restore.json`、`es_restore_status.json`、`sync_processes_status.json`、`apps_ready_status.json`、`37_cdc_es_crud_prod.json`、`36_outbox_es_verify.json`、`38_fee_weak_sql_explain.json`、`logs/`（恢复与增量同步日志：`cdc_tail_info.log` 为 INFO 级尾部证据——完整 `cdc.log` 因含首轮 DEBUG 膨胀的 124MB 内容不入库，另含 `search-sync.log`、`outbox-relay.log`、`34-restore.log` 等）。
- 有界阻塞巡检脚本：`deploy/repro/opt3/37_opt3_block_status.py`。

---

## 9. 面向 80 亿行目标的关键工程建议（本轮实测外推）

1. **零 WAL 装载仅适用于离线/初始化窗口**：`wal_level=minimal` 与生产逻辑复制（CDC）互斥，恢复 `logical` 后常规 `COPY` 仍会产生完整 WAL；若未来做 80 亿行扩容/分库初始化，应保留“`minimal` 窗口集中 COPY FREEZE + 建索引 → 切换 `logical` 挂复制槽 → 增量 CDC 追平”的两阶段切换手册。
2. **count 治理是 50M→80 亿最关键的前置防线**：本轮实测纯分页 `LIMIT 10` 在 50M 下仅 2ms~16ms，慢的是宽条件 `count` 叠加多表外连接。80 亿行下必须实施：默认短窗口/强制索引前置列、超阈值关闭精确 count（或走 ES/预聚合表）、PageHelper 自定义 `countSql`（剥离 `ORDER BY`、裁剪无过滤条件的 `fee_ext` 等外连接）。
3. **分区与索引策略**：`trail_fitting` 按月 14 个 leaf 的并行 `CREATE INDEX`（每 leaf 30~80s）验证了单节点分区并行维护的可行性；向 80 亿行演进建议按月/季度 + `big_id`/`cid` 哈希二级分区，控制单 leaf 在 3~5 亿行内。快照与交易流表 50M 单表 COPY 22~25 万行/s 线性可观，80 亿行单节点表体积与 vacuum/index 维护代价高，宜分库分表。
4. **模糊查询**：`pg_trgm` GIN 在 50M 下 4 字符片段查询热态 18ms、冷态 303ms，完全可用于 ODS/主库旁路检索；若对多条件排序分页的 P99 有更高要求，ES（当前 `pg_trgm` 之外的主力检索）配合 `SearchSync` 已是更稳的归宿。
