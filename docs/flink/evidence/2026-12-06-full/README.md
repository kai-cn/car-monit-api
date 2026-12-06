# 2026-12-06 晚：A7/A8/A9 全量实测

环境：PG 15.20 / Kafka 3.7.0 / ES 8.11.3（1g heap，单节点）/ JDK 11；
`ruoyi` 库为 **2 亿门架 + 963.5 万轨迹**的存量数据集（185 GB）。

| 文件 | 验证 | 结论 |
|---|---|---|
| `a7-count.json` | 轨迹全量 `consistency --mode=count` | DB 9,635,000 = ES 9,635,000；driftBuckets 0；29.4 s |
| `a7-ids.json` | 轨迹全量 `consistency --mode=ids`（A7 判据） | missing 0 / extra 0 / fieldMismatch 0；41.1 min |
| `a7-sample.json` | 500 条字段抽样 `consistency --mode=sample` | 499 条命中、fieldMismatch 0；7.7 s |
| `a8-recovery.log` | ES 停机 21 s，故障期间持续产生变更（A8） | 恢复后 **14 s** 追平；20/20 故障期主键落到 ES；作业 RUNNING |
| `a9-backfill-parallel.log` | 9,635,000 行并行回灌（A9） | **772 s / 12,480 rows/s**；errors 0 |
| `api-index-test.txt` | 对账索引口径单测 | 2 tests, 0 failures |

## A9 口径说明

- 3 个 worker（`WORKER_HEAP=800m`、`batch=3000`），回灌前把 trail 索引设为
  `refresh_interval=-1`、`number_of_replicas=0`，结束后恢复；
- 本次 9,635,000 行中有 199,887 行是上一轮已写入的（默认模式会跳过），
  **新写入 9,435,113 行**，按新写入计 **12,222 docs/s**；
- 按此外推 2,000 万：`20,000,000 / 12,222 ≈ 27.3 min`，**≤30 分钟阈值成立**（单节点 ES、1g heap）；
- 单进程基线约 4.5k~6.2k docs/s，说明瓶颈在「单进程串行 bulk」，不是 ES 本身。

## A8 口径说明

旧脚本只在停机前产数，恢复后验的是「旧文档还在」，会假 PASS（本轮实测抓到：
ES 文档数 before=26 / after=26 也能过）。现脚本在 ES 停机期间继续 mutate 20 s，
恢复后按 `sim_change_log.id > 停机前 max(id)` 取 20 个主键回查 ES，20/20 命中才算通过。

## 复现

```bash
# A9
bash scripts/es-backfill-parallel.sh --from=2026-09-06 --to=2026-12-06 --table=trail --workers=3 --batch=3000

# A7
java -cp flink-trail-tools/target/flink-trail-tools-1.0.0.jar com.ruoyi.flink.tools.ToolCli consistency \
  --mode=count --table=trail --jdbc-url='...' --es=http://127.0.0.1:9200 --from=2026-09-06 --to=2026-12-06
java -cp flink-trail-tools/target/flink-trail-tools-1.0.0.jar com.ruoyi.flink.tools.ToolCli consistency \
  --mode=ids --table=trail --jdbc-url='...' --es=http://127.0.0.1:9200 --from='2026-09-06 00:00:00' --to='2026-12-06 00:00:00'

# A8
bash scripts/a8-recovery-test.sh --mode=es --duration=30 --rate=20
```
