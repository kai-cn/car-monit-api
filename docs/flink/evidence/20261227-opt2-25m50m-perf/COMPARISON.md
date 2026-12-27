# opt2 25M 优化前/后 与 50M 优化后 实测对比

> 生成脚本：`deploy/repro/82_compare_25m50m.py`；原始 JSON 见各档目录。

## 1. 数据规模与造数

| 档位 | 行数（snapshot / fee / fee_ext / trail） | 造数耗时 | 吞吐 |
|---|---|---|---|
| 25M（基线/优化后共用） | 25,000,000 × 4 | 662.1s | 151,035 行/s |
| 50M（优化后） | 50,000,000 × 4 | 1861.0s | 107,467 行/s |

50M 库总大小约 **93 GB**（snapshot 20GB / fee 13GB / fee_ext 27GB / trail 其余），磁盘余量是 50M 档的主要约束。

## 2. API 列表（冷启动 / 热态中位，秒）

| 用例 | 25M 优化前 冷 | 25M 优化后 冷 | 25M 变化 | 50M 优化后 冷 | 25M 前 热 | 25M 后 热 | 50M 后 热 |
|---|---:|---:|---|---:|---:|---:|---:|
| snapshot_time_90d | 11.041 | 10.362 | 1.1× 快 | 14.39 | 1.086 | 1.842 | 3.17 |
| snapshot_time_30d | - | - | - | - | 0.529 | 0.606 | 1.201 |
| snapshot_time_7d | - | - | - | - | 0.168 | 0.167 | 0.27 |
| snapshot_time_1d | - | - | - | - | 0.054 | 0.041 | 0.072 |
| snapshot_plate_90d | 0.051 | 0.053 | 1.0× 慢 | 0.048 | 0.016 | 0.012 | 0.017 |
| snapshot_plate_1d | - | - | - | - | 0.014 | 0.01 | 0.012 |
| snapshot_plate2_90d | - | - | - | - | 0.018 | 0.013 | 0.017 |
| snapshot_typ_gantry_section_90d | 25.844 | 0.107 | 241.5× 快 | 0.166 | 0.061 | 0.024 | 0.04 |
| snapshot_typ_gantry_section_1d | - | - | - | - | 0.018 | 0.014 | 0.018 |
| snapshot_hot_gantry_90d | - | - | - | - | 0.027 | 0.021 | 0.028 |
| snapshot_gantry_plate_90d | - | - | - | - | 0.016 | 0.015 | 0.016 |
| snapshot_gantry_platecolor_cartype_90d | - | - | - | - | 0.06 | 0.032 | 0.034 |
| fee_time_90d | 9.937 | 10.232 | 1.0× 慢 | 15.371 | 1.649 | 1.565 | 4.728 |
| fee_time_7d | - | - | - | - | 0.17 | 0.173 | 0.297 |
| fee_time_1d | - | - | - | - | 0.053 | 0.047 | 0.073 |
| fee_plate_90d | 0.059 | 0.048 | 1.2× 快 | 0.057 | 0.027 | 0.015 | 0.019 |
| fee_plate_1d | - | - | - | - | 0.009 | 0.006 | 0.006 |
| fee_typ_gantry_section_90d | 0.088 | 0.109 | 1.2× 慢 | 0.162 | 0.031 | 0.02 | 0.031 |
| fee_typ_gantry_section_1d | - | - | - | - | 0.026 | 0.014 | 0.038 |
| fee_hot_gantry_90d | - | - | - | - | 0.032 | 0.026 | 0.031 |
| fee_gantry_plate_90d | - | - | - | - | 0.026 | 0.015 | 0.016 |
| fee_gantry_platecolor_tradetype_90d | - | - | - | - | 12.768 | 0.139 | 0.249 |
| fitting_time_1d | - | - | - | - | 0.041 | 0.058 | 0.07 |
| fitting_time_7d | 0.975 | 1.056 | 1.1× 慢 | 1.847 | 0.117 | 0.114 | 0.333 |
| fitting_envehicleid_like_90d | 0.126 | 0.112 | 1.1× 快 | 0.138 | 0.026 | 0.022 | 0.022 |
| fitting_envehicleid_like_7d | - | - | - | - | 0.025 | 0.023 | 0.021 |
| fitting_entoll_time_7d | - | - | - | - | - | - | - |
| trackByCarNo_plate_1d | - | - | - | - | 0.068 | 0.098 | 0.138 |
| trackByCarNo_plate_7d | - | - | - | - | 0.21 | 0.19 | 0.196 |
| trackByCarNo_plate_90d | 0.447 | 0.551 | 1.2× 慢 | 0.635 | 0.182 | 0.176 | 0.173 |
| trackByCarNo_hot_plate_90d | - | - | - | - | 0.19 | 0.192 | 0.199 |
| fitting_detail_by_cid | - | - | - | - | 0.012 | 0.006 | 0.007 |

> 25M 优化前 `snapshot_typ_gantry_section_90d` 冷态 25.844s → 优化后 0.107s（50M 下 0.166s）；`fee_gantry_platecolor_tradetype_90d` 25M 优化前热态 12.768s → 优化后 0.139s（50M 下 0.249s）。说明：50M 档由 66 脚本重新发现典型门架（G006036032003210010，90d 82,611 行），25M 档为 G006036032000520010（90d 47,042 行），行数翻倍下耗时仍为毫秒级。

## 3. API 导出（1 万行 JSON，秒）

| 用例 | 25M 优化前 | 25M 优化后 | 50M 优化后 | 说明 |
|---|---:|---:|---:|---|
| snapshot_export_typ_gantry_90d | 12.437 | 12.209 | 12.407 |  |
| snapshot_export_typ_gantry_1d | 0.629 | 0.605 | 1.116 |  |
| snapshot_export_plate_90d | 0.058 | 0.064 | 0.104 |  |
| snapshot_export_hot_gantry_90d_cap | 3.638 | 3.587 | 12.079 |  |
| snapshot_export_time_90d_cap | 2.753 | 2.807 | 3.787 |  |
| snapshot_export_time_90d_req50k_cap | 7.103 | 8.673 | 7.005 |  |
| fee_export_typ_gantry_90d | 30.015 | 30.013 | 12.194 | 25M 优化前 HTTP 500 超时；25M 优化后 HTTP 500 超时 |
| fee_export_typ_gantry_1d | 0.041 | 0.036 | 1.128 |  |
| fee_export_plate_90d | 0.072 | 0.057 | 0.103 |  |
| fee_export_hot_gantry_90d_cap | 5.271 | 4.88 | 11.67 |  |
| fee_export_time_90d_cap | 2.972 | 2.914 | 3.976 |  |

> `fee_export_typ_gantry_90d` 25M 阶段优化前/后均 30s 语句超时（HTTP 500）；本轮在 50M 上通过**路段条件下推**修复后为 HTTP 200 / 12.19s（冷态 1 万行随机回表），同接口热态 0.44s，前端导出由 504 变为 15.0s 成功下载 10000 行。

## 4. Backend 列表 / 导出（秒）

| 用例 | 类型 | 25M 优化前 | 25M 优化后 | 50M 优化后 |
|---|---|---:|---:|---:|
| backend_snapshot_list_plate_90d | 列表 | 0.02 | 0.012 | 0.018 |
| backend_snapshot_list_typ_gantry_90d | 列表 | 0.008 | 0.01 | 0.008 |
| backend_snapshot_list_time_7d | 列表 | 0.13 | 0.184 | 0.2 |
| backend_fee_list_plate_90d | 列表 | 0.011 | 0.011 | 0.011 |
| backend_fee_list_typ_gantry_90d | 列表 | 0.011 | 0.011 | 0.008 |
| backend_fee_list_time_7d | 列表 | 0.134 | 0.185 | 0.195 |
| backend_trail_plate_1d | 列表 | 0.073 | 0.066 | 0.086 |
| backend_trail_plate_7d | 列表 | 0.252 | 0.204 | 0.191 |
| backend_trail_plate_90d | 列表 | 0.179 | 0.196 | 0.18 |
| backend_trail_plate_no_time | 列表 | 0.02 | 0.02 | 0.015 |
| backend_trail_hot_plate_90d | 列表 | 0.182 | 0.173 | 0.182 |
| backend_snapshot_export_typ_gantry_90d | 导出 | 4.713 | 1.371 | 4.154 |
| backend_snapshot_export_typ_gantry_1d | 导出 | 0.215 | 0.088 | 0.268 |
| backend_snapshot_export_hot_gantry_90d_cap | 导出 | 1.295 | 1.105 | 1.293 |
| backend_snapshot_export_time_90d_cap | 导出 | 1.386 | 1.055 | 1.412 |
| backend_fee_export_typ_gantry_90d | 导出 | 20.443 | 25.623 | 2.09 |
| backend_fee_export_typ_gantry_1d | 导出 | 0.156 | 0.145 | 0.26 |
| backend_fee_export_hot_gantry_90d_cap | 导出 | 2.279 | 2.052 | 1.925 |
| backend_fee_export_time_90d_cap | 导出 | 1.959 | 2.031 | 2.13 |

## 5. 前端 UI（Playwright，50M）

| 用例 | 25M 基线 | 50M 优化后 | 备注 |
|---|---:|---:|---|
| snapshot_plate_90d | 0.325 | 0.193 | |
| snapshot_time_7d | 0.696 | 1.427 | |
| snapshot_gantry_section_90d | 3.186 | 0.141 | |
| snapshot_export_ui_gantry_90d | 4.99（成功下载） | 15.955（成功下载） | |
| fee_plate_90d | 0.29 | 0.178 | |
| fee_time_7d | 0.891 | 1.165 | |
| fee_gantry_section_90d | 0.148 | 0.216 | |
| fee_export_ui_gantry_90d | 31.079（失败 HTTP 504） | 15.032（成功下载） | |
| routeinfo_plate_90d | 3.328 | 0.322 | |
| routeinfo_plate_7d | 2.533 | 0.235 | |

前端 50M 优化后：网络 4xx/5xx = 0，控制台错误 = 0；25M 基线为 4xx/5xx = 1、控制台错误 = 1（均为 fee 90d 导出 504）。

## 6. 轨迹短片段车牌模糊（LIKE '%xxx%', pg_trgm）

| 用例 | 25M 优化前 | 25M 优化后 | 50M 优化后 |
|---|---:|---:|---:|
| fitting_envehicleid_suffix3_7d | HTTP 500 超时 38.987 | 0.057 | 1.525 |
| fitting_envehicleid_suffix3_90d | 29.713 | 2.009 | 3.182 |

> 25M 优化前 7d 短片段直接 38.99s 超时 500、90d 29.71s；建立 trgm GIN 后 50M 下 7d 1.53s / 90d 3.18s，全部 200。

## 7. SQL 层 A/B 与并行验证

| 实验 | 结果 | 结论 |
|---|---|---|
| 子查询 vs JOIN opt2_code_map（25M） | snapshot 0.076s vs 0.152s；fee 0.028s vs 0.030s | JOIN 改写更慢，不采用 |
| 子查询 vs JOIN opt2_code_map（50M，冷后热） | snapshot 0.205s vs 0.208s；fee 0.026s vs 0.030s | 持平，保留子查询 |
| fee 路段条件下推（50M，完整导出 SQL） | 原写法 277.0s（Sort 24k 行 + 82k 缓冲读）→ 下推 0.097s（Limit 早停） | 采用 |
| 并行查询 90d count（50M） | max_parallel_workers_per_gather=0: 17.14s；=2: 14.89s | 仅 13% 收益，不采用 |

## 8. 索引与体积（50M）

| 对象 | 大小 |
|---|---|
| `ix_opt2_flow_fee_gantry_time`（(gantry_id, transtime) INCLUDE 5 列） | 2365 MB |
| `ix_opt2_flow_gantry_gantry_time`（(gantry_id, snapshottime) INCLUDE section_id,plate_color,car_type） | 1934 MB |
| `ix_opt2_flow_fee_plate_time` | 1932 MB |
| `ix_opt2_flow_gantry_plate_time` | 1929 MB |
| `uq_opt2_flow_gantry_datauuid` | 1504 MB |
| `ix_opt2_trail_fitting_plate_trgm`（各月分区 GIN） | 随分区下发 |

