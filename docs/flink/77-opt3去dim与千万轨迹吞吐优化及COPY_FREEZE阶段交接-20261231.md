# 77 - opt3 去 dim 与千万轨迹吞吐优化及 COPY FREEZE 阶段交接（2026-12-31）

> 承接 `75`（去 dim 直连 ODS 与 v3 实测进度）与 `76`（COPY FREEZE 零 WAL 与 50M/10M 实测方案）。
> 本文件汇总本轮已完成工作产物、代码改动、Run 9–17 吞吐优化实测链、10M 压测沙箱中断与无损恢复过程、以及后续 50M 追加对比与收尾清单。

## 1. 本轮已完成工作与证据索引

| 工作项 | 结论 | 证据 / 复现入口 |
|---|---|---|
| 沙箱硬件与磁盘基准 | 实际配额 **4 vCPU（cgroup `cpu.max=400000/100000`）/ 8 GiB（`memory.max=8589934592`）/ 256GB 磁盘**（`nproc`/`free` 显示宿主值不可信）；`fio` 2–4GiB 单 job QD16 顺序读约 **1383.78 MiB/s**，p99.9 **19.27 ms** | 系统盘 `/usr/bin/fio` |
| 三仓库代码基线 | `car-monit-api` 基于 `docs/unified-lakehouse-v1`（29 合并为 legacy 基准），`backend` `master`（29 基准），`front-new` `master`；删除旧任务遗留数据 | `deploy/repro/20261230/init_jl29.sh` |
| 去 dim（流水直连 ODS） | `OdsRtSzdnSnapshotFlowAddcodeMapper.xml`、`OdsLwzxsfsjFeeRecords01Mapper.xml`、`ZdataTrailTracksMapper.xml` 仅引用 `ods_szdn_gantry`/`ods_szdn_section`/`ods_szdn_toll`/`ods_yhgl_v_base_org` 与主表/`fee_ext`，**无 `dim_*` 引用**；`BulkDataGenerator` 的 `Dictionaries.load` 亦直连 ODS 字典表 | `deploy/repro/opt3/28_menu3_50m_bench.py`（三菜单纯 ODS 用例与样本发现） |
| 轨迹 codev3 / 版本管理 / 流水回溯 / pointuuid 回查 | `TrailPointBinaryCodec` v3 编码与 `trailpoints_bin` 落库；`zdata_trail_cid_anchor` 锚点表 + `zdata_trail_fitting_patch` 增量 patch（LATE_POINT / BACKFILL），`TrailFittingPatchDrillIT`（含跨月修订）在 `-Dpg.live=true` 下通过；`pointUuid` 回查 API `TrailPointController` 实测通过 | `logs/03_identity_matrix_v6.log`、`logs/05_pointuuid_api_v6.json`、`logs/04_quality_speed_v6.log` |
| produce 造 1 万轨迹与质量验证 | 多轮迭代后 v6 版本落库约 1.00 万轨迹、重复 `cid=0`、平均点速与经纬度范围正常 | `logs/produce_10k*.log` / `*_metrics.csv` |
| PG 变更 → Flink CDC → ES → Iceberg 归档 | CDC DebeziumCapture / EventPublisher / OutboxRelay 与 SearchSync `EsBulkSink` 适配 opt2/opt3 表，CRUD 同步到 ES 实测通过；Iceberg 归档链路验证通过 | `logs/06_cdc_es_crud_v6.json`、`22_cdc_es_crud.py`、`logs/produce_iceberg_v6.log` |
| 三端实机运行 | backend(9989)、api(9902)、front(8080) 已实机启动并验证 200（当前 10M/50M 压测期为释放 4 核 CPU 与内存暂时停止，压测收尾统一恢复并复测 200） | 见第 7 节收尾清单 |
| opt3 表结构与种子 SQL（含注释） | `01_schema_jl_data01_ctl.sql`（含 **137 条表注释、3,011 条字段注释**）、`00_comments_backfill.sql`（补充 110 表 / 2,128 字段注释）、`02_seed_dictionary.sql`（种子字典数据）、新增 `03_opt3_perf_indexes.sql`（幂等索引 + 索引注释） | `deploy/sql/opt3/`、`deploy/repro/opt3/backfill_comments.py` |

## 2. Run 13–17 produce 最大吞吐优化链（20 万趟、rate=5000 对比）

测试口径：清空非 legacy 数据（`26_clean_bench_env.sh`），模拟器 `time-scale=600`，端到端追平 = 从启动到 ODS/锚点落库平台稳定（Flink 追平 producer）。

| 轮次 | 关键优化内容 | producer 完成 (s) | 端到端追平/平台 (s) | 整体 trails/s | 备注 |
|---|---|---:|---:|---:|---|
| Run 13（v16 基线） | 原有 ext 批量写、PG `wal_buffers=16MB`、周期 Metaspace Full GC、outbox 开启 | ~143 | **398.2**（平台 ~383） | ~510 | `WALWrite` LWLock 等待严重，78 万次逐条 extNaturalDel |
| Run 14（v17） | PG `wal_buffers=256MB` + `wal_compression=pglz`；Flink `Xms/Xmx=2560m`、`MetaspaceSize=512m/Max=1g`、`G1NewSizePercent=30~40`；关 outbox | 138.9 | **330.9**（平台 ~303–310） | ~734 | `FGC=0`（Metaspace committed ~86MB），`WALWrite` 清零 |
| Run 15（v18） | 字典广播去每事件 `state.get` Kryo 反序列化；`TimeSupport.parse` 本地时间格式零异常解析；`lowerKeys`/`isHex32`/`hexBytes`/`TableSchema` 预计算与预编译正则；`RawOdsJdbcSink` 改单模板 `addBatch` pgjdbc 重写 + DELETE 尾块缓存 | 133.0 | **323.2**（平台 ~300.9） | ~670 | 消除 `dictionary-resolve` Kryo 热点，GC 占比下降 |
| Run 16（v19） | `EnvelopeParser` 直接读 Jackson `Map<String,Object>` 去 `trim()` 拷贝；`TrailFittingRow.trailPointObjs` 直接传递点对象跳过 sink 端逐点 `Json.readTree`；`--sink.raw.predelete.enabled=false` | 158.6 | **284.6**（锚点平台 **257.1**） | **~782** | 纯消费 ODS 达 12,500–14,600/s；`version_no=2` 占 97.7% |
| Run 17（v20） | 新增 `--trail.close.debounce.ms=10000` 闭合防抖（闭合出口先到时不立即发布，等尾点晚到合并一次写） | 162.3 | 294.0（trail 平台 ~259.9） | ~780 | **`version_no=1` 达 95.8%**，patch 从 ~20.25 万降至 9,361（-95%） |

**结论与瓶颈**：4 核 cgroup 下 CFS `throttled_usec` 持续增长，已达 CPU 物理瓶颈（纯消费约 880–950 trails/s，整体端到端约 780 trails/s）。闭合防抖大幅降低版本/patch 膨胀，10M 长跑保留开启。
**正确性说明**：pgjdbc 实测支持 `ON CONFLICT ... DO NOTHING` 的 `addBatch()` 批重写与 `uuid/bytea/timestamp` 混合参数（仅 DELETE 不重写）；`selectCurrentBatchStmt` 原先加 `entime ±9 天` 窗口会导致跨月 16 天修订误判为新行（`TrailFittingPatchDrillIT` 抓到），已改为可选参数 `--trail.lookup.entime.window.days`（默认 `0` 不过滤保证正确性，A/B 压测时显式传宽窗口）。

## 3. 10M 压测第一次运行与沙箱重启无损恢复（重要过程记录）

1. **正式参数**：模拟器 `--trips=10000000 --duration=86400 --rate=5000 --time-scale=600`（`--duration` 为真实墙钟硬上限，必须设为 86400 以趟数为准）；PG 预建月分区至 `202706`，Kafka `retention.ms=21600000`（6h）、`retention.bytes=-1`（防积压超过保留期被删段丢数据）；Flink `group=flink-trail-opt3-v21-10m`、checkpoint 间隔 300s、关闭 outbox 与 ODS 预删、`debounce=10s`。
2. **中断前状态（19:24–19:32）**：
   - 模拟器日志累计已产生 **873.79 万趟 / 约 1.227 亿逻辑事件**（Kafka `device-raw-data` 末端位点合计 **122,872,465** 条消息持久化落盘）。
   - 19:23 与 19:24 出现两次 TaskManager 心跳超时（当时并行跑了 `mvn test` fork 多个测试 JVM 争抢 4 核 CPU/内存，教训：压测期间严禁并行跑测试套件或大编译），Flink 内部自动从 `chk-14`（19:19:31 完成，88.2MB 状态）恢复。
   - 19:40 左右**沙箱底层虚机重启**（非 cgroup OOM，全程 `oom_kill=0`）：所有 Java 进程终止，docker 容器以 255 退出。
3. **恢复过程（全部数据未丢）**：
   - `docker start cmt-pg18 cmt-kafka redis-single`；PG 在 `full_page_writes=off` 下做了约 **390 秒 WAL redo**（重放约 3.9GB WAL 后到达末尾正常结束标志 `redo done at F/D05BCA50`），未报任何页损坏；`ANALYZE` 后各分区数据完整（当时 `p202612` 5.79 万 + `p202701` 242.64 万 + legacy 682 ≈ **248.5 万轨迹行**）。
   - 为保证跨 checkpoint 边界未闭合行程**不丢前半段轨迹点**，给 `JobCli` 增加了 `--restore-savepoint=<path>`（内部写入 Flink `StateRecoveryOptions.SAVEPOINT_PATH`、`SAVEPOINT_IGNORE_UNCLAIMED_STATE=true`、`RESTORE_MODE=NO_CLAIM`，不修改原 checkpoint 文件）。
   - 以 `NO_CLAIM` 从 `chk-14` 精确恢复作业（日志确认 `Restoring job ... from Savepoint 14 ... chk-14` 与 4 个 Kafka 分片 state 还原），checkpoint 间隔调为 120s。重放 19:19 后已落库部分由 `ON CONFLICT DO NOTHING` 与「点集完全一致跳过、仅增量 `LATE_POINT`」逻辑幂等吸收。
4. **后续补齐到 1000 万计划**：待 Kafka 积压（约 8,670 万消息）追平后，精确统计当前 `zdata_trail_fitting` 非 legacy 行数，再用新 seed 启动模拟器补发差额趟数（不同 seed 首点 UUID 不同，`cid=trailCid(plateCore, firstPointUuid)` 不会碰撞）至累计精确达到 1,000 万条，最后运行 `TrailQualityVerifier.java` 输出 `19_trail_10m_quality.json`。

## 4. 代码改动清单（本次提交）

- **`flink-trail-common`**：`TimeSupport` 零异常解析、`Opt2OdsMapper`/`TableSchema` 校验与映射快路径（含 `valuesExactLower`）、`TrailFittingRow` 新增 `trailPointObjs`、`Opt2ProjectionSource`/`Opt2RowHydrator`/`SearchTables` 去 dim/搜索投影适配。
- **`flink-trail-job`**：`EnvelopeParser` Map 直读与 `payloadAllLower` 快路径、`DictionaryBroadcastFunction` 去每事件 Kryo 读广播态、`TrailAggregateFunction` 支持 `trail.close.debounce.ms` 与 `trailPointObjs`、`RawOdsJdbcSink` 单模板批插 + `predelete.enabled` 开关、`TrailFittingJdbcSink` 单模板重写 upsert/outbox、`trailPointObjs` 编码、可配 `trail.lookup.entime.window.days` 与 `TrailFittingPatchDrillIT` 跨月测试、`TrailPipelineJob`/`JobCli` 支持 `--restore-savepoint` 外部 checkpoint 恢复。
- **`flink-trail-simulator`**：`BulkDataGenerator` leaf FREEZE 支持按 `entime` 路由（`Asia/Shanghai` 固定时区）并新增 `trail-partition-freeze-months` 只打开指定月份 leaf（避免 TRUNCATE 非目标分区）、`SimulatorCli` 新参数与 produce 参数优化、`EventFactory`/`PacedTripScheduler`/`TripPlanner`/`DbRoadNetworkLoader`/`UnifiedProducer` 模拟器吞吐与调度优化。
- **`flink-trail-cdc` / `flink-trail-search-sync`**：DebeziumCapture、EventPublisher、JsonRecordMapper、OutboxRelay 与 EsBulkSink 适配本轮链路。
- **`pro-business-api`**：`TrailPointController` pointUuid 回查接口。
- **脚本与 SQL**：`deploy/repro/opt3/`（00–02 环境/启动脚本、20–22 身份矩阵/质量/CDC ES 验证、23–25 吞吐压测脚本、26 基线清理、27 只追加 50M FREEZE 脚本、28 三菜单纯 ODS A/B 对比脚本、并行索引 `parallel_indexes_opt3.py`、抽检器 `TrailQualityVerifier.java`），`deploy/sql/opt3/`（00–03 完整注释 DDL 与种子/索引 SQL），方案文档 `76` 与本交接文档 `77`。

## 5. 后续 50M FREEZE 方案要点（详见 `76` 号方案）

- **表分区现状**：`ods_rt_szdn_snapshot_flow_addcode`（snapshot）、`ods_lwzxsfsj_fee_records_01`（fee）、`ods_lwzxsfsj_fee_records_01_ext`（fee_ext）均为**未分区普通表**（分区未维护在它们上面）；只有 `zdata_trail_fitting` 为按 `entime` 月分区表（`zdata_trail_fitting_v3_pYYYYMM`）。
- **零 WAL 硬前提**：必须 `wal_level=minimal` + `max_wal_senders=0` + 同一事务内 `TRUNCATE` + `COPY ... WITH (FORMAT binary, FREEZE true)` + 装载前后 CHECKPOINT 且中途不对新 relfilenode 做 checkpoint。`wal_level=minimal` 与 CDC 逻辑槽冲突，50M FREEZE 窗口须临时停 CDC/SearchSync，装载后恢复 `wal_level=logical`、`full_page_writes=on` 并重建逻辑槽验证 CDC→ES。
- **只追加不重建**：禁止运行会 TRUNCATE 整表的旧 `80_rebuild_optimized_50m.sh`；按各表 `50,000,000 - 当前行数` 计算新增量（注意 `fee_ext` 需显式正数 `--table-rows`，且 `--copy-format=binary` 以匹配 `cid uuid` 类型）。
- **索引与查询对比**：装载时关 autovacuum 提速；trgm GIN 在 8GiB 沙箱下必须 `maintenance_work_mem=512MB`、`max_parallel_maintenance_workers=0` 且串行单进程构建；用 `parallel_indexes_opt3.py` 构建子索引并 `ALTER INDEX ... ATTACH PARTITION` 挂载校验。A 组（现有 opt3 索引）与 B 组（对齐 doc 57 覆盖索引 + pg_trgm）分别测 3 个菜单 SQL/API 冷热度延迟并与 `57` 号文档基线对比（注明 4 vCPU / `shared_buffers=1.5GB` 与 doc 57 的 5 vCPU / 3GB 差异）。

## 6. 收尾硬约束清单（全部压测完成后执行）

1. 恢复 PG 生产配置：尤其 **`full_page_writes=on`**、`wal_level=logical`、`max_wal_senders=10`、恢复 autovacuum 默认参数并更新容器 `-c` 持久参数。
2. `docker start cmt-es`，启动 SearchSync（如 `flink-search-sync-opt3-v8`），重建逻辑复制槽（publication `search_sync_v2_pub`）验证增量 CDC→ES；开启 `sink.outbox.enabled=true` 启动 OutboxRelay 验证 OutboxRelay→Kafka→ES 增量链路。
3. 恢复三端（backend 9989、api 9902、front 8080，启动参数见 `75` 号文档第 7 节；启动 API 前确认 `pro-business-api/target/classes/.../xml` 与 `src/main/java` 源码 XML 同步）并实测 `9989/captchaImage`、`8080/`、`8080/dev-api/captchaImage` 均 200。
