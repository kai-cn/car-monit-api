# 2026-12-17 流水表/轨迹表 opt2 优化证据（33 号文档）

脚本：`car-monit-lakehouse/scripts/pg18-flow-opt.py`（`--mode opt2`）
汇总：`car-monit-lakehouse/scripts/pg18-flow-opt2-report.py`
基线：`docs/flink/evidence/20261216-flow-opt/`（第十三轮 legacy/opt，同脚本、同造数）

| 项 | 取值 |
|---|---|
| 表 | 11 张：门架 / 省界 / 收费站抓拍，收费 / 入口 / 出口流水，省界称重，服务区，轨迹聚合，ES Outbox，原始归档 |
| 行数 | 每张表 25,000,000 行，铺满 30 天 |
| 模式 | `opt2`（第十四轮）；`enter` 另有同场 `legacy` / `opt` 三模式校准 |
| 数据库 | PostgreSQL 18.7（`shared_buffers=4GB`、`maintenance_work_mem=1GB`、`work_mem=32MB`、`max_wal_size=8GB`、`max_parallel_maintenance_workers=4`、`autovacuum=off`）。前 10 表 + enter 三模式用 `car-monit/pg18-citus:14.2` 镜像（`fsync=on`）；outbox/archive 补跑因沙箱休眠容器丢失，改用官方 `postgres:18.7` 重建（`fsync=off`），体积类指标不受影响 |
| 运行时间 | 2026-12-16 09:49–15:35（outbox/archive 于 14:57–15:35 补跑；共享盘约 58–64 MB/s，第十三轮约 152–156 MB/s） |

文件命名：`<阶段>-25000000-<表>-<模式>.<csv|log|txt>`

- `gen-*.csv`：造数耗时、binary COPY 文件字节数
- `bench-*.csv` / `bench-*.log`：带索引 `COPY` 的秒/行速/heap/idx/total/B 行/WAL；日志含版本、GUC、每步输出与查询耗时
- `benchidx-*.csv`：写入完成后**逐索引**体积（本轮新增；用于看 ASC/部分索引/去 INCLUDE 的写入后体积与页分裂膨胀）
- `index-*.csv`：干净构建态逐索引体积。opt2 采用 `--no-prewarm`，该文件由查询后的 `REINDEX TABLE` 补测（与第十三轮 `CREATE INDEX` 同口径）
- `queries-*.csv`：Q1 点查 / Q2 车牌+时间 / Q3 单日聚合 / Q4 最新 20 条，各 2 趟（冷/热）；`outbox` 为 pending100 / status_count / point / latest20
- `explain-*.txt`：Q1/Q3（outbox 为 point/pending100）的 `EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)`
- `prewarm-*.csv`：仅 `enter legacy/opt` 同场校准有（opt2 全部 `--no-prewarm`）

口径注意：

1. **环境校准**：本轮盘速显著低于第十三轮；`enter` 同场跑了 legacy/opt/opt2，其余表 opt 基线引用 `20261216-flow-opt`。
   体积/索引字节可直接比；COPY 秒数看原始值 + 33 号 §3.1b 的等盘速折算；查询冷态受缓存影响大，跨轮只作量级参考。
2. **WAL**：受 checkpoint 边界/全页写影响明显（同表同 DDL 跨轮可差 1.2–2 倍，例如 gantry opt 13 轮 14,052 MiB
   vs 本轮 opt2 7,326 MiB、enter opt 13 轮 6,996 MiB vs 本轮 5,719 MiB），不要用跨轮 WAL 差值下结论。
3. **opt2 的 `index-*` 是 REINDEX 结果**：在行数校验之后执行，不影响写入/查询/体积指标；
   opt2 满表建索引耗时看日志 `重建索引` 行，空表建索引耗时（`索引构建 0.0x s`）没有参考意义。
4. **legacy `enter` 的 `benchidx-*` 为补录**：校准进程启动早于脚本加入 `benchidx` 输出，文件由仍存活的
   `bench_legacy.flow_enter` 直接查 `pg_relation_size` 补写（与 `bench-*.csv` 的 idx 合计一致）。
5. **轨迹表**按 3–9 点/行（均值 6）造数；生产均值 21.9 点/行，按每点字节外推。
6. 本轮未跑 ES 实例 A/B；ES 影响评估见 33 号 §4.2。
