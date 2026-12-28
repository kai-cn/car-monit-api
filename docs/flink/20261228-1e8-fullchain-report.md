# 1 亿造数 + 全链路实机验证报告（2026-12-28）

沙箱环境：4 vCPU（cgroup `cpu.max=400000/100000`）、8 GiB 内存上限、overlay 256G 磁盘。
PG18.7 容器 `cmt-pg18`（5433，库 `traffic`，schema `jl_data01` / `carmonit`），数据目录 `/workspace/pgdata`。

## 1. 代码与数据准备

| 项目 | 结果 |
|---|---|
| car-monit-api `docs/unified-lakehouse-v1` | HEAD `048e8477043d`，选择性拉取 992 文件（跳过 `docs/` 约 208MB 历史证据，`docs/jl_data01-26-11-30.sql` 单独拉取 28.9MB） |
| car-monit-backend `master` | HEAD `07946f97b074`，964 文件（后续补拉 `dws-worker/` 与 `scripts/v3/ops/parity/sql/{schema,seed}_carmonitdb.sql`） |
| car-monit-front-new `master` | HEAD `dedc734ef0df`，842 文件 |
| 旧任务数据清理 | 删除 `/tmp/go12611`、`/tmp/gopath`、`/tmp/venv312` 等约 900MB；`docker system prune` 回收 1.1GB；当前 `/workspace` 占用 86GB（pgdata 84GB），磁盘剩余 164GB |

DB 重建：`deploy/repro/01_rebuild_db.sh`（PG18 shim → dump → `migrate_opt2.py` → `validate_opt2.py` → `004_cutover.sql` → carmonit 01-ddl/seed → ctl/dim → Redis 夹具）。
`validate_opt2.py` 结果 **312 项通过 / 0 项失败**。

## 2. 1 亿造数（fee + fee_ext 各 1 亿行）

脚本：`100m/scripts/88_freeze_100m.sh`（与 `deploy/repro/88_freeze_100m.sh` 相同）。
方式：`wal_level=minimal` + `COPY FREEZE` 零 WAL 装载，装完再建 3 条覆盖索引 + ANALYZE。

| 指标 | 值 |
|---|---|
| fee 行数 / fee_ext 行数 | 100,000,000 / 100,000,000 |
| 数据装载耗时（两表合计 2 亿行） | 548 s（约 36.5 万行/s） |
| 建 3 条索引耗时 | 303 s |
| ANALYZE 耗时 | 8 s |
| **总耗时** | **859 s（14.3 分钟）** |
| 装载 WAL | 0.1 MB（零 WAL） |
| fee 表体积 | 堆 15 GB + 索引 11 GB = 26 GB |
| fee_ext 表体积 | 交错 51 GB + 索引 2.1 GB = 53 GB |
| 全表可见率 | 100.00%（relallvisible = relpages） |

证据：`100m/logs/{timeline,total-wal,table-sizes,pg-settings,generate-freeze,postload-indexes,analyze,disk-before,disk-after}.txt/log`。

## 3. 数据链路实机验证

### 3.1 PG 变更 → Flink CDC → Kafka
- PG 开启 `wal_level=logical`，执行 `car-monit-flink/deploy/sql/04-cdc-v2.sql`：发布 `search_sync_v2_pub`、复制槽 `car_monit_search_sync_v2`、三表 `REPLICA IDENTITY FULL`。
- `CdcCaptureMain --mode=cdc`（Debezium pgoutput）启动后对 fee 表做 4 类真实变更：2 条 UPDATE（fee/pay_fee 调整、plate 修正）、1 条 INSERT、1 条 DELETE。
- Kafka `search-sync-v2-fee` 收到 4 条 v2 契约事件（key `fee:<big_id>`，含 schemaVersion=2 / eventId / sourceSeq / payload 投影）。日志 `logs/kafka-fee-messages.txt`、`logs/fee-mutation.json`、`logs/cdc-capture.log`。

### 3.2 Kafka → SearchSyncJob → ES
- `ToolCli es-admin` 安装 3 个 v2 模板 + 14 个月索引（`logs/es-admin.log`）。
- `SearchSyncJob --topics search-sync-v2-fee`：ES 索引 `fee-records-v2-202511` 结果 3 个文档（2 个 UPDATE 更新到位、1 个 INSERT 新增、DELETE 已移除），`fee` 字段分别为 144 / 20 / 100。
- 证据：curl 查询结果与 `logs/search-sync-job.log`。

### 3.3 Kafka → Flink Archive → Iceberg Bronze
- 用 `produce_kafka.py` 向 `traffic.raw.v1` 灌入 36 条契约样本，运行 `ArchiveJob --catalog.type hadoop --catalog.warehouse file:///workspace/iceberg-warehouse`（AES/plate 密钥 HMAC+AES-GCM，来源注册表 `docs/unified-platform/appendix/D-来源注册表.json`）。
- 首次运行发现并修复真实缺陷：Iceberg 1.12 `HadoopCatalog` 实现 `Configurable`，`initialize()` 直接读 `conf`，直接 `newInstance()` 会 NPE；在 `ArchiveSink.java` 中 `setConf(new Configuration())` 后解决（反射式判断，未引入编译期 Hadoop 依赖）。
- 快照 1：`4125487993650887565`，36 行，`lakehouse.kafka.offsets={"traffic.raw.v1":{"0":36}}`。
- 再灌 36 条后重启作业：快照 2：`4674047694986538564`，72 行，offsets 续写到 72 —— 位点从快照恢复验证通过。
- 证据：`/workspace/iceberg-warehouse/bronze/bronze_raw_event/metadata/v3.metadata.json`、`logs/iceberg-archive.log`。

## 4. 三服务实机运行

| 服务 | 端口 | 验证 | 结果 |
|---|---|---|---|
| pro-business-api（JDK21） | 9902 | `20_verify_api_internal.py` | **38/38 PASS**（`services/api/api-internal-verify.json`） |
| car-monit-backend（JDK8，ruoyi-admin） | 9989 | `21_verify_backend.py` | **38/38 PASS**（`services/backend/backend-verify.json` + 两个导出 xlsx） |
| car-monit-front-new（node22 vue-cli dev server） | 8080 | `30_verify_frontend.py`（Playwright） | **15/15 PASS**（`services/frontend/frontend-verify.json` + 6 张截图） |

### 实测中发现的规模问题与脚本适配（如实记录）
1. **1 亿行下 `count(*)` 约 5.8s**，超过 backend 给列表接口的 5s 读超时（`traffic-api.list-read-timeout-ms`），`/base/feerecords/list` 返回 `code=503 数据服务暂不可用(TIMEOUT)`。本次以环境变量放宽 `TRAFFIC_API_LIST_READ_TIMEOUT_MS=20000` / `TRAFFIC_API_FLOW_EXTENDED_READ_TIMEOUT_MS=20000` 后通过；**代码默认值未改**，1 亿量级建议将列表/扩展列表读超时上调并优化 count（或改估算/游标分页）。
2. 验证脚本采样假设适配（不改产品逻辑）：
   - `21_verify_backend.py`：原用例取 `transtime` 最新行与列表首屏比对，1 亿行列表按 `big_id` 排序首屏不含该行；改为先取接口首屏行再按其 `big_id` 回查 DB 比对。
   - `30_verify_frontend.py`：dev server sockjs 长连接导致 `networkidle` 永不触发，改为 `domcontentloaded`；首次访问懒加载路由需等待 chunk 编译，超时放宽到 180s；搜索后等待列表接口返回（1 亿行 count 约 6s）；过滤 Chromium 级 `Permissions policy violation: unload` 控制台噪音；详情样例行改为本次实验插入的 `990000000000000001`。
3. 沙箱在 09:25 与 11:53 两次休眠导致容器与服务退出，数据盘 `/workspace/pgdata` 与 ES/Kafka 容器层保留，重启后数据与验证结果可复现。

## 5. 复现脚本与证据位置

- 造数：`/workspace/car-monit-api/deploy/repro/88_freeze_100m.sh`（副本 `100m/scripts/88_freeze_100m.sh`）
- DB 重建：`deploy/repro/01_rebuild_db.sh`
- 链路：`deploy/repro/50_fullchain_opt2_e2e.sh`、`51_opt2_mutation_and_es.sh`、`logs/` 内各步骤命令与日志；`scripts/do_fee_mutation.py`（本次 fee 变更脚本）；`car-monit-flink/scripts/run-link-a.sh`、`car-monit-lakehouse/scripts/produce_kafka.py`
- 三端验证：`deploy/repro/20_verify_api_internal.py`、`21_verify_backend.py`、`30_verify_frontend.py`
- 主要日志：`logs/{cdc-capture,search-sync-job,iceberg-archive,es-admin,verify_api,verify_backend,verify_frontend,api_run,backend_run,front_run}.log`

## 6. 收尾状态

- 最终 `docker ps`：cmt-pg18、redis-single、redis-cluster-700x、cmt-es、cmt-kafka 均在运行；两个验证结论不依赖 Kafka 历史消息（消息与日志已落盘证据）。
- `docker system prune` 曾清掉停止状态的 cmt-kafka 容器，已用同一参数重建（topic 历史消息不保留，仅影响现场，不影响已记录证据）。
- 当前运行服务：api 9902（404 为无根路由）、backend 9989（200）、front 8080（200）。
