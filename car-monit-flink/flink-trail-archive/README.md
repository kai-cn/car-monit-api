# flink-trail-archive（T-05）

Bronze 归档作业：**Kafka → 契约校验 → PII(HMAC/AES) → Iceberg Bronze**。权威自 `bronze_start_at` 起，append-only，位点绑 Iceberg 快照。

> 归属：A-流（[write-domains.md](../../docs/unified-platform/write-domains.md)）
> 对拍基准：[car-monit-lakehouse](../../car-monit-lakehouse/README.md)（Python/PyIceberg）

## 1. 与 Python 基座的关系

| | `car-monit-lakehouse`（Python） | 本模块（Flink） |
|---|---|---|
| 定位 | 语义基准、本地 E2E、中小规模 | 生产吞吐（目标 5 万条/s） |
| 写同一张表 | `bronze.bronze_raw_event`，26 列，字段 ID 1–26 冻结 | 同左 |
| 位点 | `snapshot_properties["lakehouse.kafka.offsets"]` | 同左，每批提交 |
| 契约 | `fastjsonschema` + `unified-contract` JCS | `unified-contract`（不另写 JCS） |
| PII | HMAC-SHA256 + AES-256-GCM（`LKE1` 格式） | 同左，二进制兼容 |

**切换不改表、不改下游**：两边产物是标准 Iceberg v2 + Parquet + zstd，Trino/StarRocks/Spark 均可读。

## 2. 构建

`unified-contract` 是根 reactor 模块，不在 `car-monit-flink` 里，所以要先装：

```bash
# JDK 21 是硬前置
export JAVA_HOME=/usr/lib/jvm/java-21-openjdk-amd64
export PATH="$JAVA_HOME/bin:$PATH"

cd <repo-root>
mvn -B -ntp -N install -DskipTests
mvn -B -ntp -pl unified-contract install -DskipTests
mvn -B -ntp -f car-monit-flink/pom.xml -pl flink-trail-archive -am package -DskipTests
```

一键验收（编译 + 37 个测试 + 跨语言对拍）：

```bash
car-monit-flink/flink-trail-archive/scripts/verify_t05.sh
```

## 3. 运行

```bash
flink run flink-trail-archive.jar \
  --kafka.bootstrap kafka:9092 \
  --kafka.topic traffic.raw.v1 \
  --kafka.group flink-trail-archive-v1 \
  --catalog.type rest \
  --catalog.uri http://iceberg-rest:8181 \
  --catalog.warehouse s3://lake/warehouse \
  --crypto.aes.keys '{"v1":"hex:<64位hex>"}' --crypto.aes.active v1 \
  --crypto.plate.keys '{"v1":"hex:<32位hex>"}' --crypto.plate.active v1 \
  --checkpoint.interval-ms 60000
```

关键配置：

| 参数 | 默认 | 说明 |
|---|---|---|
| `catalog.type` | `in-memory` | 生产 `rest`；测试 `in-memory`/`hadoop` |
| `crypto.payload.mode` | `aesgcm` | `none` 仅本地调试 |
| `contract.strict-hash` | `true` | payloadHash 不一致直接拒收（H002） |
| `archive.source` | `KAFKA` | 只允许 `KAFKA`/`REPAIR` |
| `dedupe.max-entries` | `2000000` | subtask 内 LRU，满后淘汰会漏标 |
| `dq.max-future-skew-seconds` | `300` | 超未来时间拒收（DQ-004） |

## 4. 位点恢复

启动顺序：

1. Flink checkpoint（精确一次）存在 → 用 checkpoint；
2. 否则读 Iceberg 表最近 50 个快照，找第一个带 `lakehouse.kafka.offsets` 的；
3. 都没有 → `kafka.offset-reset`（默认 `earliest`）。

存的是 **next offset**，不是最后一条的 offset。维护作业（compaction/expire）产生的快照不带位点，会被跳过。

## 5. 一致性语义

- `flush`（checkpoint 触发）时：写 Parquet → 提交 Iceberg 快照（带位点）→ 让 checkpoint 完成。
- checkpoint 失败会重放，重放产生重复行由 `is_duplicate` / `duplicate_of` 标记；**宁可重放，不可丢数**。
- 契约/DQ 拒绝的事件走侧输出 `archive-dlq`，不抛异常（抛异常会拖垮 checkpoint）。

## 6. 验收证据

| 项目 | 结果 |
|---|---|
| 单测 | 37 passed（archive）+ 112 passed（common） |
| 契约模块 | 53 passed（含 DELETE 空 payload 回归） |
| 跨语言对拍 | Python 生成的 36 条样本（12 来源 × 3）全部被 Java 接受，`payloadHash` 逐条一致 |
| 行数规则 | 同批投递 3 次 → 3 行；重复投递标记 `is_duplicate` 但**照样落行** |
| 快照位点 | `{"traffic.raw.v1":{"0":3}}`，可被 `ArchiveOffsets.fromTable` 恢复 |
| 分区 | `event_time_day` 同天合并、跨天分文件；Kafka 分区不参与 Iceberg 分区 |

证据文件由 `scripts/verify_t05.sh` 覆盖生成到 `evidence/`。

## 7. 已知边界

- **未做真实 Kafka 2 万条/s 压测**：单测覆盖语义与提交逻辑，吞吐需在真实集群按 07 容量模型跑 T12。
- **未做 2 万条表级对拍**：当前用 36 条样本做逐字段对拍；表级对拍需要 Java 写表 + PyIceberg 读表，待真实 Catalog 就绪。
- **DLQ 未接 Kafka**：侧输出已就绪，生产需接 `trail-invalid-dlq` topic。
- **去重是 subtask 内 LRU**：跨 subtask 可能漏标，与 Python 基座同语义；Silver 按 `eventId` 兜底。
- **Iceberg 1.12.0 的 `Parquet.writeData` API** 与 1.4 不同（`DataWriteBuilder`），升级需回归。

## 8. 本次发现并修复的三个真实缺陷

1. **Java 契约运行时对 DELETE 仍要求 payload 含主键**（E005），与已修复的 schema/Python 不一致 → 在 `EventValidator.checkSourceKey` 中对 DELETE 跳过主键推导，并加回归用例。
2. **Python `cli sample` 只改 `big_id`/`datauuid`**，其他来源主键（如 `FeeStationEnter.id`）未同步，且给时间型主键（`GPS.reportTime`）加后缀会破坏格式 → 改为只唯一化 `eventId`，不动 payload。
3. **Python 校验器与第 1 条同源**：`validate_events.py` 对 DELETE 仍推导主键，合法删除被判 E005，负向门禁 `e008_delete_payload` 也因此从 `E006/E007/E008` 掉成 `E007/E008` → `op` 提前取值、DELETE 跳过推导，负向期望同步修正，并补 `test_legal_delete_passes_on_both_sides`。

这三处都是跨语言对拍才会暴露的问题，已随本任务修复。
