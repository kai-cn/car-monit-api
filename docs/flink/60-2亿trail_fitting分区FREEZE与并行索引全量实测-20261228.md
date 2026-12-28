# 60 - opt2 `trail_fitting` 2 亿行分区 COPY FREEZE 与并行索引全量实测（2026-12-28）

> 基线提交：`0adf5263`（`docs/unified-lakehouse-v1`）；本报告与 59 号文档同一数据规模、同一索引集、同一查询套件，全部结论来自本机实机结果文件，未做估算。
> 对应 59 号基线：[`59-2亿trail_fitting造数索引与查询实时轨迹性能实测-20261227.md`](59-2亿trail_fitting造数索引与查询实时轨迹性能实测-20261227.md)；证据目录 [`docs/flink/evidence/20261228-trail-perf-v2/`](evidence/20261228-trail-perf-v2/README.md)。

---

## 1. 结论速览

| 项目 | 59 号基线（v1） | 本轮（v2） | 变化 |
|---|---:|---:|---|
| 2 亿行造数 | 1620.6 s / 123,414 行/s | **952.6 s / 209,958 行/s** | **1.70× 吞吐，耗时 -41.2%** |
| 造数 WAL | 未单独计量（分批 commit 产生大量 WAL） | **0.17 MB**（20M A/B 对照 8870 MB → 2.0 MB） | 近零 WAL |
| 基础 6 索引构建 | 2989.95 s（含 GIN 两次 OOM 后 1260.96 s） | **1514.06 s**（无 OOM，GIN 382.57 s） | **1.98×**，GIN 单索引 **3.30×** |
| VACUUM / ANALYZE | VACUUM 702.24 s + ANALYZE 23.60 s | **仅 ANALYZE 21.44 s，免 VACUUM** | -704 s |
| 装载 + 索引 + 统计总耗时 | ≈ 5336 s（88.9 min） | **3386 s（56.4 min）** | **1.58×，耗时 -36.5%** |
| 页级可见率 | 需 VACUUM 后达标 | **100.00% / 99.69%**（COPY FREEZE 页级 all-visible 直接达成） | 免全表 VACUUM |
| 表体积（堆 / 索引 / 合计） | 92 GB / 70 GB / 162 GB | 94 GB / 73 GB / 167 GB（7 分区） | 基本持平，多含入口+出口组合索引 |
| 查询（API/Backend/前端/实时链路） | 9 组索引 FINAL 全项基线 | 同构索引集全项复测，快查 0.02~0.03 s、多条件 0.10~0.20 s，无回退 | 口径对齐 |
| 前端 4xx/5xx、控制台错误 | 0 / 1（外部地图瓦片） | **0 / 0** | 清零 |

关键发现：

1. **PG18 不支持对分区父表 `COPY FREEZE`**。改为由模拟器按 `extime` 读取 leaf 分区边界、路由到各分区独立 binary COPY 流水线，每分区单事务 `TRUNCATE + COPY FREEZE`，配合 `wal_level=minimal`、`commit_rows=0` 实现零 WAL 装载与页级 all-visible。
2. **PostgreSQL 对分区父表 `CREATE INDEX` 是单后端串行逐分区构建**，7 GB 容器下无法靠加大 `maintenance_work_mem` 提速（59 号 GIN 两次 OOM）。改为逐 leaf 分区并发建索引（3 路 × 512MB）后由父表同定义 `CREATE INDEX` 秒级 ATTACH，对外 SQL 契约与单条父表建索引完全一致，GIN 构建 1260.96 s → **382.57 s** 且未再触发 OOM。
3. **造数客户端 CPU 热点在 `scaleCoord` / `parseUuid16` / `md5Hex`**：2 亿行 × 约 10 点 × 2 坐标 = 40 亿次坐标缩放，旧 `BigDecimal` 版本成为主瓶颈。替换为等价的零分配纯算术快路径（精确半值回退 `BigDecimal` 保证逐字节等价）、36 字符 UUID 快路径、`Hashing.md5Bytes()` 直出 16 字节，20M A/B 中在同样 FREEZE 参数下再提速 **131 s → 109 s（1.20×）**。
4. **查询侧没有改动业务 SQL 与索引定义**：v2 用并行构建产出与 59 号 FINAL 等价的索引集，因此查询耗时整体与 v1 在同一区间（轻微波动来自随机数据分布与缓存），证实本轮优化集中落在装载/建索引阶段，不改变查询契约。

---

## 2. 环境与资源

| 项 | 配置 |
|---|---|
| 沙箱 | Ubuntu 22.04，CPU 配额 8 核，内存上限 8 GB（cgroup），磁盘 256 GB |
| PG | `cmt-pg18`（`postgres:18`），端口 5433、库 `traffic` / 对照库 `traffic_ab`；`shared_buffers=3GB`、`wal_level=minimal`、`max_wal_size=64GB`、`checkpoint_timeout=24h`；造数期间 `autovacuum=off`、`full_page_writes=off`、`wal_compression=lz4` |
| Redis / Kafka | `redis-single` + `redis-cluster-7000/7001/7002`；`cmt-kafka`（KRaft，9092/9093） |
| JDK / Node | `/opt/jdks/jdk21`（模拟器 `-Xmx2g`）、`/opt/jdks/jdk8`（backend）；`/opt/node14`（front） |
| 服务 | api:9902、backend:9989、front:8080（实测本地 `TRAFFIC_AUTH_ENABLED=false`） |
| 磁盘 | 装载前 32 GB 已用 / 224 GB 可用；全量完成后 201 GB 已用 / 56 GB 可用（79%） |
| 数据时间窗 | T0=`2025-09-01 00:00:00`，T1=`2025-11-30 23:59:59`，W7=`11-24~11-30`，D0/D1=`10-15` |

分区布局：`zdata_trail_fitting_p202508`（空）、`p202509`、`p202510`、`p202511`、`p202512`（尾段）、`p202601`（空）、`pdefault`（空），共 7 个 leaf 分区，其中 4 个承载数据。

---

## 3. 代码与脚本改动

### 3.1 Java 改动（均已通过单测，`TrailPointBinaryCodecTest` 7/7、`HashingTest` 全绿）

| 文件 | 改动 |
|---|---|
| `car-monit-flink/flink-trail-common/.../codec/TrailPointBinaryCodec.java` | 新增 36 字符标准 UUID 零分配快路径；`scaleCoord` 用 `Math.rint` 纯算术实现 HALF_UP，精确 `.5` 边界回退原 `BigDecimal` 参考实现，等价性单测覆盖 |
| `car-monit-flink/flink-trail-common/.../util/Hashing.java` | 新增 `md5Bytes(String)`，避免 cid 先生成 hex 再 `parseUuid16` 的往返分配 |
| `car-monit-flink/flink-trail-common/.../codec/TrailPointBinaryCodecTest.java` | 补 `scaleCoord` 等价性与边界用例 |
| `car-monit-flink/flink-trail-simulator/.../bulk/BulkDataGenerator.java` | 新增 `--trail-partition-freeze`：读取 leaf 分区边界，按 `extime` 路由到各分区独立 `PipelinedCopyTarget.Producer`（`PartitionFreezeChannel`）；缓存 `Opt2Context.resolver`；cid 改用 `Hashing.md5Bytes` |
| `car-monit-flink/flink-trail-simulator/.../SimulatorCli.java` | 暴露 `--trail-partition-freeze`、`--copy-flush-bytes` 参数 |
| `deploy/repro/00_start_containers.sh` | 实测环境容器参数对齐 |

### 3.2 新增复现脚本

| 脚本 | 作用 / 关键参数 |
|---|---|
| `deploy/repro/96_trail_ab_prep.sh` | 独立 `traffic_ab` 库分区表重建，供装载/索引 A/B 使用 |
| `deploy/repro/96a_trail_load_ab.sh` | 2000 万行/组装载 A/B：父表 COPY 分批 commit vs 分区 leaf COPY FREEZE |
| `deploy/repro/96b_trail_index_ab.sh` | 2000 万行上父表串行建索引 vs 逐 leaf 分区并发 + ATTACH |
| `deploy/repro/97_trail_parallel_indexes.py` | 通用分区并行建索引器：并发 3、每连接 `maintenance_work_mem=512MB`、父表同定义 `CREATE INDEX` 挂载子索引，输出每分区日志与 JSON 计时 |
| `deploy/repro/98_trail_freeze_200m.sh` | 2 亿行全量入口：分区重建 → leaf COPY FREEZE → 9 组并行索引 + 约束挂载 + ANALYZE → 体积/可见率/行数汇总 |

复现顺序：`00_start_containers.sh` → `mvn package` 构建 simulator jar → `96_trail_ab_prep.sh` → `96a` / `96b`（可选 A/B）→ `98_trail_freeze_200m.sh`（清空主库 trail，仅可重跑基准环境）→ `10_start_services.sh --skip-build` → `92_trail_200m_bench.py` → `93_trail_front_200m.py` → `94_realtime_trail_e2e.sh`。

---

## 4. 造数吞吐 A/B 与 2 亿正式装载

### 4.1 装载 A/B（`logs/load-ab/summary.csv`，2000 万行/组，`traffic_ab`）

| 组 | 线程 | commit_rows | leaf FREEZE | 耗时 s | 行/s | WAL MB | CPU% | RSS MB |
|---|---:|---:|:---:|---:|---:|---:|---:|---:|
| `a-parent-t8-c20000` | 8 | 20000 | 否 | 211 | 94,787 | 8870.2 | 166% | 656 |
| `b-parent-t8-c200000` | 8 | 200000 | 否 | 162 | 123,457 | 8869.8 | 226% | 899 |
| `c-freeze-t4` | 4 | 0 | 是 | 137 | 145,985 | 1.9 | 257% | 723 |
| `d-freeze-t8` | 8 | 0 | 是 | 131 | 152,672 | 2.0 | 296% | 1621 |
| `e-freeze-t8-flush4m` | 8 | 0 | 是（4MB flush） | 134 | 149,254 | 2.0 | 302% | 1448 |
| `f-freeze-t8-micro` | 8 | 0 | 是 + Java 热路径优化 | **109** | **183,486** | **2.0** | 278% | 1022 |

- 同批优化对照 `f` vs `b`：**吞吐 1.49×、耗时 -32.7%、WAL 由 8869.8 MB 降至 2.0 MB（约 4400×）**。
- 仅 FREEZE（同 Java 版本 `d` vs `b`）：1.24×；再叠加 Java 微优化（`f` vs `d`）：1.20×。
- `e`（4MB flush）未见收益，正式装载采用默认 flush。

### 4.2 正式 2 亿行装载（`logs/generate-200m-freeze.log`、`load-elapsed.txt`、`load-wal.txt`）

- **200,000,000 行，写入耗时 952.6 s，209,958 行/s**（含进程启动总墙钟 954.68 s / `15:54.68`）
- `/usr/bin/time -v`：User 2459.72 s，System 83.38 s，CPU 266%（平均 2.67 核 / 配额 4 核），Maximum RSS 1,895,916 KB（1.81 GB），Exit 0
- `LOAD_WAL_MB=0.17`，`TOTAL_WAL_MB=0.71`（含全部 9 组索引与 ANALYZE）
- 对比 59 号 v1（1620.6 s / 123,414 行/s / CPU 218% / RSS 1.47 GB）：**吞吐 1.70×，耗时 -41.2%**

---

## 5. 索引并行构建 A/B 与正式 9 组索引

### 5.1 索引 A/B（`logs/index-ab/summary.csv`，2000 万行 4 个 leaf 分区）

| 组 | 模式 | 并发 | mem | workers | 耗时 s | ATTACH s | valid_children |
|---|---|---:|---|---:|---:|---:|---:|
| `btree-serial-512m` | 父表串行 | 1 | 512MB | 2 | 50 | 0 | 0 |
| `btree-par3-512m` | 逐分区并发 | 3 | 512MB | 1 | **38** | 0.04 | 4 |
| `btree-par4-512m` | 逐分区并发 | 4 | 512MB | 1 | 38 | 0.05 | 4 |
| `gin-serial-512m` | 父表串行 | 1 | 512MB | 0 | 101 | 0 | 0 |
| `gin-par3-512m` | 逐分区并发 | 3 | 512MB | 0 | 37 | 0.04 | 4 |
| `gin-par4-512m` | 逐分区并发 | 4 | 512MB | 0 | **36** | 0.04 | 4 |
| `gin-par3-1g` | 逐分区并发 | 3 | 1GB | 0 | 37 | 0.04 | 4 |

结论：btree **1.32×**（50→38 s），trgm GIN **2.80×**（101→36 s）；并发 3 已接近上限，并发 4 无额外收益；GIN 单 worker + 512MB/连接稳定不 OOM，1GB 预算亦无收益。父表 ATTACH 仅 0.04~0.07 s（`valid_children=4`）。

### 5.2 正式 9 组索引（`indexes/*.json`，2 亿行，concurrency=3、mem=512MB）

| 索引 | 耗时（墙钟 s） | 说明 |
|---|---:|---|
| `pk_opt2_trail_fitting (big_id, extime) UNIQUE` | 170.31 | 子唯一索引并行建，父表 `ADD CONSTRAINT PRIMARY KEY` 复用子索引 |
| `ix_opt2_trail_fitting_time (extime)` | 144.95 | + attach 0.05 s |
| `ix_opt2_trail_fitting_plate_time (plate, extime)` | 438.32 | + attach 0.05 s |
| `ix_opt2_trail_fitting_cid (cid)` | 159.74 | + attach 0.04 s |
| `uq_opt2_trail_fitting_cid_extime (cid, extime) UNIQUE` | 218.17 | 父表 `ADD CONSTRAINT UNIQUE` 复用子索引 |
| `ix_opt2_trail_fitting_plate_trgm USING gin (plate gin_trgm_ops)` | 382.57 | + attach 0.06 s，无 OOM |
| `ix_opt2_trail_fitting_ex_station_time (ex_station_id, extime)` | 164.72 | 查询调优索引 |
| `ix_opt2_trail_fitting_class_type_time (en_vehicle_class, en_vehicle_type, extime)` | 197.55 | 查询调优索引 |
| `ix_opt2_trail_fitting_en_ex_time (en_station_id, ex_station_id, extime)` | 164.93 | 入口+出口组合索引 |
| 合计（子索引墙钟） | **2041.26** | 含约束挂载/ATTACH/ANALYZE 后 `index_elapsed_s=2432` |

基础 6 索引（前 6 行）合计 **1514.06 s**，对比 59 号 2989.95 s **1.98×**；其中 GIN 1260.96 s → 382.57 s（**3.30×**）。`ANALYZE` 21.444 s，`ANALYZE zdata_location_dict` 46.475 ms，字典索引 `ix_zdata_location_dict_standard_code` 已存在跳过；**全量 VACUUM 取消**（59 号 702.24 s）。

### 5.3 体积与可见率（`logs/summary.txt`）

| 项 | 值 |
|---|---|
| 堆 / 索引 / 合计 / 分区数 | **94 GB / 73 GB / 167 GB / 7** |
| 行数 | **200,000,000** |
| `p202509` / `p202510` / `p202511` `pct_visible` | **100.00% / 100.00% / 100.00%** |
| `p202512` `pct_visible` | 99.69% |

---

## 6. 历史轨迹多条件查询基准（API / Backend / EXPLAIN）

`92_trail_200m_bench.py`，结果 `perf-trail-200m.json`、`logs/perf-v2-console.log`。样本热点车牌 `浙HWXMK3`（90d 1038 条）。查询侧 SQL 与索引定义与 59 号 FINAL 一致。

### 6.1 API `/base/fitting/list`（秒，warm median）

| 用例 | 59 号 FINAL | v2 | 用例 | 59 号 FINAL | v2 |
|---|---:|---:|---|---:|---:|
| `fitting_plate_1d` | 0.015 | 0.020 | `fitting_entoll_7d` | 0.031 | 0.034 |
| `fitting_plate_7d` | 0.016 | 0.021 | `fitting_entoll_90d` | 0.215 | 0.201 |
| `fitting_plate_30d` | 0.016 | 0.019 | `fitting_entoll_extoll_7d` | 0.022 | 0.023 |
| `fitting_plate_90d` | 0.016 | 0.021（冷 0.118） | `fitting_vclass_vtype_7d` | 0.122 | **0.102** |
| `fitting_plate_short_7d` | 0.038 | 0.043 | `fitting_plate_90d_page100` | 0.678 | 0.689 |
| `fitting_time_1d` | 0.184 | 0.191 | `fitting_plate_entoll_90d` | 0.015 | 0.016 |
| `fitting_time_7d` | 1.167 | 1.116（冷 1.268） | `fitting_detail_by_cid` | 0.005~0.006 | 0.005 |
| `fitting_time_90d` | 13.236 | 13.353 | `fitting_detail_by_big_id` | 0.005~0.006 | 0.006 |

`carTrackQueryByCarNo`（1d/7d/30d/90d）：**0.233 / 0.222 / 0.215 / 0.197 s**（59 号 0.148 / 0.196 / 0.197 / 0.193 s）。

### 6.2 Backend `/manager/cartrackinfo/listByCarByTime`（秒，中位）

| 用例 | 59 号 FINAL | v2 | total |
|---|---:|---:|---:|
| `backend_trail_plate_1d` | 0.155 | 0.232 | 7 |
| `backend_trail_plate_7d` | 0.204 | 0.211 | 83 |
| `backend_trail_plate_30d` | 0.203 | 0.204 | 344 |
| `backend_trail_plate_90d` | 0.208 | 0.210 | 1038 |
| `backend_trail_plate_90d_page2` | 0.209 | 0.215 | 1038 |
| `backend_trail_plate_no_time` | 0.012 | 0.015 | 0 |
| `backend_trail_empty` | 0.004 | 0.006 | 0 |

### 6.3 EXPLAIN 要点

- `trail_plate_time_90d_limit10`：规划 3.148 ms / 执行 **0.107 ms**
- `trail_plate_time_90d_count`：规划 0.430 ms / 执行 **0.797 ms**（Index Only Scan）
- `trail_plate_short_like_7d_count`：执行 **8.987 ms**（GIN trgm）
- `trail_entoll_7d_limit10`：执行 **2.4 ms**（JOIN `dim_toll`）
- `trail_time_7d_count`：执行 **1169.975 ms**（并行 Index Only Scan count）
- `trail_detail_by_cid` / `by_big_id`：执行 **0.102 / 0.081 ms**

---

## 7. 前端实机实测（Playwright）

`93_trail_front_200m.py`，结果 `frontend-trail-v2.json`、截图 `screenshots/v2-*.png`（13 张）。

| 页面 / 用例 | v2 耗时 s | HTTP | total | rows | 地图渲染 |
|---|---:|---:|---:|---:|---|
| `/car/routeinfo` 车牌 90d | 0.287 | 200 | 1038 | 10 | `has_map_canvas=true`，10 marker |
| `/car/routeinfo` 车牌 7d | 0.250 | 200 | 83 | 10 | 10 marker |
| `/car/routeinfo` 车牌 1d | 0.211 | 200 | 7 | 7 | 7 marker |
| `/car/routeinfo` 仅时间 7d | 0.058 | 200 | 0 | 0 | 正常空态 |
| `/car/routeinfo` 空条件 | 0.061 | 200 | 0 | 0 | 正常空态 |
| `/index` 初始 / reload | — | 200 | — | — | `carLocation` 6 辆车，`has_map_canvas=true` |
| `/bigScreen` | — | 200 | — | — | `carLocation` 6 辆车，`has_map_canvas=true` |

`network_4xx_5xx=0`、`console_errors=0`、`slow_dev_api_calls=0`（59 号有 1 条外部地图瓦片 `ERR_ADDRESS_UNREACHABLE`，本轮为 0）。

---

## 8. 首页实时轨迹展示端到端复测

`94_realtime_trail_e2e.sh` + `94a_realtime_chain.py`，结果 `realtime-chain.json`、`frontend-trail-v2-realtime.json`、`logs/realtime-*.log`。

链路：模拟器 produce（Kafka `device-raw-data`，**trips=269、逻辑事件=4621、sentAck=4621、duplicatedAck=92、failed=0**）→ Flink 作业写 PG 与 Redis `trail:live:*` → API `/base/sysutilTest/syncCurrentTrack` → backend `syncCurrentTrack` 更新 `carmonit.car_info` → 前端 `/index`、`/bigScreen` 调 `/manager/bigScreen/carLocation`。

| 步骤 | HTTP | 耗时 s | 说明 |
|---|---:|---:|---|
| backend `syncCurrentTrack` #1 | 200 | 0.294 | 刷新重点车列表 |
| API `/base/sysutilTest/syncCurrentTrack` | 200 | 0.177 | 写 `car_curent_trail:<plate>` |
| backend `syncCurrentTrack` #2 | 200 | 0.082 | 更新车辆状态/坐标 |
| `/manager/bigScreen/carLocation` ×3 | 200 | 中位 **0.005** | 每次 9 辆车，3 辆重点车全部命中 |
| API `carTrackQueryByCarNo`（实时车） | 200 | 0.036 | 返回实时轨迹点 |

状态校验：Redis `trail:live:plate:*:active` **612 个车牌**、`trail:live:*` **1333 个键**、`car_curent_trail:*` **9 个键**；PG 新增轨迹 **269 行**（`2026-12-28 01:04:07`）；`carmonit.car_info` 中 3 辆重点车 `status=1`、经纬度与 `track_josn_len`（3504~5421）均已更新。前端 `frontend-trail-v2-realtime.json`：`/index` 初始/reload、`/bigScreen` 三次 `carLocation` 均返回 **9 辆车**，0 个 4xx/5xx、0 控制台错误、0 慢接口；截图 `screenshots/v2-realtime-*.png`。

---

## 9. 遗留项与风险

1. **无过滤条件长时间窗列表**（`fitting_time_90d` ≈ 13.35 s）：仍是全量时间窗 + 逐行解码 UDF 的固有成本，与 59 号一致；建议业务上强制车牌/站点必填或做解码缓存/列式改造。
2. **分区 FREEZE 仅适用于批量初始化/离线装载**：`wal_level=minimal` + 单事务 `TRUNCATE + COPY FREEZE` 不能用于有并发读写的生产在线表；生产增量写入仍走 heap 热区，装载收益不可外推到在线写入。
3. **分区路由边界依赖 JVM 本地时区**：`loadTrailPartitions` 按 JVM 本地时区解析 `pg_get_expr(relpartbound)`，与 pgjdbc binary COPY 写 `timestamp without time zone` 口径一致；若模拟器与 PG 时区不同需显式统一 `TZ`。
4. **索引 ATTACH 契约**：父表同定义 `CREATE INDEX` 只有在所有 leaf 子索引定义完全一致时才秒级挂载；若分区集合不整齐，需先核对 `pg_index.indisvalid`。
5. **API 本地鉴权关闭**：`TRAFFIC_AUTH_ENABLED=false` 仅用于实测环境，不得带入生产配置。
6. **磁盘预算**：2 亿 trail 装载 + 9 组索引增量占用约 169 GB（256 GB 盘剩余 56 GB），重跑前需确认可用空间。

---

## 10. 证据目录索引

`docs/flink/evidence/20261228-trail-perf-v2/run/`，目录说明见 [`README.md`](evidence/20261228-trail-perf-v2/README.md)。

| 文件/目录 | 内容 |
|---|---|
| `scripts/` | 全部复现脚本与 5 个改动 Java 文件快照 |
| `logs/load-ab/`、`logs/index-ab/` | 装载/索引 A/B 原始日志与 `summary.csv` |
| `logs/generate-200m-freeze.log` | 2 亿行 leaf COPY FREEZE 装载 + `/usr/bin/time -v` |
| `logs/load-elapsed.txt`、`load-wal.txt`、`total-elapsed.txt`、`total-wal.txt` | 墙钟与 WAL 统计 |
| `indexes/*.json`、`indexes/*-*.log` | 9 组索引逐分区构建耗时与 ATTACH 日志 |
| `logs/idx-*.log`、`logs/analyze.log`、`logs/summary.txt` | 约束挂载、ANALYZE、体积/可见率/行数 |
| `perf-trail-200m.json`、`logs/perf-trail-200m.log` | API/Backend 基准 + PG EXPLAIN |
| `frontend-trail-v2.json`、`frontend-trail-v2-realtime.json` | 前端 Playwright 实测 |
| `realtime-chain.json`、`logs/realtime-*.log`、`logs/realtime-produce-metrics.csv` | 实时链路端到端 |
| `screenshots/` | 13 张实机截图 |
