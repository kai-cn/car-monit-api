# 2026-12-27 数据库与代码优化改造 2500 万复测证据

配套报告：**[../../56-数据库与代码优化改造及2500万复测对比-20261227.md](../../56-数据库与代码优化改造及2500万复测对比-20261227.md)**（本轮优化前后对比），
上轮基线：[../20261226-opt2-25m-perf/README.md](../20261226-opt2-25m-perf/README.md) 与 [../../55-flink模拟器opt2与扩展表支持及2500万实测-20261226.md](../../55-flink模拟器opt2与扩展表支持及2500万实测-20261226.md)。

## 关键结果

- PG `shared_buffers=3GB` / `effective_cache_size=6GB` / `work_mem=128MB` / `statement_timeout=30s`，容器 `--memory=7g` 无 OOM；1GB/3GB/4GB 实测见 `buffer-impact.json`。
- 轨迹表 6 个自然月分区 + default，1d/7d 裁剪到 1 分区、90d 裁剪到 3 分区；UUIDv7 100%（含轨迹点二进制）。
- 全量 `VACUUM (ANALYZE)` 后 `fee`/`fee_ext`/snapshot VM 均 100%；造数 665.6s / 150,230 行/s。
- 最终全链路 66/69/70/67 全部退出码 0；Backend 导出 8/8 成功、浏览器 4xx/5xx=0、console error=0。

## 文件清单

| 文件 | 说明 |
| --- | --- |
| `verify-ddl-uuid.json` | 月分区清单/裁剪计划/精确行数/UUIDv7 抽样/VM/字段完整性验收 |
| `buffer-impact.json` | `shared_buffers` 1GB/3GB/4GB 冷/热态 EXPLAIN ANALYZE 对比 |
| `perf-results.json` | 最终 66+69+70 全量结果（`api_list`/`api_exports`/`backend_exports`/`backend_lists_ps10`/`trail_fix_after`/`explain`） |
| `frontend-perf.json` | 最终 67 Playwright 浏览器实测（19 条记录） |
| `perf-results-pre-*.json` | 迭代中间态快照（Mapper 优化前、列表精简前、非空序列化前），便于逐项归因 |
| `logs/` | 1 亿行造数、索引重建、VACUUM、66/67/69/70 与 74 验收完整日志 |
| `exports/` | 真实导出的 xlsx 文件（10,000 行 / 480 行等） |
| `screenshots/` | 浏览器三菜单与导出弹窗截图 |
| `scripts/` | 本轮全部复现脚本副本与 `changes.patch` 源码补丁 |
