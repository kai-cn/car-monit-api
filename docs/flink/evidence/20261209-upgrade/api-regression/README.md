# API / 查询回归（ES 8.11.3 vs 9.5.7 A-B）

本轮遗留项「API/查询侧未回归」补测。API jar 用 **Java 8** 运行（Spring Boot 2.7 + Forest，
Java 20/21 下缺 `javax.xml.bind.JAXBException`），连 pg19 的 `routechk2` 库（e2e 累积数据），
两套 ES 用同一份数据（snapshot 71,597 / fee 60,421 / trail 5,628 文档）。

## 结论：ES 9.5.7 破坏 API 的 ES 查询路径（真实升级回归）

| 用例 | ES 8.11.3 | ES 9.5.7 | 归因 |
|---|---|---|---|
| snapshot_list（精确车牌） | PASS | **FAIL** `x_content_parse_exception: [bool] failed to parse field [filter]` | ES9 |
| snapshot_fields | PASS | **FAIL**（同上） | ES9 |
| fee_list | FAIL（0 行，见下） | **FAIL**（parse） | 混合 |
| trail_query + trail_points | PASS | **FAIL**（parse） | ES9 |
| snapshot_time_only | PASS | **FAIL**（parse） | ES9 |
| es_snapshot_fuzzy | PASS | PASS（唯一通过项） | — |
| es_trail_query | PASS | **FAIL**（parse） | ES9 |
| stats_group | FAIL `index_not_found [snapshot_flow]` | FAIL（parse） | 既有 bug + ES9 |
| export_display | PASS (23 rows) | **FAIL** | ES9 |
| **合计** | **8/10** | **1/10** | — |

根因：API 用 `elasticsearch-rest-high-level-client 7.17.0`（HLRC，ES 8.0 起废弃、9.0 移除），
`UnifiedQueryService` 生成的 `bool.filter` + wildcard/range DSL 在 ES 9.5.7 的严格解析下被拒。
手工用 curl 执行等价 DSL 正常（11 hits），确认不是数据/索引问题，而是客户端序列化与 ES9 不兼容。

> 这与 23 号 §5.3 的「ES bulk 吞吐 −1.6%」并不矛盾：bulk 写入 API 不变，但 **查询路径在 ES9 下不可用**。
> 升级 ES 到 9.x 前必须把 HLRC 迁到 `elasticsearch-java` 8/9 新客户端或 compat 模式。

## 与升级无关的 2 个既有失败（ES8 下同样失败）

- `fee_list`：ES8 下 0 行（`fee` 表数据与车牌窗口不匹配，测试数据问题，非代码缺陷）
- `stats_group`：`index_not_found_exception: no such index [snapshot_flow]`（统计接口硬编码了旧索引名，
  与 v2 索引命名不一致，既有 bug）

## 复现

```bash
# API（Java 8 + ES 引擎）
java -jar pro-business-api/target/pro-business-api-1.0.jar   # TRAFFIC_QUERY_ENGINE=es, ES_PORT=9200/9201
# e2e
PG_CONTAINER=car-monit-pg19 PGDATABASE=routechk2 \
  ./scripts/api-e2e.sh --base-url=http://127.0.0.1:9902
```

## query-perf（SQL 层，pg19/routechk2）

`RUNS=3 ./scripts/query-perf.sh`：11 条与 API `/base/*` 等价的 SQL 全部成功，无超时/报错。
数据量小（snapshot 71,597 / fee 60,421 / trail 5,628），中位延迟 0.1~27 ms。
结果与 12-08 历史基线（`docs/flink/evidence/20261208-query-perf`）口径相同（同脚本、同 schema），
证明升级后 SQL 层查询能力未劣化。原始 CSV/执行计划见 `query-perf/`。
