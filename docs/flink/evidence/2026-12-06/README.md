# 2026-12-06 实测证据

环境：PG 15 + Kafka 3.7 + Redis 7 + ES 8.11.3；9 张 ODS 表各 1000 万行（共 9000 万行，
时间跨度 2025-12-05 ~ 2026-12-06，20 万车辆池）；1149 个索引全部 valid。

| 文件 | 内容 | 结论 |
|---|---|---|
| `count-before.json` | 回灌 54584 条后首次 `count` | 54584 = 54584，零漂移，1208 ms |
| `ids-before.json` | 修复 `_mget` 后的 `ids` | 54584 = 54584，missing 0 / extra 0，4950 ms |
| `sample-before.json` | 200 条字段抽样比对 | fieldMismatch 0 |
| `ids-drift.json` | 注入漂移后（删 100 真实文档 + 插 50 幽灵文档） | missingInEs 100 / extraInEs 50 / esCount 54534 |
| `repair.json` | `repair --delete-extra=true` | repairedMissing 100、deletedExtra 50、repairFailed 0，修后 0/0 |
| `final-count.json` / `final-ids.json` / `final-sample.json` | 独立进程三模式复查 | 全部 0 差异 |
| `loadtest-matrix-1d7d-31d365d.csv` | 4 窗口 × 3 并发 × 3 接口 + 7d 维度模糊 | 见下「无效行」说明 |
| `loadtest-longwindow-120s-timeout.csv` | 31d/365d 用 120 s 超时重跑 | 31d 有 3 条有效；365d 全部无效 |
| `cdc-metrics.txt` | 槽闸门 + `/metrics` + Kafka 消息 | 50 条变更 → 发布 50 / 失败 0 / DLQ 0，lag 2.3 s |

## 无效行说明（不要引用）

`loadtest-matrix-1d7d-31d365d.csv` 中 `*-31d-*` 与 `*-365d-*` 全部 `error_rate_pct=100`：

- 31d 档是 **10 s 客户端超时**（P50≈10000 ms），不是查询返回；
- 365d 档是 **连接被拒**（P50≈0 ms、响应 0 字节），因为上一档把 API 打到 cgroup OOM
  （`/sys/fs/cgroup/memory.events: oom_kill 4`，峰值 8.59 GB > 8 GiB 上限）。

这两档的有效数据在 `loadtest-longwindow-120s-timeout.csv`（31d）与正文 §6.3 的单请求
测量（365d，snapshot 28.9 s / fee 28.6 s / track 0.79 s）。

## 2026-12-08 补充（对抗审核修复复验）

route_* 查询可达性与覆盖率的复验证据在 `../2026-12-08/`（`verify_route_query.sh`
可复算，`verify-route-query.txt` 为运行留存）：修复后按 cid 去重覆盖率 203/203，
v2 读别名 200 / 老索引 `trail_fitting` 404，route_* wildcard 命中。旧的
「3563 outbox / 3537 gantries」是修复前误切态数据，勿再引用。
