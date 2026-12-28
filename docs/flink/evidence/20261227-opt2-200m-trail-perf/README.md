# 2 亿 opt2 `trail_fitting` 造数 / 索引 / 查询 / 实时轨迹实测证据

对应文档：`docs/flink/59-2亿trail_fitting造数索引与查询实时轨迹性能实测-20261227.md`

```
run/
├── scripts/                               # 13 个复现脚本快照（90~95c 等）
├── logs/
│   ├── generate-200m-trail-simulator.log  # 2 亿行造数 + /usr/bin/time -v
│   ├── trail-gen-ab.csv / gen-ab*.log     # 造数吞吐 A/B 原始输出
│   ├── postload-indexes.log               # 5 棵 btree 耗时 + 首次 GIN OOM
│   ├── oom-gin-incident.log               # 两次 PG OOM kill 日志片段
│   ├── postload-trgm-vacuum.log           # GIN 成功 + ANALYZE + VACUUM
│   ├── tuning-indexes*.log                # 调优索引构建耗时
│   ├── row-counts.txt / table-sizes.txt / index-sizes*.log / db-size-after.txt / disk-after.txt
│   ├── perf-trail-200m-*-console.log      # 三阶段基准控制台输出
│   └── realtime-*.log / realtime-produce-metrics.csv
├── perf-trail-200m-baseline.json          # 基础索引基线
├── perf-trail-200m-after.json             # + 3 索引 + 字典索引
├── perf-trail-200m-final.json             # + 覆盖索引 + 入口/出口组合索引
├── frontend-trail-after.json              # /car/routeinfo、/index、/bigScreen
├── frontend-trail-realtime.json           # 实时链路打通后的首页/大屏
├── realtime-chain.json                    # Kafka→Flink→Redis→API→Backend→前端
├── discover-trail-cache.json              # 采样数据与查询常量
└── screenshots/                           # 13 张 Playwright 实机截图
```

复现总入口见 `run/scripts/90_rebuild_optimized_200m_trail.sh` 与 `run/scripts/92_trail_200m_bench.py`；
注意：造数脚本会清空 `jl_data01.zdata_trail_fitting`，仅用于独立压测环境。
