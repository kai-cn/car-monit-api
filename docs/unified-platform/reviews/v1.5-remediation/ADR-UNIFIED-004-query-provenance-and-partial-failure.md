# ADR-UNIFIED-004：查询来源必须反映真实执行引擎，跨表扫描失败不得返回部分成功

- 状态：Accepted（实现与回归测试已提交，等待 CI 验证）
- 日期：2026-12-14
- 范围：湖仓查询 API
- 影响级别：P1 数据可信度

## 背景与证据

1. 查询路由实际创建 `IcebergSource` 并执行 `table.scan().to_arrow()`，没有调用 Trino。
2. 原路由却把 `trino_available` 直接传给 `source_label()`。当 Trino 已部署但该路由仍直扫 Iceberg 时，响应会错误标记为 `TRINO/degraded=false`，误导监控、性能基线和调用方。
3. `IcebergSource.has_table()` 原先捕获包括网络/目录故障在内的所有异常并返回 False，把依赖故障伪装成表不存在。
4. 抓拍跨 6 张 Silver 表合并时，任一表扫描失败原先会被跳过，仍返回 200 的部分结果，破坏完整性。

## 决策

1. 当前直扫 Iceberg 的查询路径一律报告 `CACHE` + `degraded=true`，直至真实 Trino 查询执行器接线并由集成测试证明。
2. `has_table` 只把明确的 `NoSuchTableError` 解释为表不存在；其他错误转换为 503。
3. 抓拍多表查询任一已存在表扫描失败，整体返回 503；不得以跳过单表的方式返回部分成功。
4. 未来接入 Trino 时，必须由实际执行器选择决定来源标签，而不是由“Trino 可连接”配置开关推断。

## 验证

新增测试：
- 直扫 Iceberg 的响应来源必须为 CACHE 且 degraded=true；
- 多表查询中一张表扫描失败时必须返回 503；
- 现有表缺失仍沿用明确的 unavailable 语义。
