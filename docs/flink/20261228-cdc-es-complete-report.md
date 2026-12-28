# CDC 变更导致 ES 文档不完整：验证、修复与 ES/PG 多条件模糊查询实测对比

日期：2026-12-28
环境：4 vCPU / 8 GiB 沙箱；PG18 容器 `cmt-pg18`（5433，库 `traffic`，schema `jl_data01`）；Kafka `cmt-kafka`（9092）；ES 7.17.28 `cmt-es`（9200）；fee 表 1 亿行（`ods_lwzxsfsj_fee_records_01`），测试日窗口 2025-11-30 共 1,114,566 行。

## 1. 结论摘要

| 项目 | 结果 |
|---|---|
| 问题复现（修复前） | CDC 投递的 v2 事件 payload 仅含变更列投影，SearchSyncJob 按 index 写入后 ES 文档只有 `big_id / transtime / entime / fee / lastgantrytime / source_table` 等 4~6 个字段，缺失 `plate*`、`plate_color_code`、`payfee`、`discountfee` 等，页面按车牌/颜色查询失效 |
| 修复 | 1) CDC 投影与回填工具补齐 `plate_color`；2) SearchSyncJob 在写入 ES 前按主键 JDBC 整行回查并重建完整文档（`Opt2RowHydrator`）；3) `SearchDocumentMapper` 车牌颜色回退 `plate_color_code` |
| 修复后 CDC 变更验证 | UPDATE / INSERT 两条变更的 ES 文档均为整行完整字段；DELETE 行已从 ES 删除；旧文档 `update fee=fee` 触发 CDC 整行回查后 `plate_norm` 缺失数为 0 |
| 全天回填 | 2025-11-30 窗口回填 1,114,566 条，errors=0；全索引 `fee-records-v2-202511` 中 `plate_norm` 缺失 0 条、`plate_color_code` 缺失 0 条 |
| 查询对比 | 相同请求下 ES 路径 10~17 ms；PG 路径在精确车牌/颜色场景 17~250 ms。**模糊车牌场景差异显著**：ES 命中 5 / 252 / 238 条（12~15 ms），legacy PG 接口因 `t.plate = ?` 为精确匹配返回 0；若 PG 用 `LIKE '%x%'`，同样命中数但耗时 18.4s / 9.6s / 0.63s |

## 2. 问题复现与修复前证据

修复前对 2025-11-30 窗口写入的 3 个文档检查字段集合（`logs/es-before-fix.txt`）：

```
total {'value': 3, 'relation': 'eq'}
fee:395626094235369555 ['big_id', 'entime', 'fee', 'lastgantrytime', 'source_table', 'transtime']
fee:990000000000000001 ['big_id', 'fee', 'source_table', 'transtime']
fee:395626204381986900 ['big_id', 'entime', 'fee', 'lastgantrytime', 'source_table', 'transtime']
```

原因：CDC v2 事件 payload 是变更列投影（仅 big_id/时间键/变动列），SearchSyncJob 的 `EsBulkSink` 直接把 payload 当文档 `index`，导致文档缺列。

## 3. 修复内容

代码位于 `/workspace/car-monit-api/car-monit-flink/`：

| 文件 | 改动 |
|---|---|
| `flink-trail-common/.../search/SearchTables.java` | fee 表 spec 车牌颜色列由 `null` 改为 `plate_color` |
| `flink-trail-common/.../search/Opt2ProjectionSource.java` | 由 tools 包移到 common 包；fee 投影增加 `plate_color -> t.plate_color` |
| `flink-trail-common/.../search/SearchDocumentMapper.java` | `applyPlate` 的 fee 分支在车牌串无颜色后缀时回退读取 `plate_color_code` 列 |
| `flink-trail-common/.../search/Opt2RowHydrator.java` | **新增**：按主键 JDBC 整行回查（复用 Opt2 投影 + Mapper） |
| `flink-trail-search-sync/.../EsBulkSink.java` | 新增带 JDBC 参数的构造；`process()` 对非 DELETE 事件整行回查并替换 payload 为完整文档；查不到/异常时沿用原 payload；close 时关闭 hydrator |
| `flink-trail-search-sync/.../SearchSyncJob.java` | 解析并透传 `--jdbc-url/--jdbc-user/--jdbc-password/--schema` |
| `flink-trail-tools/.../EsBackfillCli.java` | 增加 `--limit`（0 不限）采样上限；`needed` 增加 `spec.colorCodeColumn()` |

设计要点：ES 写入统一走 `SearchDocumentMapper.toDocument`，CDC 增量与批量回填共用同一套字段映射，避免两条路径字段不一致。

## 4. 修复后验证

### 4.1 CDC 三条真实变更

脚本 `scripts/do_fee_mutation2.py`（`logs/fee-mutation2.json`）：
- UPDATE `big_id=990000000000000001`：fee 100→110、pay_fee 95→105、entime、plate_color 等；
- INSERT `big_id=990000000000000002`：赣TEST02 / color=1 / fee=200；
- DELETE `big_id=395626642330239131`（2025-11-30 12:00 随机行）。

CDC → Kafka → SearchSyncJob 后 ES 查询结果（`logs/es-after-fix-check.txt`）：

- `fee:990000000000000001`：`gantryid, plate_core, discountfee, plate_color_code, vehicleplate, plate_raw, fee, big_id, plate_norm, entime, payfee, transtime, plate_parse_status, source_table`（完整，fee=110、payfee=105、plate=赣TEST01）。
- `fee:990000000000000002`：字段同上并含 `dealstatus/passstate`（fee=200、payfee=190、plate=赣TEST02），说明 INSERT 也走整行回查。
- DELETE 行查询不到（ES 已删除）。

### 4.2 全量回填与旧文档补全

- 回填工具加 `plate_color` 后回填 2025-11-30 全天：`rows=1114566 errors=0 skipped(已存在)=4`（`logs/es-backfill-day.log`），写满 `fee-records-v2-202511`。
- 全索引缺失字段统计（`logs/es-after-fix-check.txt`）：
  - `plate_norm` missing = **0**
  - `plate_color_code` missing = **0**

## 5. ES 路径 vs PG 路径实测对比

两个 API 实例：9902（`TRAFFIC_QUERY_ENGINE=es`，启动就绪检测 `activeEngine=es`）；9903（`TRAFFIC_QUERY_ENGINE=legacy`，走 PG Mapper）。请求参数与页面一致：`inApplyTime1/2`、`vehicleplate`、`plateColor`、`pageNum=1&pageSize=10`，每案例 5 次取中位数（`scripts/query_compare_all.py`，结果 `query-compare/api-compare-ext.json`）。

| 用例 | ES 9902 中位耗时 / total | PG 9903 中位耗时 / total | PG 直连 SQL 等价查询（3 次中位） |
|---|---:|---:|---:|
| 时间窗 only | 16.6 ms / 10000* | 89.6 ms / 1,114,566 | 75.3 ms / 1,114,566 |
| 时间窗 + 颜色=1 | 15.8 ms / 10000* | 250.0 ms / 981,237 | 213.8 ms / 981,237 |
| 时间窗 + 完整车牌 赣CTF0PE | 11.6 ms / 2 | 17.3 ms / 2 | 8.1 ms / 2 |
| 时间窗 + 完整车牌 + 颜色=1 | 10.3 ms / 2 | 19.8 ms / 2 | 8.4 ms / 2 |
| 时间窗 + 车牌模糊 FW8F | 12.0 ms / 5 | 8.6 ms / 0 | LIKE: 18,387.1 ms / 5 |
| 时间窗 + 车牌模糊 CTF | 14.3 ms / 252 | 8.3 ms / 0 | LIKE: 9,558.9 ms / 252 |
| 时间窗 + 车牌模糊 CTF + 颜色=1 | 15.0 ms / 238 | 10.5 ms / 0 | LIKE: 631.0 ms / 238 |

\* ES API 的 `total` 受 `traffic.query.total-hits-cap=10000` 截断；用相同条件对 ES 读别名做 `_count` 的精确值分别为 1,114,566 与 981,237，与 PG 完全一致（`es_count` 字段）。

关键观察：
1. **数据完整性验证**：ES `_count` 与 PG 在全部 7 个用例上命中数逐一相等（含模糊 FW8F=5、CTF=252、CTF+颜色=238），证明回填及 CDC 修复后 ES 文档字段完整、查询口径正确。
2. **语义差异（真实缺陷/差异点）**：legacy 路径 `OdsLwzxsfsjFeeRecords01Mapper.xml` 的 `vehicleplate` 条件为 `t.plate = #{vehicleplate}` 精确匹配，而 ES 路径对 `vehicleplate` 走 `plate_norm` 包含匹配（>=2 字符）。因此同参数下 legacy 模糊查询返回 0；PG 若改为 `LIKE '%CTF%'`，在 1 天 111 万行窗口上耗时 9.6s（FW8F 为 18.4s），而 ES 仅 12~15ms，相差约 3 个数量级。
3. **性能结论**：不带车牌模糊时两引擎都在百毫秒级（ES 更稳，颜色过滤 16ms vs PG 250ms）；带模糊+多条件时 ES 稳定 10~17ms，PG 全模糊不可用（秒级到十秒级），验证了 feerecords 页面模糊查询切 ES 的必要性。

## 6. 复现方式

- 启动双 API：见 `deploy/repro/90_cdc_es_complete.sh` 第 1 段（9902 加 `TRAFFIC_QUERY_ENGINE=es`，9903 为 `legacy`）。
- 变更脚本：`scripts/do_fee_mutation2.py`（对 fee 做 UPDATE/INSERT/DELETE 并记录前后快照）。
- 回填：`EsBackfillCli --from=2025-11-30 --to=2025-12-01 --table=fee --limit=0 --jdbc-url=... --jdbc-user=postgres --jdbc-password=... --schema=jl_data01`（classpath `/tmp/tools.cp`，日志 `logs/es-backfill-day.log`）。
- 查询对比：`/usr/bin/python3 scripts/query_compare_all.py`（原始单脚本 `query_compare.py` 输出 `query-compare/api-compare.json`）。
- 完整证据目录：`/workspace/evidence/20261228-cdc-es-complete/`（`logs/`、`scripts/`、`query-compare/`）。

## 7. 当前服务状态

- 容器：`cmt-pg18`、`redis-single`、`redis-cluster-7000/7001/7002`、`cmt-kafka`、`cmt-es` 运行中。
- API：9902（es）、9903（legacy）运行中，供复核查询。
- CDC 采集进程与 SearchSyncJob 因沙箱中途休眠已退出；其验证结果与日志已完整落盘（`logs/cdc-capture.log`、`logs/search-sync-job.log`），需要继续增量验证时按 `deploy/repro/90_cdc_es_complete.sh` 重启即可。
