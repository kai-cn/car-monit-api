# 67/68 号设计落地验收结果（2026-12-29 更新）

## 1. 造数（jl_identity，1 万轨迹 + 8 张流水表 + 4 张 ext）

| 表 | 行数 |
|---|---|
| zdata_trail_fitting | 10,000（296,575 个轨迹点，覆盖 8 类态位） |
| ods_lwzxsfsj_fee_records_01（+ext） | 100,000 |
| ods_rt_szdn_snapshot_flow_addcode | 120,000 |
| ods_rt_szdn_snapshot_flow_provcapture_addcode（+ext） | 60,000 |
| ods_rt_szdn_snapshot_flow_stationcapture_addcode | 20,000 |
| ods_lwzxsfsj_fee_station_enter_01（+ext） | 15,000 |
| ods_lwzxsfsj_fee_station_exit_01（+ext） | 15,000 |
| ods_szdn_province_border_vehicle_weight_newstructure | 5,000 |
| ods_cxzt_fwqclls | 3,000 |

耗时 8.7s（**4 线程**，62.2k 行/s，538,000 行），见 `logs/02_generate_10k.log`。

**多线程可复现（P1-4）**：同 seed / 同 4 线程连续生成两次，10 张表逐表
`count + md5(string_agg(md5(t::text) ORDER BY md5))` 完全一致，见 `results/04_reproducibility.txt`。
修复点：worker 确定性配额（不再共享 `AtomicLong` 抢额度）、固定雪花时钟与 worker_id、
`terminaltransno`/`updated_at` 由固定派生（不再取墙钟）、省界/称重/收费抽样改为自然键哈希。

## 2. 标识契约（`results/03_identity_matrix.txt`）

| 指标 | 结果 |
|---|---|
| 轨迹点数 / 去重后 | 296,575 / 296,575（重复 0） |
| FeeRecord 命中 cid | 98,750 / 98,750 = **100.00%** |
| FeeStationEnter 命中 cid | 9,754 / 9,754 = **100.00%** |
| FeeStationExit 命中 cid | 9,770 / 9,770 = **100.00%** |
| GantryCapture 命中 datauuid | 108,787 / 108,787 = **100.00%** |
| ProvCapture 命中 datauuid | 44,217 / 44,217 = **100.00%** |
| StationCapture 命中 datauuid | 19,524 / 19,524 = **100.00%** |
| ServiceAreaCapture 命中 datauuid | 773 / 773 = **100.00%** |
| BorderWeighing 命中 datauuid | 5,000 / 5,000 = **100.00%** |
| 跨表命中（pointUuid 命中别的表业务键） | 0 |
| guid 命中（设备侧辅键，契约要求 0） | 0 |
| cid = md5(plateKey \| 最早点 sourceKey) | 10,000 / 10,000 = **100%** |
| version_no 基线 | 10,000 行全为 1 |

**8/8 类轨迹点全覆盖（P1-5）**：`BulkDataGenerator` 补齐 FeeRecord / StationCapture /
BorderWeighing 三类点，与 `EventFactory` 共用确定性抽样判定（自然键哈希 + 95% 省界 + 车型称重率）。

## 3. 造数质量（`results/quality_compare.md`）

`jl_identity` 与 `jl_data01` legacy 原表逐列非空率对照（13 张表）：**缺陷列 0**
（判定口径：legacy 有值而造数全空）。

## 4. 迁移与版本管理

| 项 | 结果 | 证据 |
|---|---|---|
| cid bytea→uuid（P0-1） | `06-cid-uuid.sql`；API/Sink/工具 SQL 全部改为 uuid 语义 | `results/05_migration_verify.txt` |
| v3 entime 月分区表 + 回填 + 切读/回滚（P0-2） | `07-trail-v3.sql`、`08-cutover-v3.sql`；切读/回滚双向验证 | 同上 |
| 迁移后校验（P2-11） | `05_migration_verify.sql` 15/15 PASS（切读前/切读后两态均验证） | `results/05_migration_verify.txt` |
| 运行时辅助函数 | `09-runtime-helpers.sql`（opt2_int2ip / opt2_axle_array_json）固化进迁移 | CI 同步应用 |
| Sink 双写 v3 | `TrailFittingJdbcSinkLiveIT`：v3 写入 / 幂等重放 / 补点 version 1→2 + patch + anchor；双写用例切读前通过、切读后自动跳过（2026-12-29 复跑 2 通过 / 1 跳过） | `logs/05_sink_live_it.log` |
| patch/anchor 万级演练（P1-6） | `TrailFittingPatchDrillIT`：1 万轨迹基线 + 迟到补点 + 整批重放 + 跨月修订 + patch 月分区 DROP，1/1 通过 | `logs/05_patch_drill.log`（2026-12-29 复跑） |
| 删除窗口固化（P2-10） | 作业参数 `sink.trail.delete.window.hours=192`（7 天轨迹 + 1 天），未配置才回落旧逻辑 | `PipelineOptions` |

## 5. outbox→ES 端到端（P1-7，契约 v2 已统一）

`results/07_outbox_es_e2e.txt`（脚本 `deploy/repro/09_outbox_es_contract_e2e.sh`）：

- 5 条 outbox（4×U + 1×D，payload 留空由中继回查）→ API `OutboxRelayService` 发 Kafka（独立 topic `search-sync-e2e-v2`）
  → Flink `SearchSyncJob` 与 API 内置 `SearchSyncConsumer` 双消费者同 topic 并存。
- 结果：outbox 5/5 SENT；Flink `EsBulkSink` 累计 `indexed=4 / deleted=1`；ES 3 条文档保留（`plate_norm`/`point_count` 正确）、
  预置文档被 D 事件按 `_id` 删除（404）；**DLQ 0 条、`invalid_event` 0 行**。
- 修复 1（契约）：`SearchSyncEvent` 升到 v2（`schemaVersion=2/operation/primaryKey/sourceSeq/eventTimeMillis`），
  Flink `ChangeEvent` 不再报 `bad operation=null`；旧 v1 报文仍可被 API 侧反序列化（只写别名）。
- 修复 2（文档白名单）：中继回查后先过 `TrafficDocumentBuilder`，去掉 `trailpoints` 数组
  （否则 `dynamic:strict` 报 `strict_dynamic_mapping_exception`），Kafka 报文也从整条轨迹点数组降为 v4 紧凑文档。
- 修复 3（cid 双形态投影）：mapper/loader 的 `cid` 投影改为 `right(replace(cid::text,'-',''),32)`，uuid/bytea 两种列都取到 32 位 hex（不依赖迁移函数，legacy 库可读）。
- 历史对照：修复前的 Flink 契约校验失败日志保留在 `logs/07_flink_sync_dlq.log`。

## 6. 三端实机（jl_data01 = 验收数据，10,000 轨迹 / 120,000 牌识 / 100,000 门架收费）

服务：api :9902 / backend :9989 / front :8080。

| 端 | 结果 | 证据 |
|---|---|---|
| API 四项 + `/trail/point/{pointUuid}` | 7/7 PASS | `results/06_real_checks.json`、`logs/06_api_real_checks.log` |
| Backend 全量（9 表 list/detail、轨迹 listByCarId、导出 Excel、金额分、车牌颜色） | 38/38 PASS | `results/backend/backend-verify.json` |
| Frontend（Playwright 登录/门架交易/牌识/收费流水/出口流水/详情金额标签/代理详情/无 4xx/无 JS 错误） | 15/15 PASS | `results/frontend/frontend-verify.json` |
| 真实 Kafka→Flink→PG+Redis 实时链路 | RealE2ECli 12/12 校验 PASS（隔离 schema `opt2_rt`） | `results/08_realtime_verify-report.txt`、`logs/08_realtime_e2e.log` |
| 实时轨迹 Redis 消费 | Flink 写入 `trail:live:*`，API `syncTrack` 生成 `car_curent_trail:浙FYBTH0`（8 个轨迹点） | `results/08_realtime_chain.txt` |

## 7. 其他

- **前端接入轨迹点回查（P2-9）**：backend 新增 `GET /manager/cartrackinfo/trailPoint`（代理 API
  `/trail/point/{pointUuid}`）；front 在 `markers.vue` 点击轨迹点时调用并展示设备编号/车牌颜色/金额轴数。
- **CI 门禁（P1-8）**：`.github/workflows/flink-ci.yml` 新增 `pg-migration-gate`（postgres:18 service，
  应用 01→07 + 09 迁移 → 跑 `05_migration_verify.sql` → 跑 `TrailFittingJdbcSinkLiveIT -Dpg.live=true`）。
- **脚本修正**：`02_generate_10k.sh` 恢复 4 线程；`deploy/repro/07_swap_schema.sh` 修复 `HERE` 未定义并重放 09；
  `20/21_verify_*.py` 适配 cid uuid 与新数据动态选车牌。
