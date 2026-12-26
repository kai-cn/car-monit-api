# opt2 全链路适配实测证据（2026-12-26）

本目录记录「Kafka → Flink → opt2 主表/扩展表/归档/轨迹/Outbox → CDC OutboxRelay → Kafka」全链路适配的实机运行结果，以及 API/Backend/前端三层回归。

> 对应交接文档：[52-opt2全链路适配与实测-20261226.md](../../52-opt2全链路适配与实测-20261226.md)

## 1. 实测结论汇总

| 层级 | 结果 | 证据文件 |
|---|---|---|
| 从零重建 traffic 库（dump → 迁移 → 校验 → 切名） | **312/312 passed, 0 failed** | `logs/01_rebuild_db.log`、`validation_report.json` |
| API `/api/v1/internal`（9902） | **38/38 passed** | `api-internal-verify.json`、`logs/api-internal-verify.log` |
| Backend（9989） | **38/38 passed** | `backend-verify.json`、`logs/backend-verify.log`、2 个 `*-export.xlsx` |
| 前端浏览器（8080） | **15/15 passed**，零 4xx/5xx、零控制台错误 | `frontend-verify.json`、`screenshots/`（6 张） |
| Flink 全模块单元测试（common/job/cdc/tools/simulator/search-sync） | **466/466 passed** | `logs/flink-unit-tests.log` |
| Flink 真实库集成测试 | **15/15 passed**（codec v2 6、Opt2OdsMapper 5、TrailFittingJdbcSinkLiveIT 2、RawOdsJdbcSinkLiveIT 1、Opt2ProjectionSourceLiveIT 1） | `logs/flink-live-its.log` |
| 真实 Kafka → Flink → opt2 全链路 E2E | **PASS（12/12 检查项）** | `real-e2e.log`、`verify-report.txt`、`verify-report.json`、`trail-map-preview.html` |
| CDC OutboxRelay（opt2 smallint 码表） | **107/107 条 PENDING → SENT**，Kafka `search-sync-v2-trail` 实收 107 条 v2 契约消息 | `cdc-outbox-relay.log` |
| opt2 目标库兼容性自检（`dbcheck --opt2=true`） | **PASS（6/6）** | `dbcheck-opt2.log` |

### 全链路 E2E 明细（隔离 schema `opt2_e2e`，真实 Kafka 3.9.1 + PG18）

- 8 张 ODS 主表全部入库：门架抓拍 355、省界抓拍 14、收费站抓拍 41、收费流水 320、入口站 32、出口站 12、省界称重 3、服务区 2。
- `ods_raw_event_archive` zlib 归档 **779** 行；`zdata_trail_fitting` **35** 条轨迹、**779** 个 codec v2 轨迹点（平均 22.3 点/条，35/35 含坐标），覆盖 6 类来源。
- `search_sync_outbox` 产生 **107** 条 U 事件，经 CDC OutboxRelay 全部发布到 Kafka `search-sync-v2-trail` 并置 SENT（码值 1）。
- 12 项检查全部 OK：八类流水入库、轨迹非空、cid 无重复、轨迹点非空/字段齐全/可解码/单调递增/有坐标/速度物理可达、出入口证据完整、覆盖多源、Outbox 事件产生。

### 真实库集成测试要点

- `RawOdsJdbcSinkLiveIT`：从 7 张真实 `*_legacy` 表抽取样本行构造 Kafka 信封 → `EnvelopeParser` → `Opt2OdsMapper` → `RawOdsJdbcSink`，写入隔离 schema `opt2_it`，与 `migrate_opt2.py` 迁移落库结果**逐列比对全部一致**；同时覆盖服务区合成样本、4 张 `*_ext` 表、8 条 zlib 归档与同一批消息幂等重放。
- `TrailFittingJdbcSinkLiveIT`：写入 opt2 轨迹表 19 列 + `search_sync_outbox` 13 列（smallint 码），验证 codec v2 与迁移脚本 5 条真实行逐字节一致。
- `Opt2ProjectionSourceLiveIT`：9 个 `SearchTables` 规格的投影 SQL 在 `jl_data01` 上全部可执行。

## 2. 实时链路改动清单

| 模块 | 文件 | 改动 |
|---|---|---|
| common | `Opt2OdsMapper`、`Opt2ExtMappings`、`TableSchema` | legacy payload → opt2 主表/4 张 ext/归档表映射（覆盖 110 个扩展列、码表/维表/金额分/hex/IP/经纬度/zlib）；`TableSchema` 支持 bytea/jsonb/uuid 与 varchar 长度截断 |
| common | `TrailPointBinaryCodec`、`StateType` | codec v2 编码支持非 UUID 业务键确定性 MD5 折叠（`pointUuid16`），避免实时链路丢点；`StateType` 兼容历史 `servicearea` 别名 |
| job | `RawOdsJdbcSink` | 8 张 opt2 主表自然键幂等写入 + 4 张 ext 同事务 1:1 写入（含自然键重放孤儿清理）+ opt2 归档表 `payload_z`，保留批量预校验/DLQ/熔断 |
| job | `TrailFittingJdbcSink` | 上一轮已适配 opt2 19 列与 outbox 13 列，本轮随全链路回归验证 |
| cdc | `OutboxRelay`、`CdcCaptureMain` | opt2 `search_sync_outbox` smallint 码经 `opt2_code_map` 反查/映射，雪花 id 作 external version |
| tools | `TrailVerifier`、`ConsistencyCli`、`EsBackfillCli`、`MapPreviewGenerator`、`Opt2ProjectionSource`、`DbCompatCli` | 轨迹表/opt2 投影子查询适配；`DbCompatCli` 新增 `--opt2=true` 兼容自检 |
| SQL | `002_dict_seed.sql`、`007_runtime_helpers.sql` | 补归档码表域；SQL 解码函数服务区类型输出规范为 `ZdTrails:ServiceAreaCapture` |
| repro | `deploy/repro/50_fullchain_opt2_e2e.sh` | 一键真实 Kafka/Flink/PG 全链路复现脚本 |

## 3. 一键复现

前置：`00_start_containers.sh`、`01_rebuild_db.sh` 已完成，`/tmp/flink-tools.cp` 已由 `mvn -pl flink-trail-tools dependency:build-classpath` 生成，docker 已加载 `apache/kafka:3.9.1`。

```bash
cd /workspace/car-monit-api
bash deploy/repro/00_start_containers.sh
bash deploy/repro/01_rebuild_db.sh
LOG_DIR=/tmp/opt2-e2e-logs bash deploy/repro/10_start_services.sh --skip-build
OUT_DIR=$PWD/docs/flink/evidence/20261226-opt2-fullchain bash deploy/repro/50_fullchain_opt2_e2e.sh

# 三层实测
OUT_DIR=$PWD/docs/flink/evidence/20261226-opt2-fullchain bash deploy/repro/40_run_evidence.sh
```

脚本会用 `opt2_e2e`/`opt2_it` 隔离 schema，不污染 `jl_data01`；每次运行前重建 Kafka `device-raw-data` topic，避免 `earliest` 重放历史消息。

## 4. 已知边界

- `MutationSimulator` 变更注入工具仍面向 legacy 表结构（不在实时链路与交接改造清单内），本次未改造。
- `flink-trail-archive` 依赖仓库内未改动的 `unified-contract` 模块，本次未纳入全量编译范围。
