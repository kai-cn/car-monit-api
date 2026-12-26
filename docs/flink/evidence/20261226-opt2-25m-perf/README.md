# 证据目录：2500 万 opt2 模拟器真实造数与查询/导出实测（2026-12-26）

配套报告：[../../54-千万级opt2性能实测-查询与导出-20261226.md](../../54-千万级opt2性能实测-查询与导出-20261226.md)（千万级前轮）与 **[../../55-flink模拟器opt2与扩展表支持及2500万实测-20261226.md](../../55-flink模拟器opt2与扩展表支持及2500万实测-20261226.md)**（本轮正式报告）。

## 1. 数据规模（SQL `count(*)` 实测）

- `ods_rt_szdn_snapshot_flow_addcode`：**25,000,000**
- `ods_lwzxsfsj_fee_records_01`：**25,000,000**
- `ods_lwzxsfsj_fee_records_01_ext`：**25,000,000**（与 fee 同 `big_id` 1:1，抽样 950/950 命中）
- `zdata_trail_fitting`：**25,000,000**（93 个日分区 + default，default 0 行）
- 造数合计 **1 亿行**，写入耗时 **1,039.5s**，吞吐 **96,203 行/s**。

## 2. 顶层结果文件

| 文件 | 内容 |
|---|---|
| `perf-results.json` | 66 基线全部结果（`data_counts` / `samples` / `api_list` / `api_exports` / `backend_exports` / `backend_lists` / `explain`），以及后续追加的 `trail_fix_after`（修复后轨迹复测）与 `backend_lists_ps10`（干净 `pageSize=10` 后端列表） |
| `discover-cache.json` | 行数、时间范围、`fee_ext` 1:1 抽样结果、自动发现样本缓存（避免每次重跑 4.5 分钟画像） |
| `perf-trail-fix.json` | `trail_fix_after` 的独立备份（69 已测项解析 + 71 补测 + 90d LIKE 纯 EXPLAIN） |
| `frontend-perf.json` | **第 2 轮干净** Playwright 浏览器结果（车牌查询 0.198s / 0.278s 成功、轨迹 7d 0.261s 成功、无 4xx/5xx/console error） |
| `frontend-perf-first-run.json` | **第 1 轮** Playwright 浏览器结果（含门架+路段 90d 2.45s 成功、UI 导出 1 万行 2.81s 成功、轨迹 90d 4.325s total=131 成功；前两项车牌/7d 有熔断冷却/超时记录） |
| `explain-detail-after.json` | 修复后 `cid` 详情查询 `EXPLAIN (ANALYZE, BUFFERS)` 计划文本 |
| `explain-count-standalone.json` | 空闲 PG 单发 snapshot / fee 7d `count(0)` 计划耗时与三表 `relallvisible` 指标 |

## 3. 子目录与日志

- `scripts/`：复现脚本副本（`65_opt2_25m_postload.sql`、`66_perf_25m_bench.py`、`67_frontend_25m.py`、`68_repro_25m.sh`、`69_trail_fix_rebench.py`、`70_backend_lists_10.py`、`71_trail_remaining.py`、`10_start_services.sh`）与源码完整 diff `changes.patch`。
- `exports/`：
  - `front-snapshot-gantry-90d.xlsx`：浏览器界面导出（第 1 轮热缓存，2.81s），**10,000 行**，403,207 字节；
  - `backend-snapshotflow-typ-gantry-1d.xlsx`：Backend 导出 502 行；
  - `backend-feerecords-typ-gantry-1d.xlsx`：Backend 导出 538 行。
- `screenshots/`：浏览器实测截图（`snapshot-plate-90d.png`、`fee-plate-90d.png`、`routeinfo-plate-7d.png`、`routeinfo-plate-90d.png`、`snapshot-gantry-90d-export-dialog.png` 等）。
- `logs/`：
  - `generate-25m-simulator.log`：模拟器 1 亿行造数完整日志与吞吐汇总；
  - `postload-indexes.log`、`analyze.log`：索引重建与统计信息刷新日志；
  - `perf-bench-stdout.log`、`perf-bench.log`：66 基线标准输出与汇总日志（前两次早期失败运行的旧日志见 `logs/` 内历史文件）；
  - `69-trail-fix.log`、`71-trail-remaining.log`：Mapper 修复后复测原始日志（含 90d LIKE 600.071s 超时行）；
  - `70-backend-lists-clean.log`（干净版）与 `70-backend-lists-circuit-storm.log`（首版熔断风暴记录）；
  - `pre-67-warmup.log`：干净 67 前的孤儿查询清理、熔断器探测与 API 预热耗时记录；
  - `frontend-perf-stdout.log`（第 2 轮）与 `67-frontend-first-run.log`（第 1 轮）。

## 4. 阅读 `perf-results.json` 的几个口径提醒

1. `api_list` 中 `fitting_detail_by_cid` 的 `rows: 0` 是脚本按 `body.rows` 取值而详情返回 `body.data` 所致，其耗时 139.8~142.5s 为真实的修复前全表扫描耗时；修复后 `trail_fix_after` 已验证 `data.cid` 精确匹配且热态 11ms。
2. `api_list` 中 `fitting_envehicleid_like_*` 在 `66` 运行时的 HTTP 500 为修复前真实缺陷（`concat` 参数类型推断失败），修复后的表现见 `trail_fix_after`。
3. `backend_lists`（不带 `_ps10`）是脚本继承 `pageSize=10000` 导致校验 `400` 的原始记录，请使用干净复测的 `backend_lists_ps10`（其中宽 7d 与未预热门架因后端 5s 读超时返回 `code=503` 均如实保留在 `all_runs`）。
4. 所有后端返回 `HTTP 200` 但 `code=503/500` 的响应均已在 `code` 字段单独记录，不要仅凭 `http: 200` 判断成功。
