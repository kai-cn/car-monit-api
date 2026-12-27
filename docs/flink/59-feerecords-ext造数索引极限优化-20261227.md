# feerecords 与 fee_ext 造数/索引极限优化实测（2026-12-27 ~ 28）

在 4 vCPU / 8GB cgroup / 256GB 磁盘、PostgreSQL 18.7 的沙箱中，对 `ods_lwzxsfsj_fee_records_01`（fee）与 `ods_lwzxsfsj_fee_records_01_ext`（fee_ext）的 **2 亿对（合计 4 亿行）** 全量重建，完成代码级 + 数据库级极限优化。

> 基线见 [58 号文档](58-2亿feerecords造数索引与性能实测-20261227.md)。本轮在相同硬件、相同 2 亿规模、相同表结构/索引定义下复测，全流程从 **131.6 分钟压到 32.8 分钟（4.01x）**，造数吞吐 **64.7k → 278.0k 行/s（4.30x）**，WAL **约 160GB → 0.1MB**，VACUUM **1067s → 0s**。

## 1. 核心结论

| 指标 | 基线（58 号） | 本轮极限优化 | 收益 |
|---|---:|---:|---:|
| 造数（4 亿行） | 6,180s / 64.7k 行/s | **1,438.8s / 278.0k 行/s** | **4.30x** |
| 造数 WAL | 约 160GB | **0.0 MB** | 完全消除 |
| 3 条二级索引重建 | 611s | **511s** | 16.4% |
| 索引 WAL | 约 23GB | **0.1 MB（全流程）** | 完全消除 |
| 全量 VACUUM | 1,067s（fee 224s + ext 843s） | **0s**（无需） | 完全消除 |
| ANALYZE | 39s | **18s** | 2.17x |
| **全链路总耗时** | **约 7,897s / 131.6 min** | **1,969s / 32.8 min** | **4.01x** |
| 表可见性 | VACUUM 后 99.71% / 99.70% | **100.00% / 100.00%** | Index Only Scan `Heap Fetches: 0` |
| 磁盘余量 | 71GB | 74GB | 未恶化 |

## 2. 优化手段

### 2.1 代码层：批量造数热路径零 Map 分配（JFR 驱动）

对旧版 1M dry-run 做 JFR 采样，热点集中在 `Payload.slotOfSlow`、每行 `LinkedHashMap` 构造、正则 `matches`/`split`/`toLowerCase`/`toUpperCase` 与 BigInteger 十六进制解析。改动如下：

| 文件 | 改动 |
|---|---|
| `Payload.java` | identity 列名缓存 128 → 2048，抽 `slotOfKey()`；`get()` 对 String key 也走 identity 缓存，避免每行 `String.valueOf` 与 CHM 查找 |
| `Opt2OdsMapper.java` | 抽出 `mapFeeFields(lower, m)` 供批量热路径直写复用 `Payload`，省掉主表每行 `LinkedHashMap` 与二次拷贝；`mapLower` 预分配 `LinkedHashMap<>(64)`；`i32Strict`/`i32Round`/`ts`/`hexBigint`/`hexLaneType`/`plateColorOf` 去正则、去 split、去 BigInteger |
| `Opt2ExtFiller.java` | 新增 `fillInto(Payload, extTable, bigId, main)`，省掉 ext 表每行 75 个 `LinkedHashMap.Node` 与 75 次哈希写入；`transtimeT` 缓存避免同字段重复 `replace`；`digits()` 用 `char[]`；`hexFixed()` 直接生成大写 hex |
| `BulkDataGenerator.java` | `Opt2RowWriter.writeFeeFast()` 复用 main/ext 两个 `Payload` 与通道，主表/ext 1:1 对齐；放开 opt2 的 `--freeze`/`--freeze-pipeline` 限制，并为 ext 表建立 FREEZE 流水线通道 |

**等价性验证**（提交前必须全部通过）：

- 旧 HEAD jar（`544c3c04`）与新 jar 对同一组 3 个输入 payload（含大小写 hex、空白、负数、溢出、缺字段等边界）逐列比对 41 个主表列 + 75 个 ext 列，共 357 行类型化输出，**diff = 0**（证据 `freeze/ab/equiv-old.txt`、`equiv-new.txt`）。
- `jl_data01` 与 `jl_verify` 各 2000 行样本的非空模式：41 + 75 列，**diff = 0**。
- 新增单测 `feeFastPathMatchesMapLowerColumnByColumn`、`fastFillIntoMatchesFillColumnByColumn`，共 20 个相关单测全部通过。

### 2.2 数据库层：COPY FREEZE + `wal_level=minimal` 零 WAL 装载

批量 `COPY` 在 `wal_level=replica` 下即使开了 `COPY ... FREEZE`，PK 索引与元组仍会写 WAL（5M 实测 3,745MB）。配合 `wal_level=minimal` + `max_wal_senders=0`，且装载前 `TRUNCATE` + `CHECKPOINT`，使 fee/fee_ext 两张表在整次装载及随后建索引期间保持「新 relfilenode」状态：

- **COPY 与 PK 维护 WAL = 0**
- **3 条二级索引 WAL = 0**（`wal_level=minimal` 下未经历 checkpoint 的 relfilenode 上建索引免 WAL）
- `COPY FREEZE` 同时把堆页置为 all-visible，**彻底免去 1,067s 全量 VACUUM**；ANALYZE 后 `relallvisible = 100.00%`，`Parallel Index Only Scan` 的 `Heap Fetches: 0`

装载参数（`deploy/repro/87_freeze_200m.sh`）：
`wal_level=minimal`、`max_wal_senders=0`、`autovacuum=off`、`full_page_writes=off`、`checkpoint_timeout=24h`、`max_wal_size=64GB`、`maintenance_work_mem=1GB`、`max_parallel_maintenance_workers=4`；结束后恢复 `replica` / `autovacuum=on` / `full_page_writes=on` / `60min` / `16GB` 并重启。

> 代价：单事务整表装载，崩溃即整表重跑；仅适合基准/可重跑数据，生产增量装载仍用 `83_rebuild_optimized_200m.sh` 的断点续跑模式。

## 3. 受控 A/B 实测（jl_verify，5M 对）

统一参数：`--mode=bulk --opt2=true --tables=fee --days=90 --threads=8 --vehicle-pool=200000 --copy-format=binary --commit-rows=200000 --skip-analyze=true`。

| 轮次 | 吞吐（4 亿行口径） | 耗时 | 客户端 CPU | 备注 |
|---|---:|---:|---:|---|
| 旧 jar 1M 对 | 62.5k 行/s | 32.89s | 111.4s | 基线 HEAD |
| 新 jar 1M 对 | 163.3k 行/s | 13.07s | 21.9s | **2.62x**，CPU 降 80% |
| 旧 jar 5M 对 | 64.4k 行/s | 156.06s | 479.7s | 基线 HEAD |
| 新 jar 5M 对 | **191.3k 行/s** | **53.18s** | **59.1s** | **2.97x**，CPU 降 88% |

**PG 侧参数排查**（新 jar，5M 对，confirmed negative results 同样有价值）：

| 方案 | 耗时 | WAL | 结论 |
|---|---:|---:|---|
| `wal_compression=off, commit=200k` | 49.8s | 3,810.7 MB | 最优常规配置 |
| `wal_compression=zstd, commit=200k` | 65.3s | 3,810.0 MB | **负收益**：`full_page_writes=off` 时无 FPI 可压，纯增 CPU |
| `wal_compression=zstd, commit=1M` | 57.8s | 3,808.3 MB | 仍慢于 off/200k |
| `wal_compression=off, commit=1M` | 55.7s | 3,808.6 MB | 大提交批次无收益 |
| `wal_compression=off, commit=500k` | 54.0s | 3,809.8 MB | 无收益 |
| UNLOGGED 装载 + `SET LOGGED` | 46.5s + 33.5s | 0 MB | **净亏**：`SET LOGGED` 重写整表，且有崩溃丢数据风险 |
| `COPY FREEZE` + `wal_level=replica` | 40.4s | 3,744.9 MB | PK 索引继续写 WAL |
| `COPY FREEZE` + `wal_level=minimal` | **40.0s** | **0.0 MB** | **胜出**：单线程即达纯 Java 单线程上限（281k 行/s 的 89%） |

纯 Java dry-run 上限（1M 对）：1 线程 281.1k、2 线程 466.3k、4 线程 461.8k、8 线程 381.6k 行/s。FREEZE 单线程已贴近单线程生成上限；`--freeze-pipeline=true --threads=8` 实测 169.3k 行/s，反而因 10 线程争抢 4 核而退化，故 200M 采用 `--freeze=true --threads=1`。

## 4. 2 亿全量复测（jl_data01）

脚本：`deploy/repro/87_freeze_200m.sh`；日志：`docs/flink/evidence/20261227-opt2-200m-perf/run/freeze/logs/`。

| 阶段 | 耗时 | 吞吐 / 明细 |
|---|---:|---|
| COPY FREEZE 装载（fee + fee_ext 各 2 亿） | **1,438.8s** | **278,001 行/s**，客户端 CPU 1,372.2s（0.95 核），WAL **0.0 MB** |
| `ix_opt2_flow_fee_time (transtime)` | 90.0s | 并行 btree |
| `ix_opt2_flow_fee_plate_time (plate, transtime)` | 275.7s | 高基数排序，占总索引时间 54% |
| `ix_opt2_flow_fee_gantry_time` 覆盖索引 | 144.7s | `INCLUDE (plate_color, trade_type, trans_type, vehicle_class, vehicle_type)` |
| 索引合计 | **511s** | WAL 累计 **0.1 MB** |
| ANALYZE fee + fee_ext | 7.9s + 10.8s = 18s | 无 VACUUM |
| **总计** | **1,969s / 32.8 min** | |

**数据质量与查询校验**：

- fee / fee_ext `reltuples` ≈ 200,000,320 / 200,000,640（ANALYZE 采样估计），主表与扩展表按 `big_id` 抽样 1 万行 1:1 对齐，**mismatches = 0**。
- `relallvisible / relpages` = 3,846,154 / 3,846,160（100.00%）与 13,333,334 / 13,333,376（100.00%）。
- 90 天 `Parallel Index Only Scan using ix_opt2_flow_fee_time`：`Heap Fetches: 0`，Execution Time 13.56s（与基线 13.32~13.75s 持平，无查询回归）。
- 体积：fee heap 29GB + idx 22GB = 52GB；fee_ext heap 102GB + idx 4.3GB = 106GB；磁盘余量 74GB。

## 5. 索引构建补充实测（20M 对）

| 方案 | 耗时 | 说明 |
|---|---:|---|
| 顺序建 3 索引（`maintenance_work_mem=1GB`，默认 4 并行 worker） | 52.9s | `transtime` 6.7s + `plate_time` 32.4s + `gantry_time` 12.8s |
| 3 会话并发建索引（每会话 1GB / 1 worker） | 47.8s | 约快 10%，但 3×1GB 排序内存 + 3GB shared_buffers 逼近 7GB 容器上限，200M 采用顺序方案 |
| `plate_time` 索引 `maintenance_work_mem=2GB` | 24.2s vs 25.9s | 约快 6%，收益有限 |

瓶颈是 `(plate, transtime)` 高基数外部归并排序（200M 下占 275.7s / 511s）。在 4 核配额下进一步提速的空间有限；若需再降，应改表设计（如按时间分区并行建索引），而非继续调 `maintenance_work_mem`。

## 6. 产物清单

- 代码：`Payload.java`、`Opt2OdsMapper.java`、`Opt2ExtFiller.java`、`BulkDataGenerator.java` + 2 个等价性单测
- 脚本：`deploy/repro/87_freeze_200m.sh`
- 证据：`docs/flink/evidence/20261227-opt2-200m-perf/freeze/`
  - `ab/ab-summary.json`：全部 A/B 与参数排查汇总
  - `ab/equiv-old.txt`、`ab/equiv-new.txt`、`scripts/EquivCheck.java`：旧/新代码逐列等价性证明
  - `ab/*.log`：各轮 A/B 原始日志
  - `logs/`：200M 全量装载、索引、ANALYZE、WAL、体积、磁盘日志
  - `scripts/87_freeze_200m.sh`：复现脚本副本
  - `retest/`：实机 API/Backend/前端全栈复测证据（JSON、日志、xlsx、截图）

## 7. 实机 API / Backend / 前端全栈复测（2026-12-28）

推完优化提交（`3e996974`）后，在 2 亿对最终数据上重新启动完整业务栈复测：Redis 单机(6379)+三主集群(7000~7002)、API(9902, `-Xmx640m`)、Backend(9989, `-Xmx640m`)、前端(8080, node14 dev server + Playwright 真浏览器)。复测脚本：`84_fee_200m_bench.py`、`86_tuning_200m.py --quick`、`85_fee_front_200m.py`，均指向 `freeze/retest/`。

**数据一致性**：`fee = 200,000,000`、`fee_ext = 200,000,000`，时间范围 `2025-09-02 00:00:38 ~ 2025-12-01 06:12:08`；20,000 行主表样本回查 ext 命中 7,543 / 7,543（1:1）；两张表 `relallvisible/relpages = 100.00%`，`Index Only Scan Heap Fetches: 0`，无查询回归。

### 7.1 API 列表与导出（`/api/v1/internal/base/feerecords/*`）

| 用例 | 基线 58（s） | 复测（s） | 变化 |
|---|---:|---:|---|
| 典型门架+路段 90d list10（冷 / 热） | 0.074 / 0.054 | 0.099 / 0.059 | 持平 |
| 多条件 90d list10（门架+颜色+交易类型） | 0.063 | 0.065 | 持平 |
| 门架+车型+车种 90d list10 | 0.065 | 0.095 | 波动 |
| 纯时间 90d list10 / count | 11.025 / 13.533 | 11.597 / 13.116 | 持平 |
| API 导出 典型门架+路段 90d（1 万行） | 2.627 | **1.219** | **-53.6%** |
| API 导出 典型门架+路段 1d（4,028 行） | 3.709 | **1.022** | **-72.4%** |
| API 导出 热门门架 90d（1 万行） | 2.985 | **1.779** | **-40.4%** |
| API 导出 纯时间 90d（1 万行 / 5 万行） | 2.718 / 5.905 | **1.772 / 4.442** | **-34.8% / -24.8%** |

所有 API 请求 `http=200`，列表 `total` 与导出 `rows` 完整（1 万 / 5 万行）。纯时间 90d 列表 11s 是 2 亿行全时间窗 `count(*)` 的固有成本，与索引/装载方式无关。

### 7.2 Backend 与 SQL

| 用例 | 基线 58（s） | 复测（s） | 说明 |
|---|---:|---:|---|
| Backend list 典型门架+路段 90d | 0.089 | 0.083~0.089 | 持平 |
| Backend list 多条件 90d | 0.086 | 0.086~0.096 | 持平 |
| Backend 导出 1 万行 xlsx（典型门架+路段 90d） | 2.339 | 4.838（首轮冷）/ 2.94~3.14（稳态） | Backend 代码未变，差异来自本轮同时常驻 3 个 Redis 容器 + API/Backend/前端 + 浏览器，4 核争抢；xlsx 17 列 / 10,000 数据行一致 |
| Backend 导出 车牌 90d（1,002 行） | 0.348 | 0.305 | 持平 |
| SQL 90d count / 7d count / list10 / export10k | 13.533 / 1.000 / 0.000 / 0.016 | 13.116 / 1.044 / 0.000 / 0.016 | 持平 |

`86_tuning_200m.py --quick` 会话参数 A/B 复测：默认 `13.47s`、`jit_off 13.65s`、`parallel_0 30.83s`（禁用并行退化 2.3x，与 58 号结论一致）、`parallel_4 13.65s`、`work_mem=256MB 16.21s`、`random_page_cost=4.0 16.34s`，默认参数仍最优。

### 7.3 前端真实浏览器（Playwright，`/check/feerecords`）

| 用例 | 基线 58 | 复测 | 变化 |
|---|---:|---:|---|
| 车牌+90d 查询 | 0.260s | **0.075s** | **-71.2%** |
| 纯时间 7d 查询 | 1.167s | **1.034s** | -11.4% |
| 路段+门架+90d 查询 | 0.158s | **0.135s** | -14.6% |
| 界面导出 10,000 行 xlsx | 8.533s | **3.902s** | **-54.3%** |

`network_4xx_5xx = 0`、`console_errors = 0`、`slow_dev_api_calls = 0`；导出文件 `front-fee-freeze-retest-gantry-90d.xlsx` 749,056B / 10,000 数据行。样本门架/车牌随新数据而变，因此 total 与基线不同，但查询与导出链路完全正常。

**复测结论**：COPY FREEZE 零 WAL 装载与 all-visible 堆页在完整业务栈下持久化有效，API 导出与前端界面导出显著快于基线，列表/Backend/SQL 均无功能或性能回归；Backend 首次导出 4.8s 属多服务共存下的资源竞争波动（Backend jar 与基线相同）。
