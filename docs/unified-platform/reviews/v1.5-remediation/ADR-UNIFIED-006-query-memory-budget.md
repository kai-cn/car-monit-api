# ADR-UNIFIED-006：Iceberg 直读查询采用流式物化预算，超限失败而不截断

- 状态：Accepted（实现与回归测试已提交，等待 CI 验证）
- 日期：2026-12-14
- 范围：`car-monit-lakehouse` 查询 API
- 影响级别：P1 容量与数据完整性

## 背景与证据

原 `IcebergSource.rows()` 通过 `to_arrow().to_pylist()` 一次性物化全部匹配记录，再在 Python 中排序、过滤和分页。即使接口限制时间窗和 pageSize，实际读取行数仍与时间窗内的数据量成正比，可能导致 API 进程内存耗尽。抓拍查询还要合并最多 6 张 Silver 表。

直扫 Iceberg 目前只是降级执行路径，不是面向大规模在线查询的 Trino 执行器。不能因为接口提供 cursor/pageSize 就声称扫描已被分页下推。

## 决策

1. 查询数据通过 Arrow RecordBatchReader 流式读取，不再先将整张扫描结果转为 Arrow Table。
2. 单表默认物化上限 100,000 行；超限返回 HTTP 413 `QUERY_TOO_BROAD`，不得静默截断。
3. 多表抓拍合并共享 100,000 行总预算，而不是每张表分别拥有独立预算。
4. 结果超限时提示缩小时间窗或使用异步导出/Trino 路径。
5. 该上限只约束 API 进程物化内存，不代表底层 Iceberg 扫描成本有界；要实现真正高并发与高基数查询，仍需接入 Trino 并下推排序、游标和 LIMIT。

## 验证

新增测试使用 3 行的 Silver 表设置 `max_rows=2`，必须返回 413，而不是返回前两行冒充完整结果。
