# 20261226 opt2 千万级性能实测证据

复现环境：PG18（Docker `cmt-pg18`，5433，`/workspace/pgdata` 绑定挂载，`shared_buffers=1GB`、`work_mem=64MB`、关闭并行 gather）+
API `:9902` + Backend `:9989` + Front `:8080`；数据时间范围 `2025-09-01 ~ 2025-11-30`（90 天）。

## 1. 数据规模（`data-profile.json`）

| 表 | 行数 | 生成耗时 |
|---|---:|---:|
| `jl_data01.ods_rt_szdn_snapshot_flow_addcode` | 10,000,936（新增 1000 万） | 266.5s |
| `jl_data01.ods_lwzxsfsj_fee_records_01` | 10,001,016（新增 1000 万） | 175.2s |
| `jl_data01.ods_lwzxsfsj_fee_records_01_ext` | 10,001,016（1:1 扩展，新增 1000 万） | 317.8s |
| `jl_data01.zdata_trail_fitting` | 1,000,682（新增 100 万） | 43.0s |

> trail 原计划 1000 万，因按日分区（`zdata_trail_fitting_pYYYYMMDD`）+ `trailpoints_bin` 二进制写入过慢，实测 100 万耗时 43s，主动降为 100 万并在交接文档中如实说明。
> 生成脚本：`scripts/60_generate_10m_opt2.py`（独立 big_id 段 700/710/720 开头，10 万车辆池）。

样例条件（`data-profile.json.sample`）：
- 车牌 `浙A00005`：snapshot 100 行 / fee 100 行 / trail 10 行（90 天）
- 门架 `G003536007000110010`（赣皖界桃墅站-桃墅枢纽门架1）+ 路段 `200R500350695000`（景鹰）：snapshot 6,447 行 / fee 6,447 行

## 2. 索引与查询优化（`scripts/62_perf_indexes.sql`、`scripts/changes.patch`）

- 补充 btree 索引：`ix_opt2_flow_gantry_time_btree(snapshottime)`、`ix_opt2_flow_gantry_gantry_time(gantry_id, snapshottime)`、
  `ix_opt2_flow_gantry_section_time(section_id, snapshottime)`、`ix_opt2_flow_fee_gantry_time(gantry_id, transtime)`；
  另已有 `ix_opt2_flow_fee_time`、`ix_opt2_flow_fee_plate_time`、`ix_opt2_flow_gantry_plate_time`。
- `OdsLwzxsfsjFeeRecords01Mapper.xml`：`vehicleplate` 由 `LIKE '%x%'` 改为精确 `t.plate = #{vehicleplate}`（10M 下 LIKE 约 170s）。
- `00_start_containers.sh`：PG 数据目录迁至 `/workspace/pgdata`（避免 `/var/lib/docker` 9.8G 写满），并固定 `shared_buffers=1GB`、`max_parallel_workers_per_gather=0`
  （沙箱 PG18 并行 Index Only Scan 有 10M buffer hit 级退化：48s vs 单线程 3s）。

## 3. API 列表实测（`perf-results.json` → `api_list`，含 count + join + 10 行首页）

冷 = 重启 PG 容器（清空 shared_buffers，OS page cache 仍可能命中，属近似冷启动）；热 = 连续 3 次取中位数。

| 用例 | 条件 | total | 冷(s) | 热中位(s) |
|---|---|---:|---:|---:|
| snapshot_time_90d | 时间 90d | 10,000,900 | 7.583 | 1.008 |
| snapshot_time_1d | 时间 1d | 109,995 | - | 0.025 |
| snapshot_plate_90d | 车牌 `浙A00005` | 100 | 0.063* | 0.013 |
| snapshot_gantry_section_90d | 路段+门架 | 6,495 | 4.574* | 0.044 |
| snapshot_gantry_section_1d | 路段+门架+1d | 71 | - | 0.014 |
| snapshot_gantry_platecolor_cartype_90d | 路段+门架+车牌颜色+车型 | 212 | - | 0.036 |
| fee_time_90d | 时间 90d | 10,000,816 | 12.174* | 0.944 |
| fee_time_1d | 时间 1d | 110,090 | - | 0.032 |
| fee_plate_90d | 车牌 `浙A00005` | 100 | 0.035 | 0.023 |
| fee_gantry_section_90d | 路段+门架 | 6,447 | 18.495* | 0.081 |
| fee_gantry_section_1d | 路段+门架+1d | 69 | - | 0.019 |
| fee_gantry_vehicleclass_type_90d | 路段+门架+车型+车种 | 323 | - | 0.048 |

`*` 冷启动首次请求因 Druid 连接池持有已断开连接返回 500，脚本自动重试一次成功；详见 §7。

## 4. API `listToExport` 实测（`api_list` 之外的 `api_exports`）

| 用例 | 行数 | 耗时(s) | JSON 字节 |
|---|---:|---:|---:|
| snapshot 路段+门架 90d | 6,495 | 0.298 | 9,948,128 |
| snapshot 车牌 90d | 100 | 0.131 | 151,837 |
| snapshot 时间 90d（pageSize=10000） | 10,000 | 21.050 | 15,226,981 |
| fee 路段+门架 90d | 6,447 | 0.447 | 25,686,893 |
| fee 车牌 90d | 100 | 0.429 | 396,842 |
| fee 时间 90d（pageSize=10000） | 10,000 | 51.267 | 39,827,907 |

> 时间 90d 仅返回 10,000 行：`TrafficApiClient.LEGACY_EXPORT_LIMIT=10000` 封顶（DB 实际 1000 万行），且该路径带 PageHelper count，首次冷执行耗时高。

## 5. Backend 导出实测（`backend_exports`，登录后 `/base/*/export`）

| 用例 | HTTP | 耗时(s) | xlsx 字节 | xlsx 数据行 |
|---|---:|---:|---:|---:|
| 门架牌识 路段+门架 90d | 200 | 1.042 | 271,870 | 6,495 |
| 门架交易 路段+门架 90d | 200 | 2.129 | 569,103 | 6,447 |
| 门架牌识 时间 90d（封顶验证） | 200 | 3.097 | 456,703 | 10,000 |
| 门架交易 时间 90d（封顶验证） | 200 | 4.512 | 880,199 | 10,000 |

样本文件：`exports/backend-*.xlsx`；导出模板 9 列（牌识）/17 列（交易），金额为分口径。

## 6. Backend 列表 / 历史轨迹与前端浏览器实测

Backend 列表（3 次中位）：

| 用例 | 耗时(s) | total |
|---|---:|---:|
| 门架牌识 车牌 90d | 0.040 | 100 |
| 门架牌识 路段+门架 90d | 0.073 | 6,495 |
| 门架交易 车牌 90d | 0.043 | 100 |
| 门架交易 路段+门架 90d | 0.121 | 6,447 |
| 历史轨迹 车牌 90d | 0.204（首次 2.242） | 10 |
| 历史轨迹 车牌 2d | 0.071 | 2 |

前端 Playwright 实测（`frontend-perf.json`，真实浏览器 + `/dev-api` 代理）：

| 页面/用例 | 接口耗时(s) | total | 页面表现 |
|---|---:|---:|---|
| `/check/snapshotflow` 车牌 90d | 0.107 | 100 | 共 100 条 |
| `/check/snapshotflow` 路段+门架 90d | 0.126 | 6,447 | 共 6447 条 |
| `/check/feerecords` 车牌 90d | 0.089 | 100 | 共 100 条 |
| `/check/feerecords` 路段+门架 90d | 0.196 | 6,447 | 共 6447 条 |
| `/car/routeinfo` 车牌 90d | 0.301 | 10 | 10 个轨迹列表项 + 地图 canvas |
| 前端导出 门架牌识 路段+门架（10000 条） | 1.44 | - | 6,447 行 / 269,903 字节 |
| 前端导出 门架交易 路段+门架（10000 条） | 1.74 | - | 6,447 行 / 569,850 字节 |

- 无 4xx/5xx、无控制台错误；截图见 `screenshots/`，前端导出文件见 `exports/front-*.xlsx`。
- 前端导出上限：`exportBtn` 组件 `pageSize` 输入上限 10000，后端 `LEGACY_EXPORT_LIMIT=10000`，两侧一致。

## 7. 实测发现与注意事项

1. **Druid 连接池在 PG 重启后首个请求可能 500**：冷启动用例中 4 次出现首次请求 HTTP 500（`This connection has been closed`），重试后成功。生产建议开启 Druid `testWhileIdle` + `validationQuery=SELECT 1` 或 `keepAlive`，或对首请求做重试。
2. **Backend → API 读超时偏紧**：Backend 列表场景 API 读超时 5s；冷态 10M 门架查询需 18.5s，首次查询会触发 `code=TIMEOUT msg=api 读超时: feePage`（见 `logs/incident-backend-fee-list-timeout.log`）。
   同时前端 `/check/feerecords` 的 `getList()` 无 `.catch`，失败后 `loading=true` 不会复位，遮罩一直拦截页面。建议提高列表读超时或失败时复位 loading。
3. **时间 90d 宽条件依赖 count**：列表/导出的 `total` 来自 PageHelper count，10M 行下热态约 0.9~1.0s（fee/snapshot），冷态 7.6~12.2s；具体门架/车牌条件走索引后热态 13~81ms。
4. **EXPLAIN 等价简化 SQL**（`perf-results.json.explain`）：时间倒序首页走 `Index Scan Backward`（0.09~0.11ms），门架+路段走 `Bitmap Heap Scan`（snapshot 13.95ms / fee 19.17ms，Buffers shared hit 约 6.5k）。
5. **生成数据存在字段相关性**：`plate_color` 与 `car_type` 由同一序号派生，`platecolorcode=2 & cartypecode=10` 组合恒为 0（非查询缺陷）；实测改用 `cartypecode=12` 命中 212 行。
6. **前端路段下拉存在同名路段**：`G35景鹰` 有两个 sectionCode（`200R500350695000` / `...001`），UI 选中的是 `...001`（门架 `G003536007002120010` 万年互通-万年西站门架1，数据 6,447 行）；API 基准用例使用 `...000` + 桃墅门架（6,447/6,495 行）。两者均实测通过。

## 8. 目录清单

- `data-profile.json`：数据规模、样例条件
- `perf-results.json`：API 列表/导出、Backend 列表/导出、EXPLAIN 原始结果
- `frontend-perf.json`：前端浏览器实测结果
- `logs/`：数据生成、性能基准、前端实测、超时事件日志
- `scripts/`：生成/索引/基准/前端脚本与代码改动补丁
- `exports/`：Backend 与前端导出的 xlsx 样本
- `screenshots/`：前端查询与导出弹窗截图
