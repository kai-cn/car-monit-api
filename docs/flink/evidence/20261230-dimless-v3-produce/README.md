# 20261230 去 dim 直连 ODS + 轨迹 v3 · produce 链路实测证据（进行中）

- 交接文档：`docs/flink/75-任务现状与交接-20261230-去dim直连ODS与v3实测进度.md`
- `logs/import_carmonit.log`：backend 29 号 MySQL dump → PG `carmonit` 导入日志（69 表 43,844 行）
- `logs/init_jl29.log`：api legacy 29 → opt2 → 去除 dim 表 → 轨迹 v3（05~09）迁移日志
- `logs/db_state.txt`：沙箱中断时的数据库快照（各表行数、outbox 状态）
- `logs/produce_10k_summary.txt`、`logs/produce_10k_metrics.csv`：1 万轨迹 produce 运行参数、结束统计与每秒指标
- `logs/checkpoint_limit_error.txt`：checkpoint 状态超 5MB 内存上限的原始报错（已通过 filesystem checkpoint storage 修复）
- `logs/search_sync_errors.txt`：SearchSyncJob 在 Kafka 重启期间的 failover 报错（ES 同步待重跑）
