# CDC 全链路：MySQL → Flink 2.2.1 → PG19（2026-12-09）

对应文档：`docs/flink/23-组件升级与造数性能影响.md` §9.2。

§6.1 只证明了 CDC 3.7.0-2.2「能读」（快照 2,003 行 + binlog 1 行）。本目录补的是**能写**：
同一作业把 MySQL 8.4 的 20 万行快照与后续 binlog 增量落到 PG19，测端到端行/s 并做字节级一致性校验。

## 拓扑

```text
MySQL 8.4.13 (cdcbench.t_trail, binlog ROW)
   │  mysql-cdc 3.7.0-2.2（snapshot + binlog）
   ▼
Flink 2.2.1（parallelism=2, checkpoint 10s）
   │  JDBC connector 4.1.0-2.2（batch upsert, 2000 行 / 1s）
   ▼
PG19 routechk2.cdcbench.t_trail（同构 7 列，主键 id）
```

SQL 见 `bridge.sql`（标准缓冲）/ `bridge-bigbuf.sql`（10000 行 / 200ms，用于验证瓶颈是否在 sink 缓冲）。

## 结果

| 阶段 | 规模 | 轮次 | 中位 |
|---|---|---:|---:|
| 快照（snapshot） | 200,000 行 | 25,000 / 28,571 / 33,333 / 33,333 / 33,333 行/s | **33,333 行/s** |
| 增量（5,000 行/事务） | 50,000 行 | 5,000 / 5,555 / 8,333 行/s | **5,555 行/s** |
| 增量（单事务 20,000 行） | 20,000 行 | 2,500 / 2,222 行/s | 2,361 行/s（受事务边界限制） |

- **快照 3.3 万行/s**：比主链路造数的 6,000 ev/s 高 5 倍，因为这里只写 1 张 7 列表，
  没有主链路的 8 张 ODS DELETE+INSERT + JSON 解析 + 轨迹拼接。
- **增量 5.5k 行/s**：5,000 行一个事务时最稳；把 2 万行塞进**一个**事务反而掉到 2.4k 行/s——
  CDC 要把整个事务读完才提交下游，测量窗口变成了「事务解码时间」，不是稳态吞吐。
  这也解释了为什么把 sink 缓冲从 2000/1s 调到 10000/200ms **没有提升**（2,500 → 2,222）：
  瓶颈在 binlog 侧的事务粒度，不在 JDBC 批次。
- **数据一致**：9 个校验和逐项相等（count / min / max / sum(id) / sum(lng×1e6) / sum(lat×1e6) /
  车牌字节数 / payload 字符数 / payload 字节数），中文「京A000001 / 流水-1」原样落库。
  注意第一次造数时用 `mysql -e` 未指定 charset，数据本身是 mojibake（`äº¬`），
  CDC 忠实复制了它——这反过来说明链路是字节透明的；`r2` 起改用 `--default-character-set=utf8mb4` 重造。

## 一致性校验口径

两库都用可移植表达式，避免 crc32/md5 实现差异：

```sql
-- MySQL
select concat_ws('|', count(*), min(id), max(id), sum(id), sum(round(lng*1000000)),
       sum(round(lat*1000000)), sum(length(plate_no)), sum(char_length(payload)), sum(length(payload)))
from t_trail;
-- PG19（length 语义不同，用 octet_length/char_length 对齐）
select concat_ws('|', count(*), min(id), max(id), sum(id), sum(round(lng*1000000)),
       sum(round(lat*1000000)), sum(octet_length(plate_no)), sum(char_length(payload)), sum(octet_length(payload)))
from cdcbench.t_trail;
```

## 复现

```bash
# 1) 三个 connector 放进 JM/TM 的 lib（见 versions.txt 的 jar 清单与 lineage 坑）
for c in cmt-flink-jm cmt-flink-tm; do for j in jars/*.jar; do docker cp $j $c:/opt/flink/lib/; done; done
docker restart cmt-flink-jm cmt-flink-tm

# 2) 起 SQL Gateway（gw-config.yaml 回连 cmt-flink-jm:8081）
docker run -d --name cmt-sqlgw --network cmt-bench -v $PWD/gw-config.yaml:/opt/flink/conf/config.yaml ... \
  flink:2.2.1-java21 bash -lc "/opt/flink/bin/sql-gateway.sh start-foreground"

# 3) 造 20 万行（必须指定 utf8mb4，否则中文变 mojibake）
docker exec cmt-mysql mysql --default-character-set=utf8mb4 -uroot -proot cdcbench -e "..."

# 4) 测量（快照 + 增量 + 一致性）
./measure.sh r1
INC_TOTAL=50000 INC_CHUNK=5000 ./measure.sh r4-steady
```

## 文件

| 路径 | 说明 |
|---|---|
| `bridge.sql` / `bridge-bigbuf.sql` | 作业 SQL（标准缓冲 / 大缓冲） |
| `measure.sh` | 测量脚本：复位 → 提交 → 轮询 PG 行数 → 灌增量 → 校验 |
| `out-r2/` | 单事务 2 万行，标准缓冲（2,500 行/s） |
| `out-r3-bigbuf/` | 单事务 2 万行，大缓冲（2,222 行/s，证明缓冲不是瓶颈） |
| `out-r4-steady/` `out-r5/` `out-r6/` | 5 万行 / 10 事务的稳态测量 |
| `out-r*/snapshot.csv`、`incremental.csv` | 每秒一行 `(elapsed_s, pg_rows)`，可自行重算斜率 |
| `out-r*/consistency.txt` | 两库 9 项校验和 + 中文抽样 |
| `out-r6/metrics.json` | Flink 侧 `Source.numRecordsOut` 与 `Sink.numRecordsIn`（合计 250,000，无丢无重） |
| `versions.txt` | 组件版本、jar 清单、lineage 坑 |
