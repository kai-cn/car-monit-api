# 2026-12-16 流水表与轨迹聚合表优化证据（32 号文档）

脚本：`car-monit-lakehouse/scripts/pg18-flow-opt.py`
汇总：`car-monit-lakehouse/scripts/pg18-flow-opt-report.py`

| 项 | 取值 |
|---|---|
| 表 | 11 张：门架 / 省界 / 收费站抓拍，收费 / 入口 / 出口流水，省界称重，服务区，轨迹聚合，ES Outbox，原始归档 |
| 行数 | 每张表 25,000,000 行，铺满 30 天 |
| 模式 | `legacy`（现网 DDL + `03-indexes.sql`）/ `opt`（31 号方案） |
| 数据库 | PostgreSQL 18.7 + Citus 14.2，`shared_buffers=4GB`、`maintenance_work_mem=1GB`、`work_mem=32MB`、`max_wal_size=8GB`、`fsync=on`、`max_parallel_maintenance_workers=4` |

文件命名：`<阶段>-25000000-<表>-<模式>.<csv|log|txt>`，每表每模式 7 个文件，共 154 个。

- `gen-*.csv`：造数耗时、binary 文件字节数
- `prewarm-*.csv`：无索引预热灌数（不计入写入口径）
- `index-*.csv`：`CREATE INDEX` 刚结束时的逐索引字节（排序构建、页面紧凑）
- `bench-*.csv` / `bench-*.log`：带索引 `COPY` 的秒/行速/heap/idx/total/B 行/WAL；日志含版本、GUC、每步输出
- `queries-*.csv`：Q1 点查 / Q2 车牌+时间 / Q3 单日聚合 / Q4 最新 20 条，各 2 趟（冷/热）
- `explain-*.txt`：Q1/Q3 的 `EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)`

口径注意：

1. `bench` 的 `idx` 是 `TRUNCATE` 后逐行插入的索引体积（随机键会页分裂，比 `index-*.csv` 的构建体积大 30–50%）。
2. 轨迹表按 3–9 点/行（均值 6）造数；生产均值 21.9 点/行，按"每点字节"外推。
3. 本目录有两组重跑（覆盖了首轮文件，脚本已同步修正）：
   - `weight-legacy`：首轮点查 SQL 的 `"plateNo"`/`"checkTime"` 未加引号报错，整表重跑；
   - `trail-opt`：首轮 `BRIN(extime)` 导致 latest20 退化，改为 `btree(extime DESC, cid)` 后整表重跑。
   详见 `docs/flink/32-流水表与轨迹聚合表25M优化实测.md` §5.2、§7。
