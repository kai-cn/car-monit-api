# 2 亿 opt2 `trail_fitting` 分区 COPY FREEZE 与并行索引实测证据

对应文档：`docs/flink/60-2亿trail_fitting分区FREEZE与并行索引全量实测-20261228.md`
基线对照：`docs/flink/59-2亿trail_fitting造数索引与查询实时轨迹性能实测-20261227.md`（证据见 `../20261227-opt2-200m-trail-perf/`）

```
run/
├── scripts/                               # 16 个复现脚本 + 5 个改动 Java 源文件快照
│   ├── 00_start_containers.sh / 01_rebuild_db.sh / 10_start_services.sh
│   ├── 90_rebuild_optimized_200m_trail.sh / 92_trail_200m_bench.py / 93_trail_front_200m.py
│   ├── 94_realtime_trail_e2e.sh / 94a_realtime_chain.py
│   ├── 96_trail_ab_prep.sh / 96a_trail_load_ab.sh / 96b_trail_index_ab.sh
│   ├── 97_trail_parallel_indexes.py / 98_trail_freeze_200m.sh
│   └── java/                              # BulkDataGenerator / SimulatorCli / TrailPointBinaryCodec / Hashing / Test
├── logs/
│   ├── load-ab/summary.csv + *.log        # 20M 装载 A/B（父表 COPY vs leaf COPY FREEZE）
│   ├── index-ab/summary.csv + *.log       # 20M 索引 A/B（父表串行 vs 逐分区并发 + ATTACH）
│   ├── generate-200m-freeze.log           # 2 亿行 leaf COPY FREEZE 装载 + /usr/bin/time -v
│   ├── load-elapsed.txt / load-wal.txt / total-elapsed.txt / total-wal.txt
│   ├── prepare-main.log / analyze.log / summary.txt / disk-before.txt / disk-after.txt
│   ├── idx-*.log                          # 9 组索引构建与 PK/UNIQUE 约束挂载
│   ├── perf-trail-200m.log / perf-v2-console.log
│   ├── realtime-chain.log / realtime-flink-job.log / realtime-produce.log
│   ├── realtime-produce-metrics.csv / realtime-pg-new-rows.txt / realtime-redis-live-count.txt
│   └── services/*.pid / services/*_run.log
├── indexes/
│   ├── *.json + *-*.log                   # 9 组正式索引逐分区耗时与 ATTACH
│   └── ab/*.json + *-*.log                # 20M 索引 A/B 明细
├── perf-trail-200m.json                   # API/Backend 基准 + PG EXPLAIN
├── discover-trail-cache.json              # 采样车牌/cid/收费站等常量
├── frontend-trail-v2.json                 # /car/routeinfo、/index、/bigScreen
├── frontend-trail-v2-realtime.json        # 实时链路打通后的首页/大屏
├── realtime-chain.json                    # Kafka→Flink→Redis→API→Backend→前端
└── screenshots/                           # 13 张 Playwright 实机截图
```

核心结论：

- 装载：**200,000,000 行 / 952.6 s / 209,958 行/s / WAL 0.17 MB**（59 号 1620.6 s / 123,414 行/s，1.70×）
- 索引：基础 6 索引 1514.06 s（59 号 2989.95 s，1.98×），GIN 382.57 s（59 号 1260.96 s，3.30×，无 OOM），免全量 VACUUM
- 总耗时（装载+索引+ANALYZE）：**3386 s（56.4 min）**，对比 59 号约 5336 s（88.9 min）提速 1.58×
- 查询/前端/实时链路与 59 号 FINAL 同构复测，无性能回退，前端 4xx/5xx 与控制台错误均为 0

复现总入口：`run/scripts/98_trail_freeze_200m.sh`（会清空主库 `jl_data01.zdata_trail_fitting`，仅用于可重跑基准环境）；A/B 实验在独立库 `traffic_ab`，由 `96_trail_ab_prep.sh` 准备。
