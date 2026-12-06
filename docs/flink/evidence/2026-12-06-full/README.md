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
| `tollname-derive.log` | 存量 4 个月索引补 `route_tolls`（保版本写回） | 9,635,000 条全部补齐；冲突 0 / 失败 0；_version 不变 |
| `tollname-es.json` | `route_tolls` 字段与检索实测 | 全量 9,635,000 条有值；按站名 wildcard 命中；抽样 version 未变 |
| `tollname-unit.txt` | 单测汇总（含审核修复） | Flink 105 tests + API 4 tests，0 failures |
| `tollname-api.json` | 真实 API 按收费站查询 + 导出 | 查询 200/0.51s；导出 COMPLETED **481,624** 行，与 DB/ES 计数 delta 0 |
| `adversarial-audit-response.md` | 对抗审核逐条复验与修复记录 | 14 条：已修 7 / 部分修复 1 / 残留 6；3×P1 修复（sync-mapping 顺序 / live-guard / LIKE 转义），P3-5（历史路径未翻译 tollname）本轮补记 |

> 审核结论：**未全部修复**。残留 6 项：P2-1、P2-3、P2-5、P3-3、P3-4、P3-5；
> 详见 `adversarial-audit-response.md` 与 `docs/flink/06-任务现状与交接.md` §15.9。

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

## tollname ES 检索/导出（v0.4）

```bash
# 1) 新字段下发到存量索引（模板只对新建索引生效）
java -cp flink-trail-tools/target/flink-trail-tools-1.0.0.jar com.ruoyi.flink.tools.ToolCli \
  es-admin --sync-mapping --months=4

# 2) 存量文档补派生字段（按原版本 external_gte 写回，可重复执行）
for m in 202609 202610 202611 202612; do
  java -Xmx512m -cp flink-trail-tools/target/flink-trail-tools-1.0.0.jar \
    com.ruoyi.flink.tools.ToolCli es-derive --index=trail-fitting-v2-$m \
    --table=trail --field=route_tolls --batch=500
done

# 3) 验证：带字段文档数应等于全量
curl -s 'http://127.0.0.1:9200/trail-fitting-v2-read/_count' -H 'Content-Type: application/json' \
  -d '{"query":{"exists":{"field":"route_tolls"}}}'
```
