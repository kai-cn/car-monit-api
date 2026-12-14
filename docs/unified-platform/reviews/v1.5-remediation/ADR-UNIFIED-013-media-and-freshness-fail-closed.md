# ADR-UNIFIED-013：媒体签名 TTL 不可回退，Catalog 故障不可伪装为数据集缺失

- 状态：Accepted（实现与回归测试已提交，等待 CI 验证）
- 日期：2026-12-14
- 范围：查询 API freshness 与媒体 URL
- 影响级别：P1 可用性与访问控制

## 背景与根因

1. 媒体 URL 生成在 `TypeError` 时会调用不带 TTL 的旧版 `presign(key)`。若 SDK/适配器使用默认有效期，策略声明的 300/3600 秒不再成立。
2. `_freshness_of()` 捕获所有 `ApiError(503)` 并标记数据集为 `MISSING`。Catalog 网络故障会被误报为数据尚未产出，导致运维告警与数据完整性判断失真。

## 决策

1. 所有媒体存储适配器必须实现 `presign(key, ttl_seconds)`；接口不匹配按 503 失败，不做省略 TTL 的兼容回退。
2. freshness 先调用 `has_table`：明确缺表才标记 MISSING；Catalog/网络错误向上返回 503。
3. 不把依赖不可用等同于业务空结果或数据集缺失。

## 验证

新增测试覆盖：
- 旧式无 TTL 的 presign 适配器必须失败，不得签发 URL；
- Catalog 故障时 freshness 必须返回 503，而不是 MISSING。
