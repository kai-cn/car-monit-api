# 去 dim 直连 ODS 三菜单 50M 查询性能对比

- A 组（当前 opt3 索引）：`A_opt3_idx` 行数 `{'snapshot': 50000000, 'fee': 50000000, 'fee_ext': 50000000, 'trail': 50000000}`
- B 组（doc 57 覆盖索引+trgm）：`B_doc57_idx`
- 环境差异：本轮沙箱为 4 vCPU cgroup / 8GiB cgroup / PG `shared_buffers=1536MB`；doc 57 基线为 5 vCPU / `shared_buffers=3GB`。

| 用例 | A 冷(s) | B 冷(s) | doc57 冷(s) | A 热中位(s) | B 热中位(s) | doc57 热(s) |
|---|---:|---:|---:|---:|---:|---:|
| `snapshot_time_90d` | 37.702 | 5.854 | 14.39 | — | 5.015 | 3.17 |
| `snapshot_plate_90d` | 0.204 | 0.058 | 0.048 | 0.026 | 0.02 | 0.017 |
| `snapshot_typ_gantry_section_90d` | 17.357 | 0.127 | 0.166 | 18.624 | 0.072 | 0.04 |
| `snapshot_gantry_platecolor_cartype_90d` | — | — | — | 18.405 | 0.045 | — |
| `fee_time_90d` | 30.013 | 30.013 | 15.371 | — | — | 4.728 |
| `fee_plate_90d` | 0.514 | 0.46 | 0.057 | 0.022 | 0.023 | 0.019 |
| `fee_typ_gantry_section_90d` | 0.017 | 0.016 | 0.162 | — | — | 0.031 |
| `fee_gantry_platecolor_tradetype_90d` | — | — | — | — | — | 0.249 |
| `trackByCarNo_plate_90d` | 0.944 | 0.835 | 0.635 | 0.303 | 0.268 | 0.173 |
| `trackByCarNo_plate_7d` | — | — | — | 0.243 | 0.211 | — |
| `fitting_time_7d` | 0.686 | 0.609 | 1.847 | 0.488 | 0.404 | 0.333 |
| `fitting_envehicleid_like_90d` | 0.072 | 0.051 | 0.138 | 0.031 | 0.015 | 0.022 |
| `fitting_envehicleid_like_7d` | — | — | — | 0.03 | 0.017 | 0.02 |
| `fitting_envehicleid_likefrag_90d` | 46.297 | 0.303 | — | — | 0.018 | — |
| `fitting_envehicleid_likefrag_7d` | — | — | — | — | 0.013 | — |
