# 2026-12-07 实测证据（审核残留 6 项清零）

环境：PG 15 + ES 8.11.3（单节点、1g heap）；`zdata_trail_fitting` 1000 万行，
回灌其中 2026-11-01 的 27,296 行到 `trail-fitting-v2-202611`，再 `_reindex` 到
`trail-derive-test` 并剥离 `route_tolls` 作为补齐对象。

| 文件 | 内容 | 结论 |
|---|---|---|
| `es-derive-partial.txt` | `--limit=1000` 分段跑 + checkpoint | 扫描/写入 1000，`done=false`（不把分段跑当全量完成） |
| `es-derive-resume.txt` | 去掉 limit 续跑 | scroll 只命中 **26296**（=27296-1000），写入 26296，冲突 0 |
| `es-derive-dlq.txt` | 索引置 `blocks.write=true` 后跑 | 27296 条全部失败（403），DLQ 27296 行；日志只打前 5 条/批 + 汇总 |
| `es-derive-dlq-sample.ndjson` | DLQ 首行样本 | 含 index/id/version/status/reason/at，可直接 `--replay-dlq` |
| `es-derive-replay.txt` | 解除只读后 `--replay-dlq` | 读取 27296 / 写入 27296 / 失败 0；`exists(route_tolls)=27296` |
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

## 31d/365d 长窗口：legacy vs v3 ES

先回灌 2026-11-06 ~ 12-06 共 31 天数据（`backfill-31d.txt`）：

| 表 | 行数 | 错误 |
|---|---:|---:|
| trail | 821,384 | 0 |
| snapshot | 868,179 | 0 |
| fee | 814,759 | 0 |

### legacy（`/base/*`，PG `LIKE '%车牌%'`）

| 用例 | 并发 | 请求数 | 错误 | P50 |
|---|---:|---:|---:|---:|
| snapshot 31d | 2 | 3 | 0 | 6.8 s |
| fee 31d | 2 | 3 | 0 | 25.0 s |
| track 31d | 4 | 2,864 | 0 | 27 ms |
| snapshot 365d | 1 | 1（120 s 窗口） | 0 | 17.2 s |
| fee 365d | 1 | 0（>125 s，已取消） | — | — |
| track 365d | 4 | 314 | 0 | 178 ms |

结论：legacy 的 snapshot/fee 在 31d 已是秒级、365d 不可用（fee >2 分钟），
与「LIKE 走不了索引」的设计判断一致；track 因为按车牌+时间走分区/索引，仍然可用。

### v3 ES（`/api/v3/traffic/list`，`TRAFFIC_QUERY_ENGINE=es`）

`v3-es-matrix-1d-365d.csv`：4 窗口 × 3 表 × 8/32 并发，**18/18 用例 0 错误**。

| 表 | 1d t32 | 7d t32 | 31d t32 | 365d t32 |
|---|---:|---:|---:|---:|
| trail | 744 QPS / P50 6.0 ms | 1265 / 4.3 ms | 953 / 5.8 ms | 982 / 5.8 ms |
| snapshot | 1631 / 3.6 ms | 997 / 6.5 ms | 738 / 11.1 ms | 727 / 11.1 ms |
| fee | 1666 / 3.6 ms | 1089 / 5.3 ms | 775 / 9.2 ms | 771 / 9.7 ms |

全部用例 P99 < 200 ms、错误率 0。31d/365d 的「全绿档」在 ES 路径上成立。

### 环境注意（v3 就绪检测与 v2 索引命名不一致）

v3 的 `currentIndexExists` 检查 `{indexBase}-{yyyyMM}`（如 `trail-fitting-202612`），
而 v2 写入的是 `trail-fitting-v2-2026MM`。测试时通过：
1. 建 `trail-fitting-read/snapshot-flow-read/fee-records-read` 指向 `*-v2-*`；
2. 建三个空的 `*-202612` 索引满足「当月索引存在」检查；
3. `TRAFFIC_QUERY_ENGINE=es` 启动。

生产切换时必须先统一命名/别名（这正是「新旧链路切换」待办的一部分），
否则引擎会按设计自动回退 legacy。

---

## 新旧链路切换验证（`switchover-index-prefix.txt`）

上一节「环境注意」里的临时做法（`*-read` 指 v2 索引 + 空 `*-202612`）本轮被**正式方案**取代：
同步作业/回灌工具支持 `--index-prefix`，写入直接落到 v3 索引；v3 模板收窄 pattern 并自带
`-read` 别名。真机链路：

```text
es-backfill --index-prefix=snapshot=snapshot-flow   -> rows=66 errors=0
GET snapshot-flow-202612/_count                     -> 66（big_id=keyword，47 字段）
_aliases: snapshot-flow-read -> snapshot-flow-202612（从 13 个 v2 索引摘除）
POST /api/v3/traffic/list (12-06 全天)               -> code=200 total=66
POST /api/v3/traffic/list + plate=鄂C60HP0           -> code=200 total=5
GET  /api/v3/es/readiness                            -> ready=true
```

同时记录一个**上线前必查**的坑：索引若先于模板创建，`big_id` 会被动态映射成 `text`，
v3 按 `big_id` 排序直接 `all shards failed`（API 503），只能删索引重建。
