# 67/68 号设计落地验收结果（2026-12-28）

## 1. 造数（jl_identity，1 万轨迹 + 8 张流水表）

| 表 | 行数 |
|---|---|
| zdata_trail_fitting | 10,000 |
| ods_lwzxsfsj_fee_records_01（+ext） | 100,000 |
| ods_rt_szdn_snapshot_flow_addcode | 120,000 |
| ods_rt_szdn_snapshot_flow_provcapture_addcode（+ext） | 60,000 |
| ods_rt_szdn_snapshot_flow_stationcapture_addcode | 20,000 |
| ods_lwzxsfsj_fee_station_enter_01（+ext） | 15,000 |
| ods_lwzxsfsj_fee_station_exit_01（+ext） | 15,000 |
| ods_szdn_province_border_vehicle_weight_newstructure | 5,000 |
| ods_cxzt_fwqclls | 3,000 |

耗时 5.9s（**单线程**，90.6k 行/s），见 `logs/02_generate_10k.log`。

> 线程数固定为 1：单线程下连续 4 次运行轨迹 cid 校验和一致（`57c197229552ab33723eee5fad53b3a5` / 123,377 点），
> 证据可逐字节复现；多线程运行时观测到 122,973 / 123,060 两种轨迹点数（差异未定位，见 68 号 §6）。

## 2. 标识契约（`results/03_identity_matrix.txt`）

| 指标 | 结果 |
|---|---|
| 轨迹点数 / 去重后 | 123,377 / 123,377（重复 0） |
| FeeStationEnter 命中 cid | 9,774 / 9,774 = **100.00%** |
| FeeStationExit 命中 cid | 9,752 / 9,752 = **100.00%** |
| GantryCapture 命中 datauuid | 61,973 / 61,973 = **100.00%** |
| ProvCapture 命中 datauuid | 41,050 / 41,050 = **100.00%** |
| ServiceAreaCapture 命中 datauuid | 828 / 828 = **100.00%** |
| 跨表命中（pointUuid 命中别的表业务键） | 0 |
| guid 命中（设备侧辅键，契约要求 0） | 0 |
| cid = md5(plateKey \| 最早点 sourceKey) | 10,000 / 10,000 = **100%** |
| version_no 基线 | 10,000 行全为 1 |

> 说明：批量造数的轨迹点只取 5 类（入口/出口/门架抓拍/省界抓拍/服务区），
> FeeRecord / StationCapture / BorderWeighing 三类由事件流产生、不参与轨迹点；
> 其 codec v3 态位（0/2/4）由 Sink 实库测试与 SQL 解码函数覆盖。

## 3. 造数质量（`results/quality_compare.md`）

`jl_identity` 与 `jl_data01` legacy 原表逐列非空率对照：**缺陷列 0**
（判定口径：legacy 有值而造数全空）。

## 4. 版本管理（`logs/05_sink_version_live_it.log`）

`TrailFittingJdbcSinkLiveIT`（`-Dpg.live=true`，真实 PG）2/2 通过：

1. v3 写入：19 列 + `version_no=1` + `updated_at`；SQL `opt2_trailpoints_json` 可解出 2 点；
2. **重放**（同 cid 点集完全一致）：判 REPLAY，不删不插、`version_no` 仍为 1、不产 patch；
3. **补点**（点集为超集）：`version_no` 1→2、`zdata_trail_fitting_patch` 新增
   `reason=LATE_POINT / removed=0 / added=1`（`added_points` 仅含新增点）、
   `zdata_trail_cid_anchor` 落锚点行、当前态仍只有 1 行。

## 5. 三端实机

服务：api :9902 / backend :9989 / front :8080（`deploy/repro/10_start_services.sh` 同款环境变量）。

| 端 | 结果 | 证据 |
|---|---|---|
| API 四项（门架牌识/门架收费/历史轨迹/实时轨迹回落 + 新增 `/trail/point/{pointUuid}`） | 7/7 PASS | `results/06_real_checks.json`、`logs/06_api_real_checks.log` |
| Backend 全量（9 表 list/detail、轨迹 listByCarId、导出 Excel、金额分） | 38/38 PASS | `results/backend/backend-verify.json`、`logs/06_backend_verify.log` |
| Frontend（Playwright 登录/门架交易/门架牌识/收费流水/出口流水/详情金额标签/代理详情） | 15/15 PASS | `results/frontend/frontend-verify.json`、`logs/06_frontend_verify.log` |

说明：

- 轨迹点回查接口实测：`GET /trail/point/{cid}?stateType=FeeRecord` 命中 legacy 收费流水并回填
  `devCode`（门架编码），证明收费三表回查分支已从注释状态恢复且按 `cid` 命中。
- 首页实时轨迹走 Redis `trail:live:*`；本轮未起 Flink 实时作业，键为空，接口回落 PG 历史并返回 200。
- 实机数据为 `jl_data01` 存量（682 条轨迹 / 936 条门架牌识 / 369 条门架收费），
  仅用于验证链路可用性；标识契约与版本管理由 `jl_identity` 1 万轨迹与 Sink 实库测试覆盖。
