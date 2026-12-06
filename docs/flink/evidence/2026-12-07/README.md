# 2026-12-07 实测证据（审核残留 6 项清零）

环境：PG 15 + ES 8.11.3（单节点、1g heap）；`zdata_trail_fitting` 1000 万行，
回灌其中 2026-11-01 的 27,296 行到 `trail-fitting-v2-202611`，再 `_reindex` 到
`trail-derive-test` 并剥离 `route_tolls` 作为补齐对象。

| 文件 | 内容 | 结论 |
|---|---|---|
| `es-derive-partial.log` | `--limit=1000` 分段跑 + checkpoint | 扫描/写入 1000，`done=false`（不把分段跑当全量完成） |
| `es-derive-resume.log` | 去掉 limit 续跑 | scroll 只命中 **26296**（=27296-1000），写入 26296，冲突 0 |
| `es-derive-dlq.log` | 索引置 `blocks.write=true` 后跑 | 27296 条全部失败（403），DLQ 27296 行；日志只打前 5 条/批 + 汇总 |
| `es-derive-dlq-sample.ndjson` | DLQ 首行样本 | 含 index/id/version/status/reason/at，可直接 `--replay-dlq` |
| `es-derive-replay.log` | 解除只读后 `--replay-dlq` | 读取 27296 / 写入 27296 / 失败 0；`exists(route_tolls)=27296` |
| `es-derive-checkpoint.json` | 续跑后的 checkpoint | `scanned=27296 updated=27296 done=true` |

## 同步映射（本轮修复的阻断项）

```text
# 修复前：_cat/indices 返回 JSON 数组，被按行当成索引名
PUT /[{"index":"trail-fitting-v2-202611"},...]/_mapping
→ 400 Cross-cluster calls are not supported ... remote indices were requested

# 修复后
es-admin --sync-mapping=true
→ 映射已同步: trail-fitting-v2-202512 ... 202612（3 个前缀 × 13 个月）
→ ILM 校验通过
# 随后回灌 27296 行：errors=0
```

## 字段契约（P3-5）

```text
GET /trail-derive-test/_count {"query":{"term":{"plate_norm":"赣CTV1TQ"}}}      → 1
GET /trail-derive-test/_count {"query":{"wildcard":{"route_tolls":"*景德镇*"}}} → 1435
GET /snapshot-flow-v2-*/_count {"query":{"exists":{"field":"plate_norm"}}}      → 54584
```

说明：v2 模板里 `platenumber/vehicleplate/envehicleid` 与出入口站名都是
`index:false`，历史查询路径必须翻译到 `plate_norm` / `route_tolls`，否则
「查不到」会被误读成「没有数据」。
