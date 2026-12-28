# 20261228 CDC→ES 文档完整性验证与 ES/PG 查询对比证据

- 报告：仓库 `docs/flink/20261228-cdc-es-complete-report.md`（同本目录 `REPORT.md`）
- 修复前证据：`logs/es-before-fix.txt`
- 变更验证：`logs/fee-mutation2.json`、`logs/es-after-fix-check.txt`
- 回填日志：`logs/es-backfill-sample.log`、`logs/es-backfill-day.log`
- 查询对比：`query-compare/api-compare.json`、`query-compare/api-compare-ext.json`、`query-compare/api-compare-ext.txt`
- 复现脚本：`scripts/do_fee_mutation2.py`、`scripts/query_compare.py`、`scripts/query_compare_all.py`
- 说明：超过 1MB 的 CDC/SearchSync 日志以 `.log.gz` 无损压缩保存（`gunzip -k xxx.log.gz` 还原）。
