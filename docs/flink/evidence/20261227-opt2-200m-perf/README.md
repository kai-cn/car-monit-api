# 20261227 opt2 2 亿 feerecords 实测证据

- 数据：`jl_data01.ods_lwzxsfsj_fee_records_01` 200,000,000 行 + `_ext` 200,000,000 行（1:1），90 天（2025-09-02 ~ 2025-12-01）。
- 环境：4 vCPU / 8GB cgroup / PG18.7 容器 `cmt-pg18:5433`（shared_buffers=3GB，并行索引 4 workers）。
- 正文报告：`docs/flink/58-2亿feerecords造数索引与性能实测-20261227.md`。

## 目录

```
run/
├── discover-cache.json            # 数据画像与样本（门架/路段/车牌/颜色/交易类型/车型/车种）
├── perf-fee-200m.json             # 84 全量基准结果（API 列表/导出、Backend、SQL EXPLAIN）
├── frontend-fee-baseline.json     # 85 前端 Playwright 结果
├── tuning-200m.json               # 86 PG 参数 A/B 结果
├── exports/                       # Backend/前端导出的 xlsx（1 万行）
├── screenshots/                   # 前端查询/导出截图
├── scripts/                       # 83/84/85/86 脚本快照
└── logs/
    ├── generate-200m-simulator.log   # 第一轮造数（14:57~16:22，提交 164.6M 后中断）
    ├── generate-200m-resume.log      # --resume=true 续跑（16:51~17:08，补 35.4M 对，66.5k 行/s）
    ├── postload-indexes.log          # 3 条二级索引并行重建 + ANALYZE（611s + 39s）
    ├── vacuum-analyze.log            # fee 224s / fee_ext 843s
    ├── perf-fee-200m.log             # 84 运行日志
    └── tuning-200m.log               # 86 运行日志
```

## 关键数字

| 项 | 值 |
|---|---:|
| 总行数 | 400,000,000（fee 2 亿 + ext 2 亿） |
| 表+索引体积 | 160GB（fee 52GB，fee_ext 108GB） |
| 造数吞吐 | 66.5k 行/s（续跑 35.4M 对 / 1063.8s，8 线程，3.05 核） |
| 索引重建 | 108s + 315s + 188s = 611s（并行 btree） |
| VACUUM | 224s + 843s |
| API 典型门架+路段 90d | 冷 0.074s / 热 0.054s |
| API 多条件 90d（修复后） | 0.063s（修复前 30.7s 超时） |
| API 纯时间 90d count | 11.0s（199,920,239 行） |
| API 导出 1 万行 | 2.63s；50k 行 5.91s |
| Backend 导出 1 万行 | 2.34s |
| 前端导出 1 万行 | 8.53s，4xx/5xx 0，console error 0 |
