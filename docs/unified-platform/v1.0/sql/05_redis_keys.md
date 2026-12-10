# Redis Key 设计（v1.0）

- 版本：v1.0
- 日期：2026-12-11
- 适用：Redis 7.x Cluster，3 主 3 从
- 原则：Redis 只保存短期状态与读模型，不保存历史事实；所有 Key 必须带 TTL；禁止大 Key 与全量遍历。

## 1. 命名规范

```text
lh:{domain}:{entity}:{id}:{field}
```

| 段 | 取值 | 说明 |
|---|---|---|
| `lh` | 固定前缀 | 与旧 Key 区分 |
| `domain` | `rt` / `cache` / `lock` / `ver` / `dict` | 实时、缓存、锁、版本、字典 |
| `entity` | `plate` / `gantry` / `station` / `metric` / `job` | 实体 |
| `id` | 业务 ID / Hash | 避免超长（< 64 字节） |
| `field` | `latest` / `trail` / `5m` | 字段 |

## 2. Key 清单

| Key | 类型 | TTL | 值示例 | 写入方 | 读取方 |
|---|---|---|---|---|---|
| `lh:rt:plate:{plateKey}:latest` | Hash | 7 d | `{t, gantry, lon, lat, speed}` | Flink 在线 | API |
| `lh:rt:plate:{plateKey}:trail` | List | 7 d | 最近 100 点 JSON | Flink 在线 | API |
| `lh:rt:gantry:{gantryId}:5m` | Hash | 2 h | `{ts: count}` | Flink 在线 | API/大屏 |
| `lh:rt:station:{stationId}:5m` | Hash | 2 h | `{entry: n, exit: n}` | Flink 在线 | API/大屏 |
| `lh:cache:metric:{metricId}:{dimHash}` | String | 30 s–5 m | 指标 JSON | API | API |
| `lh:cache:dict:{type}:{version}` | Hash | 24 h | 字典项 | 字典服务 | API/Flink |
| `lh:lock:job:{jobName}` | String | 60 s | `{owner, epoch}` | 调度 | 调度 |
| `lh:ver:cache:{domain}` | String | 永久 | 单调递增整数 | 管理端 | API |
| `lh:rt:gantry:{gantryId}:last` | String | 10 min | 最后事件时间 | Flink | 监控 |

## 3. 旧 Key 兼容

| 旧 Key | 来源 | 处理 |
|---|---|---|
| `GANTRY_CACHE` | Portal | 适配器双写 6 个月，只读 |
| `TOLL_CACHE` | Portal | 同上 |
| `SERVICE_AREA_CACHE` | Portal | 同上 |
| `LOCATION_PLATFORM_CACHE` | Portal | 同上 |
| `BRAIN_FLOW_RANK` | Portal | 同上 |

- 旧 Key 的值必须含 `asOf` 字段；新接口不读旧 Key。
- 旧 Key 下线前必须确认 Portal 已切换到新 API（灰度 30 天）。

## 4. 容量估算

| 类别 | Key 数 | 单 Key 大小 | 总内存 |
|---|---:|---:|---:|
| 实时车牌 | 300 万 | 2 KB | 6 GB |
| 实时轨迹 | 300 万 | 8 KB | 24 GB |
| 门架 5 分钟 | 2,000 | 1 KB | 2 MB |
| 指标缓存 | 10 万 | 2 KB | 200 MB |
| 字典 | 1,000 | 10 KB | 10 MB |
| 其他 | — | — | 1 GB |
| **合计** | — | — | **~31 GB** |

> 3 主 3 从、每节点 32 GB，峰值内存 60%，预留 40% 给突发与复制缓冲。

## 5. 淘汰与保护

- `maxmemory-policy allkeys-lru`；核心 Key（实时轨迹）放独立实例，策略 `volatile-lru`。
- 禁止 `KEYS *`、`HGETALL`、`LRANGE 0 -1`；使用 `HSCAN`/`LRANGE` 限定范围。
- 大 Key 阈值：Hash 字段 > 1,000、List > 1,000、String > 100 KB 触发告警。
- 缓存击穿：空值缓存 60 s + 互斥锁；雪崩：TTL 随机 ±10%。
- 热 Key：单 Key QPS > 5,000 时本地缓存 1 s + 多副本读。

## 6. 故障与降级

| 故障 | 影响 | 降级 |
|---|---|---|
| 单主节点故障 | 该分片读失败 | 从节点提升，API 重试 |
| 集群不可用 | 实时状态不可读 | 回源 GaussDB，标记 `degrade=REDIS_DOWN` |
| 内存满 | 写入失败 | 淘汰缓存 Key，保护实时 Key |
| 网络分区 | 部分 Key 不可达 | 本地缓存 5 s + 返回旧值（带 `stale=true`） |
