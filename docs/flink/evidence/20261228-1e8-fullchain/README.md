# 20261228 1 亿造数 + 全链路实机验证证据

- 报告：仓库 `docs/flink/20261228-1e8-fullchain-report.md`（同本目录 `REPORT.md`）
- 造数：`100m/logs/`、`100m/scripts/88_freeze_100m.sh`
- 全链路：PG 变更 → Flink CDC → Kafka → SearchSyncJob → ES → Iceberg 归档；日志 `logs/`
- 三端验证：`services/api/api-internal-verify.json`、`services/backend/backend-verify.json`、`services/backend/*.xlsx`、`services/frontend/frontend-verify.json`、`services/frontend/screenshots/*.png`
- 说明：超过 1MB 的 Flink/前端日志以 `.log.gz` 无损压缩保存（原文件解压：`gunzip -k cdc-capture.log.gz`），其余保持原样。
- 复现脚本：`deploy/repro/{20_verify_api_internal.py,21_verify_backend.py,30_verify_frontend.py,50_fullchain_opt2_e2e.sh,51_opt2_mutation_and_es.sh,88_freeze_100m.sh}`（本目录 `scripts/do_fee_mutation.py` 为变更脚本）
