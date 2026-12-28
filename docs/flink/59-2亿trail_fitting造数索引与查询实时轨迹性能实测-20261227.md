# 59 - opt2 `trail_fitting` 2 亿行造数、索引构建、历史轨迹查询与首页实时轨迹性能实测（2026-12-27）

> 基线提交：`3089aa5c`（`docs/unified-lakehouse-v1`）；本报告全部证据位于
> `docs/flink/evidence/20261227-opt2-200m-trail-perf/`，复现脚本快照位于其 `run/scripts/`。
> 全部结论均来自本机实机运行的结果文件，未做估算；所有改动均给出改动前/后实测对照。
>
> 并发说明：另一会话同时在跑 snapshot 5 亿实测并在 `3e996974` 推送了 `feerecords/ext` 的 COPY FREEZE 改造；
> 本次未改动其涉及的 Java 代码，仅新增 `deploy/repro/90*~95*` 脚本与少量启动/夹具脚本修正，无文件冲突。

---

## 1. 结论速览

| 项目 | 结果 |
|---|---|
| 2 亿行造数（Flink 模拟器 bulk + PG binary COPY） | **200,000,000 行 / 1620.6 s / 123,414 行/s**，模拟器 RSS 1.50 GB、CPU 218% |
| 基础索引（5 棵 btree + 1 棵 trgm GIN） | 全部建完；GIN 经历 **2 次容器 OOM** 后以单 worker 512MB 成功（21:00.959） |
| `VACUUM (ANALYZE)` | 702.2 s（11:42.240） |
| 查询调优（新增 4 棵索引 + 字典表索引 + 覆盖/组合索引） | 多条件入口站 **22.97 s → 0.031 s（741×）**；入口+出口站 **22.90 s → 0.022 s（1041×）**；车型车种 **15.05 s → 0.122 s（123×）**；深分页解码 **2.43 s → 0.678 s（3.6×）** |
| 前端历史轨迹页 `/car/routeinfo` | 90d 车牌查询 0.276 s、7d 0.262 s、1d 0.217 s，10 条轨迹点全部渲染，0 个 4xx/5xx |
| 首页 `/index` 与大屏 `/bigScreen` 实时轨迹 | Kafka→Flink→Redis→API→Backend→前端全链路打通，6 辆车实时展示，`/manager/bigScreen/carLocation` 中位 **0.005 s** |

关键发现：

1. **2 亿行下真正拖垮多条件查询的不是数据量本身，而是缺失匹配索引**：无入口站/车型索引时优化器退化到按 `extime` 倒序扫描索引并逐行回表过滤，7 天内 1542 万行规模下造成 22~30 s；补齐复合索引后均降到 0.02~0.22 s。
2. **轨迹点解码 UDF `opt2_trailpoints_json` 的隐藏瓶颈是字典表无索引**：函数内按 `standard_code` 查询 `jl_data01.zdata_location_dict`（1644 行）逐点 Seq Scan，约 0.29 ms/点；给该表加 `(standard_code)` 普通 btree 索引后降到 0.11 ms/次，解码 1000 行从 **2.5 s → 0.69 s**。部分索引带 `WHERE raw_code IS NOT NULL` 时无法被该查询命中，必须使用普通索引。
3. **GIN 索引构建受容器内存上限约束**：`maintenance_work_mem` 按 worker 独立分配，7 GB 容器 + 3 GB shared_buffers 下，2GB×4 或 768MB×2 并与 JVM/前端编译并行均触发 OOM kill；降到 512MB + 单 worker 后稳定完成。

---

## 2. 环境与资源

| 项 | 配置 |
|---|---|
| 沙箱 | Ubuntu 22.04，CPU 配额 8 核，内存上限 8 GB（cgroup），磁盘 256 GB |
| PG | `cmt-pg18`（`postgres:18`），端口 5433、库 `traffic`，`--memory=7g --shm-size=1g`；`shared_buffers=3GB`、`work_mem=128MB`、`maintenance_work_mem=1GB`、`effective_cache_size=6GB`、`max_wal_size` 默认；造数期间临时 `autovacuum=off`、`full_page_writes=off`、`wal_compression=lz4`，结束后已恢复 |
| Redis | `redis-single`（6379）+ `redis-cluster-7000/7001/7002`（cluster_state:ok） |
| Kafka | `cmt-kafka`（`apache/kafka:3.9.0`，KRaft，host network，9092/9093） |
| JDK | `/opt/jdks/jdk21`（软链至 sdkman 21.0.13.1.2-amzn）、`/opt/jdks/jdk8`（Temurin 1.8.0_514） |
| Node | `/opt/node14` v14.21.3；`node-sass@4.14.1` 使用 `npmmirror.com` 预编译 `linux-x64-83_binding.node` 修复 |
| 服务 | api:9902（JDK21，`-Xmx1024m`，`TRAFFIC_AUTH_ENABLED=false` 仅本地实测）、backend:9989（JDK8，`-Xmx1024m`）、front:8080（Node14，`--max-old-space-size=2048`） |
| 磁盘 | 清理旧任务数据后 3.6 GB 已用；造数+索引完成后 160~177 GB 已用 / 79~96 GB 可用；数据库 `traffic` 162 GB，其中 trail 分区堆 92 GB |
| 时间窗 | T0=`2025-09-01 00:00:00`，T1=`2025-11-30 23:59:59`，W7=`11-24~11-30`，W30=`11-01~11-30`，D0/D1=`10-15` |

分区布局：`zdata_trail_fitting` 按月分区 `p202508`（空）、`p202509` 30 GB、`p202510` 32 GB、`p202511` 31 GB、`p202512` 67 MB、`p202601`（空）、`pdefault`（空）。

---

## 3. 复现脚本清单

全部脚本已快照至 `docs/flink/evidence/20261227-opt2-200m-trail-perf/run/scripts/`。

| 脚本 | 作用 / 关键参数 |
|---|---|
| `00_start_containers.sh`、`01_rebuild_db.sh` | 已有环境重建脚本；本次修正 `01` 中 `carmonit.car_info` 夹具写入（`opt2test001`/`赣CBR056`） |
| `10_start_services.sh` | 启动 api/backend/front；本次增加 `API_XMX`/`BACKEND_XMX`/`FRONT_MAX_OLD_SPACE`/`TRAFFIC_AUTH_ENABLED` 可调项 |
| `90_rebuild_optimized_200m_trail.sh` | 清空 trail、删 PK/唯一约束/4 个二级索引、重建 2025-08~2026-01 月分区 + default；`--tables=trail --seed-trails=true --copy-format=binary --skip-analyze=true --threads=8 --commit-rows=20000 --vehicle-pool=200000`；支持 `RESUME=1` 续跑 |
| `90a_trail_gen_ab.sh` | 造数吞吐 A/B 实验（500 万行/组、2000 万行长跑），输出 `logs/trail-gen-ab.csv` |
| `91_trail_postload.sql` | 逐棵重建 5 棵 btree + trgm GIN + ANALYZE，`\timing` 记录耗时 |
| `91b_trail_trgm_vacuum.sql` | GIN OOM 后续跑段：`maintenance_work_mem='512MB'`、`max_parallel_maintenance_workers=0`，GIN + ANALYZE + `VACUUM (ANALYZE)` |
| `92_trail_200m_bench.py` | API 列表/详情/`carTrackQueryByCarNo`、Backend `listByCarByTime` 全套基准 + PG EXPLAIN；支持 `--skip-cold`、`--explain-only`；输出 `perf-trail-200m*.json` |
| `93_trail_front_200m.py` | Playwright 前端实测：`/car/routeinfo` 5 组查询、`/index` 首页、`/bigScreen` 大屏，捕获 `/manager/bigScreen/carLocation` 与截图；支持 `TAG`、`SKIP_HISTORY=1` |
| `94_realtime_trail_e2e.sh` | Kafka KRaft 启动与 topic `device-raw-data` → Flink 作业（`flink-trail-tools-1.0.0.jar job`，`--redis.enabled=true`，`--parallelism=2`）→ 模拟器 `--mode=produce --rate=3 --duration=90 --time-scale=60` → `94a_realtime_chain.py` |
| `94a_realtime_chain.py` | 种 3 辆重点车到 `carmonit.car_info` → backend `syncCurrentTrack` #1 → API `/base/sysutilTest/syncCurrentTrack` → backend `syncCurrentTrack` #2 → 校验 Redis 与 `car_info` → `/manager/bigScreen/carLocation` ×3 + `carTrackQueryByCarNo` |
| `95_trail_tuning_indexes.sql` | 调优索引：`(en_station_id,extime)`、`(ex_station_id,extime)`、`(en_vehicle_class,en_vehicle_type,extime)` + `zdata_location_dict(standard_code)` |
| `95b_trail_en_station_covering.sql` | 重建入口站覆盖索引 `(en_station_id,extime) INCLUDE (ex_station_id)` |
| `95c_trail_en_ex_combo_index.sql` | 增加入口+出口组合索引 `(en_station_id,ex_station_id,extime)` |

复现顺序：`00` → `01` → 构建 `flink-trail-simulator-1.0.0.jar` / `flink-trail-tools-1.0.0.jar` → `90a`（可选 A/B）→ `90`（若 GIN 失败则续跑 `91b`）→ `10 --skip-build` → `92` → `93` → `94` → `95/95b/95c` 后重跑 `92`/`93`。

---

## 4. 造数吞吐 A/B 与 2 亿正式造数

### 4.1 A/B 实验（`logs/trail-gen-ab.csv`）

| 组 | 线程 | commit_rows | 行数 | 耗时 s | 行/s | CPU% |
|---|---:|---:|---:|---:|---:|---:|
| 5M 基线 | 4 | 200000 | 5,000,000 | 34.3 | 145,700 | 249 |
| 5M 基线 | 8 | 200000 | 5,000,000 | 34.6 | 144,371 | 291 |
| 5M 基线 | 12 | 200000 | 5,000,000 | 47.4 | 105,387 | 246 |
| 5M 基线 | 16 | 200000 | 5,000,000 | 51.2 | 97,750 | 239 |
| 5M 调批 | 8 | 50000 | 5,000,000 | 30.8 | **162,417** | 309 |
| 5M 调批 | 8 | 500000 | 5,000,000 | 48.4 | 103,284 | 202 |
| 5M 调参 | 8 | 50000 | 5,000,000 | 44.5 | 112,448 | 224 |
| 5M 调参 | 8 | 20000 | 5,000,000 | 30.0 | **166,750** | 320 |
| 5M 调参 | 6 | 50000 | 5,000,000 | 42.1 | 118,782 | 253 |
| 20M 长跑 | 8 | 20000 | 20,000,000 | 153.7 | **130,141** | 246 |
| 20M 长跑 | 8 | 200000 | 20,000,000 | 158.4 | 126,287 | 242 |
| 20M 长跑（关 lz4） | 8 | 20000 | 20,000,000 | 156.2 | 128,048 | 231 |

结论：8 线程为最优；短跑中 `commit_rows=20000` 峰值 16.7 万行/s，但 20M 长跑收敛到约 13 万行/s，`commit_rows` 与 `wal_compression` 影响不显著（差异 <3%）。正式造数采用 `threads=8, commit_rows=20000, binary COPY, lz4`。

### 4.2 正式 2 亿行造数（`logs/generate-200m-trail-simulator.log`）

- **200,000,000 行，1620.6 s（27:01.67），123,414 行/s**
- `/usr/bin/time -v`：User 3463.81 s，System 72.30 s，CPU 218%，Maximum RSS 1,537,152 KB（1.47 GB），Exit 0
- 唯一告警：`WARN PartitionMaintenance - 预建轨迹分区失败 ... function jl_data01.ensure_trail_partition_month(date) does not exist`——分区已由 `90` 脚本预先建好，不影响造数
- 造数早期 cgroup `memory.current` 曾接近 8 GB 上限（主要是 page cache），进程未被 OOM kill

---

## 5. 索引构建与 OOM 事故

### 5.1 首次执行（`logs/postload-indexes.log`）

| 顺序 | 索引/约束 | 耗时 | 结果 |
|---|---|---:|---|
| 1 | `pk_opt2_trail_fitting (big_id, extime)` | 590.87 s（09:50.868） | 成功，big_id 近似有序 |
| 2 | `ix_opt2_trail_fitting_time (extime)` | 176.27 s（02:56.273） | 成功 |
| 3 | `ix_opt2_trail_fitting_plate_time (plate, extime)` | 461.19 s（07:41.189） | 成功 |
| 4 | `ix_opt2_trail_fitting_cid (cid)` | 232.32 s（03:52.322） | 成功 |
| 5 | `uq_opt2_trail_fitting_cid_extime (cid, extime)` | 268.34 s（04:28.344） | 成功，随机 md5 分布代价最高 |
| 6 | `ix_opt2_trail_fitting_plate_trgm USING gin (plate gin_trgm_ops)` | — | **PG 后端被 OOM kill**，`server closed the connection unexpectedly` |

### 5.2 OOM 事故与处置（`logs/oom-gin-incident.log`）

- 第 1 次（23:17:57）：`maintenance_work_mem=2GB × 4 workers` 建 GIN，PG 客户端后端 PID 673 `terminated by signal 9: Killed`。
- 第 2 次（23:33:52）：降到 `768MB × 2 workers`，但与 api/backend JVM 和前端 webpack 编译并行，checkpointer PID 773 被 OOM kill。
- 处置：停掉其他服务，重启容器，`91b_trail_trgm_vacuum.sql` 改为 `maintenance_work_mem='512MB'`、`max_parallel_maintenance_workers=0`（GIN 本身不支持并行构建，并行 worker 反而成倍占用内存）。
- 第 3 次成功（`logs/postload-trgm-vacuum.log`）：
  - `CREATE INDEX ... gin_trgm_ops`：**1260.96 s（21:00.959）**
  - `ANALYZE`：**23.60 s**
  - `VACUUM (ANALYZE)`：**702.24 s（11:42.240）**
- 数据完整性复核：`select count(*) from jl_data01.zdata_trail_fitting` = **200,000,000**。

### 5.3 体积（`logs/table-sizes.txt`、`logs/index-sizes-after.log`、`logs/db-size-after.txt`）

- 分区堆合计 **92 GB**，索引合计约 **70 GB**（含 Legacy 分区 trgm `plate_idx` 约 6.2 GB/月）；数据库 `traffic` 总大小 162 GB。
- 单月最大索引：`cid_extime_key` 3.0~3.3 GB、`plate_extime_idx` 2.5~2.7 GB、`cid_idx` 2.5~2.7 GB、`plate_idx`（trgm）2.0~2.1 GB、`pkey` 1.9~2.1 GB、`extime_idx` 1.4~1.5 GB。

---

## 6. 历史轨迹多条件查询基准与调优（API / Backend / PG）

`92_trail_200m_bench.py` 对以下三组状态各跑一遍完整用例，输出 `perf-trail-200m-baseline.json`、`perf-trail-200m-after.json`、`perf-trail-200m-final.json`：

- **BASE**：仅 91 重建的基础索引（时间、车牌+时间、cid、PK、trgm）
- **AFTER**：追加 `95_trail_tuning_indexes.sql`（入口站/出口站/车型车种 3 索引 + `zdata_location_dict(standard_code)`）
- **FINAL**：再追加 `95b` 覆盖索引与 `95c` 入口+出口组合索引

### 6.1 API 列表（秒，warm median）

| 用例 | BASE | AFTER | FINAL | 加速比 |
|---|---:|---:|---:|---:|
| `fitting_plate_1d` | 0.036 | 0.016 | **0.015** | 2.4× |
| `fitting_plate_7d` | 0.037 | 0.019 | **0.016** | 2.3× |
| `fitting_plate_30d` | 0.035 | 0.018 | **0.016** | 2.2× |
| `fitting_plate_90d` | 0.037 | 0.017 | **0.016** | 2.3× |
| `fitting_plate_short_7d`（LIKE `%MK3%`） | 0.057 | 0.042 | **0.038** | 1.5× |
| `fitting_entoll_7d` | 22.974 | 0.033 | **0.031** | **741×** |
| `fitting_entoll_90d` | 30.153（2 次均值） | 0.211 | **0.215** | **140×** |
| `fitting_entoll_extoll_7d` | 22.904 | 0.123 | **0.022** | **1041×** |
| `fitting_plate_entoll_90d` | 0.029 | 0.015 | **0.015** | 1.9× |
| `fitting_vclass_vtype_7d` | 15.046 | 0.250 | **0.122** | **123×** |
| `fitting_plate_90d_page100` | 2.427 | 0.695 | **0.678** | 3.6× |
| `fitting_time_1d` | 0.228 | 0.209 | **0.184** | 1.2× |
| `fitting_time_7d` | 1.141 | 1.132 | 1.167 | ~1.0× |
| `fitting_time_90d` | 13.599 | 13.640 | **13.236** | ~1.0× |

`fitting_detail_by_cid` / `by_big_id`：BASE 首查 0.416 / 0.261 s（冷），AFTER/FINAL 均降至 0.016 / 0.015 s（约 0.005~0.006 s 热查）。

`carTrackQueryByCarNo`：`trackByCarNo_plate_1d/7d/30d/90d` FINAL 分别为 **0.148 / 0.196 / 0.197 / 0.193 s**（BASE 0.276 / 0.265 / 0.241 / 0.231 s）。

### 6.2 Backend `/manager/cartrackinfo/listByCarByTime`（秒，中位）

| 用例 | BASE | AFTER | FINAL | total |
|---|---:|---:|---:|---:|
| `backend_trail_plate_1d` | 0.217 | 0.161 | **0.155** | 7 |
| `backend_trail_plate_7d` | 0.445 | 0.206 | **0.204** | 82 |
| `backend_trail_plate_30d` | 0.250 | 0.200 | **0.203** | 344 |
| `backend_trail_plate_90d` | 0.237 | 0.207 | **0.208** | 1030 |
| `backend_trail_plate_90d_page2` | 0.263 | 0.213 | **0.209** | 1030 |
| `backend_trail_plate_no_time` | 0.014 | 0.012 | **0.012** | 0 |
| `backend_trail_empty` | 0.006 | 0.005 | **0.004** | 0 |

### 6.3 调优逐项记录与实测依据

| # | 改动（脚本） | 问题证据 | 复测结果 |
|---|---|---|---|
| 1 | `95_trail_tuning_indexes.sql`：`(en_station_id,extime)`、`(ex_station_id,extime)`、`(en_vehicle_class,en_vehicle_type,extime)` | EXPLAIN：无入口站索引时按 `extime` 倒序扫描 + 逐行回表过滤 `dim_toll`，7d 22.97 s | `fitting_entoll_7d` 22.974→0.033 s；`fitting_entoll_90d` 30.15→0.211 s；`fitting_vclass_vtype_7d` 15.046→0.250 s |
| 2 | `95_trail_tuning_indexes.sql`：`ix_zdata_location_dict_standard_code ON zdata_location_dict(standard_code)` | `opt2_trailpoints_json` 每点查 1644 行字典表全表扫，解码 1000 行 2.5 s；部分索引 `WHERE raw_code IS NOT NULL` 未被命中，改为普通索引后字典查询 0.11 ms | 解码 1000 行 **2.5 s → 0.69 s**；`fitting_plate_90d_page100` 2.427→0.695 s |
| 3 | `95b_trail_en_station_covering.sql`：入口站索引改 `(en_station_id,extime) INCLUDE (ex_station_id)` | 覆盖索引前入口+出口 7d 冷缓存列表回表 5.2 万行 ~17 s | `fitting_entoll_extoll_7d` 首查 23.479→1.531 s（冷）、中位 0.123→0.022 s |
| 4 | `95c_trail_en_ex_combo_index.sql`：`(en_station_id,ex_station_id,extime)` | 覆盖索引只解决 count，列表仍需回表过滤+排序 | 入口+出口 7d 首查进一步 **1.531→0.903 s**，中位 0.022 s（合计 1041×） |

说明：`fitting_time_90d`（约 13.2 s）对应 90 天全量约 7000 万行按时间倒序回表解码列表，属于「无过滤条件的全量时间窗」场景；实测 `max_parallel_workers_per_gather=8` 对 `count(0)` 无进一步收益（并行度仍为 5，受 3 个月分区与 8 核配额限制），因此未做进一步改动。该项列为遗留优化方向（见 §9）。

### 6.4 最终 EXPLAIN 要点（`perf-trail-200m-final.json`）

- `trail_plate_time_90d_limit10`：`Index Scan Backward using ..._plate_extime_idx`，执行 **0.137 ms**
- `trail_plate_time_90d_count`：`Index Only Scan`，`Heap Fetches: 0`，**0.907 ms**
- `trail_plate_short_like_7d_count`：`Bitmap Index Scan on ..._plate_idx`（pg_trgm GIN），**10.077 ms**
- `trail_time_7d_count`：`Parallel Index Only Scan`（5 workers，`Heap Fetches: 0`），**1360.982 ms**
- `trail_detail_by_cid`：按 cid 唯一索引逐分区点查，**0.122 ms**；`trail_detail_by_big_id`：**0.096 ms**

---

## 7. 前端实机实测（Playwright）

`93_trail_front_200m.py`，结果 `frontend-trail-after.json`、截图 `screenshots/after-*.png`。

| 页面 / 用例 | 耗时 s | HTTP | total | rows | 地图渲染 |
|---|---:|---:|---:|---:|---|
| `/car/routeinfo` 车牌 90d | 0.276 | 200 | 1030 | 10 | `has_map_canvas=true`，10 个 marker，轨迹点段数 [3,8,10,7,8,4,2,4,37,20] |
| `/car/routeinfo` 车牌 7d | 0.262 | 200 | 82 | 10 | 10 个 marker |
| `/car/routeinfo` 车牌 1d | 0.217 | 200 | 7 | 7 | 7 个 marker |
| `/car/routeinfo` 仅时间 7d | 0.047 | 200 | 0 | 0 | 正常空态 |
| `/car/routeinfo` 空条件 | 0.057 | 200 | 0 | 0 | 正常空态 |
| `/index` 首页（初始 / reload） | — | 200 | — | — | `carLocation` 返回 0 辆车（实时链路未启动时），`has_map_canvas=true` |
| `/bigScreen` 大屏 | — | 200 | — | — | `carLocation` 返回 0 辆车，`has_map_canvas=true` |

`network_4xx_5xx = 0`，`slow_dev_api_calls = 0`，`console_errors = 1`（`ERR_ADDRESS_UNREACHABLE`，外部地图瓦片资源，非本系统接口）。

---

## 8. 首页实时轨迹展示端到端实测

`94_realtime_trail_e2e.sh` + `94a_realtime_chain.py`；结果 `realtime-chain.json`、`frontend-trail-realtime.json`、`screenshots/realtime-*.png`。

链路：模拟器 produce（Kafka `device-raw-data`，trips=269、逻辑事件=4784、sentAck=4784、dupAck=89、failed=0）→ Flink 作业写 `jl_data01.zdata_trail_fitting` 与 Redis `trail:live:plate:<plate>:active` / `trail:live:<plate>:<cid>` → API `/base/sysutilTest/syncCurrentTrack` 写 `car_curent_trail:<plate>` → backend `syncCurrentTrack` 更新 `carmonit.car_info` → 前端 `/index`、`/bigScreen` 调 `/manager/bigScreen/carLocation`。

| 步骤 | HTTP | 耗时 s | 说明 |
|---|---:|---:|---|
| backend `syncCurrentTrack` #1（刷新重点车列表） | 200 | 0.109 | — |
| API `/base/sysutilTest/syncCurrentTrack` | 200 | 0.210 | — |
| backend `syncCurrentTrack` #2（更新车辆状态/坐标） | 200 | 0.047 | — |
| `/manager/bigScreen/carLocation` ×3 | 200 | 0.010 / 0.005 / 0.005（中位 **0.005**） | 每次 6 辆车，3 辆测试车全部命中 |
| API `carTrackQueryByCarNo`（实时车） | 200 | 0.083 | 返回实时轨迹点 |

状态校验：Redis `trail:live:plate:*:active` = 402 个车牌、`trail:live:*` 854 个键、`car_curent_trail:*` 6 个；PG 新增轨迹 **452 行**（`2026-12-27 15:17:50` 起）；`carmonit.car_info` 中 3 辆重点车 `status=1`、经纬度与 `track_josn_len`（3840~6402）均已更新。

前端 `frontend-trail-realtime.json`：`/index` 初始加载、reload、`/bigScreen` 三次 `/manager/bigScreen/carLocation` 均返回 **6 辆车**，`network_4xx_5xx=0`、`console_errors=0`、`slow_dev_api_calls=0`，截图见 `screenshots/realtime-index-home.png`、`realtime-index-home-reload.png`、`realtime-bigscreen.png`。

复现坑点记录：

- Kafka 容器 `KAFKA_LISTENERS` 必须写 `PLAINTEXT://:9092,CONTROLLER://:9093`（`0.0.0.0` 会启动失败），`94` 脚本已修正。
- 本地实测需 `TRAFFIC_AUTH_ENABLED=false` 才能直接调 `/base/sysutilTest/syncCurrentTrack`；`10_start_services.sh` 已暴露该开关。
- `carmonit.car_info` 需至少一行模板夹具，`01_rebuild_db.sh` 已修正写入目标 schema。

---

## 9. 遗留项与风险评估

1. **无过滤条件的长时间窗列表**（`fitting_time_90d` ≈ 13.2 s）：需扫描约 7000 万行并逐行调用解码 UDF，当前仅靠 `(extime)` + 并行 Index Only Scan count 难以再降；建议后续业务上强制「车牌/站点」必填或做轨迹点解码结果缓存/列式存储改造。本次未改业务代码以保持线上契约一致。
2. **GIN 构建内存**：2 亿行 trgm GIN 在 7 GB 容器下需 21 分钟、单 worker 512MB；生产若需更快构建，应提高容器内存或采用分区并行构建（`CREATE INDEX ON ONLY parent` + 逐分区并发）并单独设 `maintenance_work_mem`。
3. **索引体积**：调优新增索引使每分区多约 2~3 GB（全表约 +20~30 GB）；上线前需评估磁盘预算与写入放大（本次仅做读基线，未做 2 亿行持续写入压测）。
4. **API 本地鉴权关闭**：`TRAFFIC_AUTH_ENABLED=false` 仅用于本次实测环境，不得带入生产配置。
5. **另一会话冲突**：远端 `3e996974` 修改了 `Opt2OdsMapper`/`BulkDataGenerator` 等 Java 文件并新增 `87_freeze_200m.sh`；本次未触碰这些文件，合并无冲突。若后续将该会话的 COPY FREEZE 用于 trail 装载，需重新跑 §4 与 §5 的造数/索引基线。

---

## 10. 证据目录索引

`docs/flink/evidence/20261227-opt2-200m-trail-perf/run/`

| 文件/目录 | 内容 |
|---|---|
| `scripts/` | 13 个复现脚本快照（含 `90`~`95c` 全部新增脚本） |
| `logs/generate-200m-trail-simulator.log` | 2 亿造数日志 + `/usr/bin/time -v` 资源数据 |
| `logs/trail-gen-ab.csv`、`logs/gen-ab*.log` | 造数 A/B 原始输出 |
| `logs/postload-indexes.log` | 5 棵 btree 构建耗时 + 首次 GIN OOM 现场 |
| `logs/oom-gin-incident.log` | 两次 PG OOM kill 的 docker 日志片段 |
| `logs/postload-trgm-vacuum.log` | GIN 成功构建 + ANALYZE + VACUUM 耗时 |
| `logs/tuning-indexes*.log` | 调优索引与覆盖/组合索引构建耗时 |
| `logs/row-counts.txt`、`table-sizes.txt`、`index-sizes*.log`、`db-size-after.txt`、`disk-after.txt` | 行数、分区体积、索引体积、磁盘占用 |
| `perf-trail-200m-baseline.json` / `-after.json` / `-final.json` | API/Backend 基准与 EXPLAIN 三阶段结果 |
| `logs/perf-trail-200m-*-console.log` | 三阶段控制台输出 |
| `frontend-trail-after.json`、`frontend-trail-realtime.json`、`screenshots/` | 前端实测 JSON + 13 张截图 |
| `realtime-chain.json`、`logs/realtime-*.log`、`logs/realtime-produce-metrics.csv` | 实时链路端到端证据 |
| `discover-trail-cache.json` | 2 亿表采样值、时间范围与站点/车型常量 |
