# 20 - openGauss 7.0.0-LTS 造数优化与全链路重测

> 分支：`iot-flink-deepseek`　执行日期：2026-12-08 ~ 2026-12-09
> 目标库：**openGauss 7.0.0-LTS**（`docker.1ms.run/apecloud/opengauss:7.0.0`），单机容器 `cmt-og`
> ⚠️ **基线更正**：早期版本写的是「对照基线：PostgreSQL 15 + Citus columnar，
> 93,826 行/s / 191 GB / 2.8 亿行」。回查证据后确认这句话把**两个轮次混在了一起**：
> - 93,826 行/s 与 191 GB 出自 **PG 15.20 容器 + heap 行存**轮（`13`/`14`，有 `select version()` 取证），**没有列存**；
> - 「Citus columnar」是**下一轮**才引入的：PG 16.15 + citus 12.1.6（`18`/`19`/`EV-01`），
>   那一轮的 2.7 亿列存数字（308,763 行/s）**没有原始日志**。
>
> 因此本文件早期版本的「2.26× / 0.14×」对照不成立。修正后的口径审计见 **§4.2**，
> 同机同负载复测见 **§4.3**。
> 证据目录：`docs/flink/evidence/20261209-og-bench`、`20261209-og-load`、`20261209-og-adv`

本文只写**实测到的东西**：同一台机器、同一 cgroup（4 核 / 8 GiB）、同一份生成器代码，
只换存储引擎，用 A/B 三轮对照量化「openGauss 到底快多少、代价是什么、哪里会炸」。
§4.2~4.3 是 2026-12-09 追加的**基线更正**与**同口径复测**（复测机器已升级为 32 核 / 123 GiB，
绝对数不可与本文前几节的 4 核 / 8 GiB 数字混用）。

---

## 1. 环境与口径

### 1.1 硬件与配额（与上一轮完全一致）

| 项 | 值 |
|---|---|
| 沙箱 cgroup | **4 核 / 8 GiB**（`cpu.max=400000 100000`、`memory.max=8589934592`） |
| openGauss 容器 | `--memory=6g --shm-size=1g`，`max_process_memory=3GB`、`cstore_buffers=512MB` |
| 磁盘 | overlay 256 GB，装载后剩余 227 GB |
| 客户端 | PostgreSQL JDBC 42.x（openGauss 走 PG 协议，`password_encryption_type=0` 即 md5 可连） |

> **为什么不用 openGauss 官方 JDBC**：项目全部 sink 用的是 PG 驱动 + `COPY FROM STDIN`，
> 换驱动要改 4 个类的连接工厂。本轮先验证「PG 协议兼容性能撑住」，实测**全链路可用**（见 §4），
> 只有少数 SQL 语法差异需要适配（§3）。

### 1.2 建表口径

openGauss 不能直接跑 PG 版 DDL，差异集中在 4 处（详见 §3）：

| 差异 | PG 版 | openGauss 版 |
|---|---|---|
| 分区语法 | `PARTITION BY RANGE (col)` + `PARTITION OF ... FOR VALUES FROM` | `PARTITION BY RANGE (col) (PARTITION p VALUES LESS THAN (...))` |
| 分区目录 | `pg_partitioned_table` | **不存在**（只有 `pg_partition`） |
| 列存压缩 | `columnar.compression` GUC（zstd/lz4） | 建表选项 `WITH (COMPRESSION=LOW\|HIGH)`，**只有两档** |
| 列存约束 | 可建 UNIQUE（单分区内） | **不支持 UNIQUE**（`psort does not support unique indexes`）、**不支持 ON CONFLICT** |

生成脚本：`car-monit-flink/scripts/opengauss/gen-og-schema.py`，产物 `deploy/sql/og/10-columnar-tables-{low,high}.sql`、
`11-trail-table.sql`、`12-archive-table.sql`。

---

## 2. 造数性能：A/B 三轮对照

### 2.1 对比对象与公平性控制

- **A（before）**：`git worktree` 检出优化前提交 `5bac8c4` 的生成器，只打「openGauss 兼容垫片」
  （`scripts/opengauss/og-compat-shim.patch`：`lock_timeout→lockwait_timeout`、无 `pg_partitioned_table` 时跳过分区查询、
  补 `--skip-analyze`），**写入路径一行未改**。
- **B（after）**：当前 HEAD 生成器（会话参数探测缓存、`COPY` 快路径、`endCopy→COMMIT→copyIn` 复用 writer）。
- 每轮都 **DROP + 重建** 8 张列存表，装载 300 万行门架 + 每张 20 万行副表，`threads=3`，
  `commit_rows=500000`，`skip-analyze=true`。三轮交替执行（A,B,C,A,B,C,A,B,C），避免机器状态漂移。

### 2.2 结果

| 组 | 压缩 | 轮次 (r/s) | 均值 | 相对 A | 体积 (B/行) |
|---|---|---:|---:|---:|---:|
| **A** 优化前 | HIGH | 94,014 / 91,659 / 91,352 | **92,342** | 1.00× | 48.2 |
| **B** 优化后 | HIGH | 93,633 / 94,907 / 94,132 | **94,224** | **1.02×** | 48.2 |
| **C** 优化后 | LOW | 118,390 / 129,088 / 110,865 | **119,448** | **1.29×** | 100.1 |

原始数据：`evidence/20261209-og-bench/*.csv`（24 次运行明细，含失败用例）。

### 2.3 怎么读这组数据（不要夸大）

1. **代码层优化在 openGauss 上几乎没有收益（+2%）**。原因是瓶颈已经不在客户端：
   `gen-only`（只生成不写库）单线程 44.8 万行/s，端到端 9.2 万行/s，**80% 时间在服务端**。
   这与 PG 版（19 号文档 §8）的结论一致——上一版优化的是「客户端拼串与 COPY 流复用」，
   服务端解析/压缩占比更高时自然摊薄。
2. **真正的杠杆是压缩级别**：`COMPRESSION=LOW` 比 `HIGH` 快 **+27%**（119,448 vs 94,224），
   代价是体积翻倍（100.1 vs 48.2 B/行）。这是 CPU（LZ4 vs ZSTD）换 I/O 的典型权衡。
3. **本轮的「优化」主要是把 openGauss 跑通 + 选对压缩级别**，不是把代码改快。
   把 §2.2 的 1.29× 写成「代码优化成果」是错误归因。

### 2.4 被实测否定的调优（不要重复踩）

| 尝试 | 结果 | 结论 |
|---|---|---|
| `cstore_backwrite_quantity=32768` + `cstore_backwrite_max_threshold=4MB` | 96,899 r/s（+4.8%，在噪声内） | 无效，回退 |
| `synchronous_commit=off`（会话/库级） | 93,197 r/s（-0.6%） | 无效，openGauss 默认已足够 |
| `threads=4` / `threads=6` | 96,556 / 83,033 r/s | 4 线程持平，6 线程**倒退 10%**（CPU 争抢 + 列存回写锁） |
| `enable_delta_store=on` | 92,308 r/s | 无效（大批量装载不走 delta） |
| `cstore_buffers=2GB` | 94,548 r/s | 无效（1GB 已够，2GB 挤压 shared_buffers） |
| `enable_thread_pool=on` | **作业直接失败** | openGauss 线程池与 COPY 长连接不兼容，禁用 |
| `COMPRESSION=MEDIUM` / `NONE` / `ZSTD` | **建表报错** `Invalid string for "COMPRESSION" option` | 只有 LOW / HIGH 两档 |
| `max_wal_size` / `lock_timeout` | **参数不存在** | openGauss 用 `xlog_*` / `lockwait_timeout`，写错会导致**实例起不来**（§3.4） |

---

## 3. openGauss 兼容性缺陷清单（本轮实测）

> 编号接 19 号文档的 BUG-25，本轮从 **BUG-26** 起。每条都有复现命令与证据。

### 3.1 BUG-26（P1）会话参数名不兼容，造数器首个 worker 直接退出

- **现象**：`SET lock_timeout = 0` → `unrecognized configuration parameter "lock_timeout"`，
  该语句在事务中失败会把事务打成 aborted，后续 COPY 全部报 `current transaction is aborted`。
- **根因**：openGauss 对应参数叫 `lockwait_timeout`；`BulkDataGenerator.tuneForBulkLoad` 硬编码 PG 名。
- **修复**：`trySetQuietly()` 依次尝试等价参数名，全部失败只记一次 WARN
  （`BulkDataGenerator.java`，commit 见 §7）。
- **复现**：`psql -c "SET lock_timeout = 0"`。

### 3.2 BUG-27（P2）无 `pg_partitioned_table`，表结构加载刷 WARN

- **现象**：`TableSchema.queryPartitionColumn` 查 `pg_partitioned_table` 报
  `relation "pg_partitioned_table" does not exist`，每张表一条 WARN。
- **根因**：openGauss 用 Oracle 风格分区，目录是 `pg_partition`，没有 PG 10+ 的声明式分区目录。
- **修复**：启动时探测一次 `pg_class` 是否有该目录，结果按库缓存；无则分区键统一按 `null` 处理
  （`TableSchema.hasPartitionedTable`）。
- **影响**：不修也能跑（只是日志噪音），但会掩盖真正的分区缺失。

### 3.3 BUG-28（P0）列存表无索引时 DELETE 退化为全表扫描，作业假死

- **现象**：作业 RUNNING、Kafka lag 不降、ODS 表 0 行；`pg_stat_activity` 抓到单条
  `DELETE FROM ... WHERE "big_id" = $1` 持续 **14 分 45 秒**未结束（人工终止）。
- **根因**：openGauss 列存表**不能建 UNIQUE 索引**，`TableSchema` 正确判定 `ON CONFLICT=false`，
  `RawOdsJdbcSink` 落到 DELETE+INSERT 幂等路径；但表上没有 (big_id) 普通索引，
  DELETE 只能扫 2 亿行 × 42 列。PG 版靠「列存历史分区 + 行存热区 + 分区裁剪」规避，
  openGauss 版为了兼容改成了非分区单表，**失去了裁剪能力**。
- **修复**：给每张 ODS 列存表建 (主键列) 普通 btree 索引。实测 `EXPLAIN DELETE` 走
  `CStore Index Scan using ix_...`，20 万行表 DELETE 3.5 ms。
- **代价**：2 亿行建索引单线程约 **XX 分钟**（见 §3.3.1），增量 INSERT 需同步维护索引。
- **证据**：`evidence/20261209-og-adv/bug28-delete-fullscan.txt`。

#### 3.3.1 2 亿行列存表建索引实测：**不可用**

| 时刻 | 事件 |
|---|---|
| 00:36 | `CREATE INDEX ix_gantry_big_id` 发起 |
| 00:36–00:50 | 被一条跑了 **14 分 45 秒**的 `DELETE ... WHERE big_id=$1` 阻塞（ACCESS EXCLUSIVE 锁等待） |
| 00:50 | `pg_terminate_backend` 终止 DELETE，索引开始真正执行 |
| 00:52–00:57 | 数据目录 30 GB → 32 GB，正常推进 |
| 00:57 之后 | **停滞**：数据目录停在 32 GB，`pgsql_tmp` 临时文件停在 137 MB，主机 CPU `us 9.8% / id 83.0%` |
| 01:05 | 已跑 17 分 42 秒，无进展，放弃（重启实例清理） |

小表验证（20 万行列存 + btree 索引）证明**索引本身有效**：

```
EXPLAIN DELETE FROM t_idx.c WHERE big_id = 'ID12345';
   ->  Vector Delete on c
         ->  CStore Index Scan using ix_c_big_id on c
               Index Cond: ((big_id)::text = 'ID12345'::text)

DELETE ... WHERE big_id='ID12345';   -- 4.783 ms
DELETE ... WHERE big_id='ID199999';  -- 3.501 ms
（无索引，20 万行全扫）              -- 5.505 ms
```

结论：**20 万行有/无索引都是毫秒级；2 亿行建索引这一步本身不可用**（停滞原因未定位到 wait event，
openGauss 的 `pg_stat_activity` 没有 `wait_event_type/wait_event` 列）。
→ 放弃「列存 + 索引」，ODS 层改行存（§5.1）。

#### 3.3.2 替代方案：月分区列存 + 分区裁剪（SQL 层已验证）

openGauss 的分区列存**支持** btree 索引与 DELETE，关键是让 DELETE 带上分区键。

实测（`t_part.g`，300 万行，按月 4 个分区，`ORIENTATION=COLUMN COMPRESSION=LOW`）：

```
EXPLAIN DELETE FROM t_part.g WHERE big_id='ID12345'
        AND snapshottime >= '2026-12-01' AND snapshottime < '2027-01-01';
 Row Adapter
   ->  Vector Delete on g
         ->  Vector Partition Iterator
               ->  Partitioned CStore Scan on g
                     Selected Partitions:  3        -- 分区裁剪生效

DELETE ... AND snapshottime >= '2026-12-01' ...;   -- 12.094 ms
DELETE ... （同条件，另一行）                      -- 6.074 ms
DELETE ... WHERE big_id='ID12347';                 -- 17.896 ms（不带分区键）
```

对比 2 亿行非分区列存表的 **14 分 45 秒**，量级差 4 个数量级。

**代码侧已就绪**（`TableSchema`，本轮提交）：
- `queryPartitionColumn` 在无 `pg_partitioned_table` 时改查 `pg_partition`（`parttype='r'`，
  `partkey` 是分区列 attnum），能识别 openGauss 的分区键；
- `queryHotFloor` 对 openGauss 返回「当前时间 − 192h」作为可删除下界
  （与轨迹 Sink 的删除窗口一致），使 `DELETE ... AND 分区键 >= ?` 真正带上范围条件。

**未做**：2 亿行月分区列存的全链路验证（需重装 21 分钟 + 建 90 个分区）。
下一轮应按 §7.3 第 1 项补齐，这是同时拿到「压缩率」与「DML 性能」的唯一路径。

### 3.4 BUG-29（P1）时区：`timezone=UCT` + 容器无 TZ，轨迹时间整体 -8h

- **现象**：`crossmonth` 用例期望 `extime=2026-12-01 00:10:00`，实际落库 `2026-11-30 16:10:00`。
- **根因**：openGauss 默认 `timezone=UCT`（不是 UTC），Flink 容器未设 `TZ`，
  `TrailFittingJdbcSink` 用 `setTimestamp(Timestamp.from(Instant))`，PG JDBC 按 **JVM 默认时区**格式化，
  UTC 下整体偏移 -8 小时。
- **修复**：`ALTER DATABASE ruoyi SET timezone='Asia/Shanghai'` + Flink 容器 `TZ=Asia/Shanghai`
  （`deploy/docker-compose.og.yml`）。
- **为什么 PG 版没暴露**：`docker-compose.test.yml` 的 postgres 服务显式配了 `-c timezone=Asia/Shanghai` 和 `TZ`。

### 3.5 BUG-30（P2）`max_wal_size` 不存在，写错会让实例起不来

- **现象**：`gs_guc set -c "max_wal_size=8GB"` 成功写入 `postgresql.conf`，但 `gs_ctl start` 直接失败，
  日志只有一行 `FATAL: unrecognized configuration parameter "max_wal_size"`。
- **根因**：openGauss 的 WAL 参数是 `xlog_*` 系列（`xlog_max_size` 等），没有 PG 的 `max_wal_size`。
- **处置**：删除该行后正常启动。**教训**：openGauss 上改参数前先 `select name from pg_settings` 确认存在，
  不要照搬 PG 的 `postgresql.conf` 模板。

### 3.6 BUG-31（P2）`ods_raw_event_archive` 未随列存脚本创建，归档静默关闭

- **现象**：`RawOdsJdbcSink` 启动时 `archiveStmt` 初始化失败 → `archiveEnabled=false`，
  131 条对抗消息只归档 8 条，且**没有任何 ERROR**（只有一条 WARN）。
- **根因**：PG 版该表在 `02-trail-tables.sql` 里，与声明式分区混在一个文件；openGauss 整份跑不了，
  拆表时漏了它。
- **修复**：新增 `deploy/sql/og/12-archive-table.sql`。
- **顺带暴露的代码问题**：`archiveEnabled` 只在 `open()` 判定一次，表后建也不会重试——
  建议改成「首次写入失败时重试一次初始化」，否则运维补表后必须重启作业。

---

## 4. 全量装载结果（2.7 亿行）

### 4.1 结果

| 表 | 行数 | 体积 | B/行 |
|---|---:|---:|---:|
| `ods_rt_szdn_snapshot_flow_addcode`（门架） | 200,000,000 | 19 GB | 95 |
| `ods_rt_szdn_snapshot_flow_provcapture_addcode` | 10,000,000 | 1,706 MB | 171 |
| `ods_szdn_province_border_vehicle_weight_newstructure` | 10,000,000 | 1,258 MB | 126 |
| `ods_lwzxsfsj_fee_station_exit_01` | 10,000,000 | 1,214 MB | 121 |
| `ods_cxzt_fwqclls` | 10,000,000 | 971 MB | 97 |
| `ods_rt_szdn_snapshot_flow_stationcapture_addcode` | 10,000,000 | 966 MB | 97 |
| `ods_lwzxsfsj_fee_station_enter_01` | 10,000,000 | 858 MB | 86 |
| `ods_lwzxsfsj_fee_records_01` | 10,000,000 | 843 MB | 84 |
| **合计** | **270,000,000** | **≈ 27 GB** | **≈ 100** |

```
数据写入完成: 总行数=270000000, 写入耗时=1272.4s, 写入吞吐=212197 行/s（不含索引重建/ANALYZE）
批量生成完成: 并行度=3, 总行数=270000000, 耗时=1272.4s, 吞吐=212196 行/s
```

> **复核（2026-12-09）**：容器重启后重新精确 `count(*)` 门架表 = **200,000,004 行**
> （比装载时的 200,000,000 多 4 行，来自后续全链路测试写入），耗时 5.4 s；
> 9 张表 `pg_total_relation_size` 合计 **≈ 28.2 GB**（门架 20.0 GB）。
> 与上表的 27 GB / 19 GB 差异来自后续写入与统计口径（当时只累加 8 张流水表），
> 量级一致；**体积结论（≈27 GB，非 191 GB）成立**。

### 4.2 上一版基线复核：数字被拼错、口径被混用

> 本节是对本文件早期版本（以及 `09`/`06` 引用）的**更正**。原文写的是
> 「PostgreSQL 15 + Citus columnar，93,826 行/s、191 GB / 2.8 亿行 → openGauss 快 2.26×、体积 0.14×」，
> 逐条回查证据后，这个对照不成立。

| 原文表述 | 回查结果 | 证据 |
|---|---|---|
| 「PostgreSQL 15 + Citus columnar」 | **两个轮次被拼在一起**：93,826 与 191 GB 出自 **PG 15.20 容器（heap 行存）**轮；citus columnar 是下一轮 **PG 16.15 + citus 12.1.6** 才引入的 | `13 §2`、`14 §1`（`select version()` = 15.20）；`18` 首行、`19 §1`、`EV-01`（= 16.15 + citus 12.1.6） |
| 93,826 行/s 是**列存**吞吐 | 是 **heap 行存**：2.8 亿行 / 2,984.3 s / **16 线程**，且**含索引重建 20 分 32 秒 + ANALYZE 234 s**；纯写入折算约 1,518 s ≈ 18.4 万行/s | `evidence/2026-12-07-perf/gen.log:409`；`06 §18.2` |
| 191 GB 是 2.7 亿行体积 | 是 **pgdata 卷占用**，且对应 **2.54 亿行 heap** 数据集（含索引、WAL、系统表），不是表体积累加 | `08 §5.1`「合计 ≥ 2.54 亿 / pgdata 卷 191 GB」 |
| 「上一版 PG16 + 列存」= 874.5 s / 308,763 行/s / 39 GB | **无原始日志、无 checks/sizes 证据**，只存在于 `19 §5` 与提交说明，**不可复验** | `19 §5`（`evidence/` 下无对应目录） |

两条硬伤：

1. **引擎错位**：左列是行存，右列是列存，`559 B/行 vs 95 B/行` 的「压缩比 5.9×」其实是
   「heap vs 列存」的差值，不是两个列存实现的差值。同机复测（§4.3）里两边行存都是 **585 B/行**，
   PG 列存 zstd 是 **56.8 B/行** —— 拿 585 去比 95，等于把 PG 的列存能力抹掉了。
2. **线程与工作量错位**：PG 侧 16 线程且含 20 分钟索引重建，openGauss 侧 3 线程、无索引。
   把 2,984.3 s 与 1,272.4 s 相除得到的「2.26×」，主要是线程数和索引工作的差异。

### 4.3 同口径复测（本轮新增，2026-12-09）

为了给出可比较的数字，新增 `scripts/parity-bench.sh`：**同一个 jar、同一份 `--table-rows`、
同一线程数（3）、同一 CPU 亲和（`taskset -c 0-3`）、每种存储各自重建表**，
只改数据库与存储方式。原始 CSV 与 27 份运行日志见 `evidence/20261209-parity/`。

**440 万行/轮（门架 300 万 + 7 张流水表各 20 万），3 轮/组取中位数：**

| 引擎 | 存储 | 压缩 | n | 中位吞吐 | 区间 | 门架 B/行 |
|---|---|---|---:|---:|---:|---:|
| PG 16.16 | 列存 | zstd | 9 | **241,758 行/s** | 197,309 ~ 258,824 | 56.8 |
| PG 16.16 | 行存 | — | 3 | 227,979 行/s | 160,000 ~ 241,758 | 585.4 |
| openGauss 7.0 | 列存 | HIGH | 6 | **136,648 行/s** | 127,168 ~ 139,241 | **48.2** |
| openGauss 7.0 | 列存 | LOW | 6 | 184,874 行/s | 144,262 ~ 188,841 | 100.1 |
| openGauss 7.0 | 行存 | — | 3 | 72,131 行/s | 69,510 ~ 74,074 | 585.3 |

**2700 万行/轮（门架 2000 万 + 7 张流水表各 100 万），2 轮/组：**

| 引擎 | 存储 | 压缩 | 中位吞吐 | 门架 B/行 |
|---|---|---|---:|---:|
| PG 16.16 | 列存 | zstd | **321,736 行/s** | 56.8 |
| openGauss 7.0 | 列存 | HIGH | 153,020 行/s | **48.2** |
| openGauss 7.0 | 列存 | LOW | 205,998 行/s | 100.0 |

**比值（中位数，>1 表示 PG 更快）：**

| 对比 | 440 万行 | 2700 万行 |
|---|---:|---:|
| PG 列存 zstd ÷ openGauss 列存 HIGH | **1.77×** | **2.10×** |
| PG 列存 zstd ÷ openGauss 列存 LOW | 1.31× | 1.56× |
| PG 行存 ÷ openGauss 行存 | 3.16× | 未测 |
| openGauss LOW ÷ HIGH（压缩档位） | 1.35× | 1.35× |

**结论（可以下的）**：

- 同等线程、同等行数下，**PG 16 的 Citus columnar 比 openGauss 列存快 1.8~2.1 倍**，
  不是慢 2.26 倍。规模越大差距越大（440 万 1.77× → 2700 万 2.10×）。
- openGauss 列存的优势在**体积**：HIGH 档 48.2 B/行，比 PG zstd 的 56.8 B/行小 **15%**；
  代价是吞吐只有 1/1.8。LOW 档把吞吐提到 206k（2700 万行），体积翻倍到 100 B/行 ——
  这是 openGauss 侧的**真实取舍曲线**，不是「又快又小」。
- openGauss 行存（astore）的 COPY 吞吐只有 PG heap 的 **1/3.2**，这与 §5.1「行存 + 唯一索引 + 并发 COPY
  装载慢」的观察一致，属于 openGauss 的固有特性，不是本轮代码问题。

**结论（不能下的）**：

- 不能声称「openGauss 比 PG 快 2.26 倍」。那个数字来自「PG 行存 16 线程含索引」与
  「openGauss 列存 3 线程无索引」的相除。
- 不能把 2.7 亿的 212,197 行/s 与 2.8 亿的 93,826 行/s 并列：行数、线程、索引工作量、
  存储引擎四项都不同。2.7 亿 openGauss 那一轮**只有它自己是可复验的**（`evidence/20261209-og-load/full-load.log`）。
- 本节的绝对数字来自 32 核 / 123 GiB 机器（JVM 限 4 核），与归档轮次的 4 核 / 8 GiB cgroup
  不是同一规格，**不能与归档数字混用**；本节只用于同一台机器上的相对比较。

**复测可复现性（2026-12-09 12:52~13:05）**：重启两个库后按完全相同参数重跑重叠配置
（CSV `parity-rr*.csv`、日志 `logs/rr*.log`、逐组对比 `rerun.txt`，均在 `evidence/20261209-parity/`）。
5 组重叠配置的中位数偏差为 **0.0% / +1.9% / +4.4% / −4.9% / −0.2%**（均 ≤5%），
复测比值为 440 万 1.74×、2700 万 2.00×，与首测 1.77× / 2.10× 的方向与量级一致。
**结论可复现**：同等条件下 PG 列存快 1.7~2.1 倍，不是 openGauss 快 2.26 倍。

---

## 5. 全链路重测

### 5.1 为什么要另建行存 schema `jl_oltp`

2.7 亿列存数据集保留在 `jl_data01`，用于验证**造数吞吐**与**大范围聚合**；
但列存表不能建唯一索引（§3.3），`RawOdsJdbcSink` 的幂等 DELETE 会全表扫描。
因此全链路与对抗测试跑在**行存 schema `jl_oltp`** 上：

| schema | 存储 | 行数 | 用途 |
|---|---|---:|---|
| `jl_data01` | 列存 LOW | 2.7 亿 | 造数吞吐、聚合查询、体积对比 |
| `jl_oltp` | 行存 + 唯一索引 | 1,200 万（门架 1,020 万 + 收费 180 万） | 全链路 DML、对抗用例 |

行存装载实测：3 线程并发 COPY 同一张表时，唯一索引维护导致锁竞争，
3 分钟只推进 16 万个行程（约 4 万行/s，仅为列存的 1/5）；改成单表顺序写后恢复。
**这也是一个结论：openGauss 行存 + 唯一索引 + 并发 COPY 不适合大批量装载，装载期应先删索引。**

### 5.2 作业与链路

```
JobID 41ea3b89d9244810cfddf6a9cbbc772b  RUNNING  parallelism=2  checkpoint 30s
  Source: kafka-raw-source -> envelope-parser     RUNNING
  dictionary-resolve -> Sink: raw-ods-sink        RUNNING
  trail-aggregate -> Sink: trail-fitting-sink     RUNNING
  Sink: dlq-sink                                  RUNNING
checkpoint: total=3 completed=3 failed=0  异常: 无
```

启动日志确认 openGauss 分支被正确识别：

```
表结构加载 jl_oltp.ods_lwzxsfsj_fee_station_exit_01: 67 列，冲突键=big_id，分区键=null，ON CONFLICT=true
轨迹 Sink 就绪: 删除窗口=192h，冷热分界=null（null=全热区），热区上界=null
```

> 行存 + 唯一索引 → `ON CONFLICT=true`，走 `INSERT ... ON CONFLICT DO NOTHING`，
> 不再触发 §3.3 的 DELETE 全表扫描。

### 5.3 查询性能：列存 vs 行存（同一实例）

| 查询 | 列存 2 亿（jl_data01） | 行存 1000 万（jl_oltp） | 说明 |
|---|---:|---:|---|
| 按天 `count(*)` | 3,487 ms（222 万行） | 3,782 ms（11 万行） | 折算每行，列存快约 20 倍 |
| 车牌+时间 `count(*)` | **9,177 ms** | **2.9 ms** | 列存无 `platenumber` 索引 → 全表扫 |
| 点查 `big_id` | 12.2 ms | 0.6 ms | 行存有主键索引 |

**结论**：列存只在「大范围聚合」占优；**点查与车牌查询必须走索引**，
而 2 亿行列存表建索引不可用（§3.3.1）——这就是 ODS 层必须用行存的完整理由。
原始输出：`evidence/20261209-og-query/query-perf.txt`。

---

## 6. 对抗性测试结果

### 6.1 结果：11/11 通过

```
{"summary": {"total": 11, "failed": []}}
作业最终状态: RUNNING
```

| 用例 | 断言 | 结果 |
|---|---|---|
| `dup` | 101 条重复 → 门架 1 条、轨迹 1 条 | ✅ `ods=1, trails=1` |
| `ooo` | 乱序 4 点按时间排序 | ✅ 4 个点时间递增 |
| `old` | 一年前的数据仍入库 | ✅ 1 条轨迹 |
| `noplate` | 空车牌进 DLQ | ✅ `dlq_count=15` |
| `badjson` | 坏 JSON 进 DLQ | ✅ `dlq_count=10` |
| `legacy` | 遗留信封 INSERT 入库 | ✅ `ods=1, trails=1, envehicleid=赣Y90006` |
| `noentry` | 无入口行程 `envehicleid` 回填车牌 | ✅ `envehicleid=赣Y90007, points=4`（BUG-05 修复有效） |
| `crossmonth` | 跨月轨迹 `extime` 落 12-01 | ✅ `extime=2026-12-01 00:10:00`（**BUG-29 时区修复有效**） |
| `reopen` | 出口后 3h 再进站 → 2 条轨迹 | ✅ 2 条 cid |
| `boundary` | 12-01 00:00:00 边界不丢点 | ✅ 1 条 |
| `deleted` | `operationType=DELETE` 进 DLQ | ✅ `dlq_count=10` |

原始输出：`evidence/20261209-og-link2/adv-all.log`。

### 6.2 毒丸隔离（P0 回归）

```
{"case": "badtype", "sent": 1}   {"case": "huge", "sent": 1}
作业最终状态: RUNNING
TM 日志: 原始流水预校验拒绝（不入库）: eventId=IOTDA:GantryCapture:..., stateType=GANTRY_CAPTURE
DLQ: INVALID_PLATE 车牌非法: null
```

- `badtype`（`big_id` 非数字）在**入库前**被预校验拦下，进 DLQ，**作业不重启**。
- `huge`（900 KB `gantryname`）未导致作业失败。
- 这是 BUG-06 修复在 openGauss 上的回归确认。

### 6.3 本轮新发现的断言口径缺陷（BUG-32，P3）

`producer.py` 的 `landed` 用 `ods_raw_event_archive` 的行数当作「消息落库数」：

```
{"wait": {"landed": 24, "total_sent": 131}}
```

131 条消息只「落库」24 条，看起来像丢数据，实际是 **archive 表对 `event_id` 做了 `ON CONFLICT DO NOTHING`**，
而 `dup` 用例的 101 条消息 eventId 完全相同 → 归档只剩 1 条。各用例唯一事件数合计 26，与 24 基本吻合。

→ **断言口径应改成「按用例统计 ods/trails 行数」，不能用 archive 计数代表消费进度**。
本轮 11 个用例的通过/失败判定用的是各用例自己的 `count_ods`/`trail_rows`，不受该缺陷影响。

---

## 7. 提交与复现

### 7.1 本轮产物

| 类型 | 路径 |
|---|---|
| 造数脚本 | `car-monit-flink/scripts/opengauss/bulk-bench-og.sh`（A/B 矩阵）、`gen-og-schema.py`（列存 DDL 生成） |
| 全链路脚本 | `car-monit-flink/scripts/opengauss/link-test-og.sh` |
| 兼容垫片 | `car-monit-flink/scripts/opengauss/og-compat-shim.patch`（给优化前版本打的补丁，用于公平 A/B） |
| 建表 SQL | `deploy/sql/og/10-columnar-tables-low.sql`、`10-columnar-tables-high.sql`、`11-trail-table.sql`、`12-archive-table.sql` |
| 编排 | `deploy/docker-compose.og.yml`（Flink 内存裁剪 + TZ） |
| 证据 | `evidence/20261209-og-bench`（24 次 A/B）、`-og-load`（2.7 亿装载）、`-og-adv`（BUG-28/29 + 兼容探针）、`-og-link2`（11 用例）、`-og-poison`、`-og-query` |

### 7.2 一键复现

```bash
# 1) 起 openGauss（md5 认证 + 单机）
docker run -d --name cmt-og --memory=6g --shm-size=1g \
  -e GS_PASSWORD='Gauss@2026' -e single=1 -e instance_type=0 -e dbport=5432 \
  -p 5432:5432 -v cmt-ogdata:/var/lib/opengauss \
  docker.1ms.run/apecloud/opengauss:7.0.0

# 2) 建库建用户（openGauss 默认 sha256，PG JDBC 不支持，必须切 md5）
docker exec -u omm cmt-og bash -lc "
  gsql -d postgres -p 5432 -c \"ALTER SYSTEM SET password_encryption_type=0;\"
  gs_ctl reload -D /var/lib/opengauss/data
  gsql -d postgres -p 5432 -c \"CREATE USER gaussdb WITH PASSWORD 'Gauss@2026og' SYSADMIN;\"
  gsql -d postgres -p 5432 -c \"CREATE DATABASE ruoyi OWNER gaussdb DBCOMPATIBILITY 'PG';\"
"

# 3) 建列存表（造数用）+ 行存表（全链路用）
psql -f deploy/sql/og/10-columnar-tables-low.sql
psql -f deploy/sql/og/11-trail-table.sql
psql -f deploy/sql/og/12-archive-table.sql
sed 's/jl_data01/jl_oltp/g' deploy/sql/01-base-tables.sql | psql    # 行存 ODS

# 4) A/B 基准（3 轮交替）
./scripts/opengauss/bulk-bench-og.sh --rows 3000000 --side 200000 --threads 3 \
  --cases col-high-500k,col-low-500k --jar <基线jar> --label A-before

# 5) 全链路 + 对抗
./scripts/opengauss/link-test-og.sh --evidence docs/flink/evidence/$(date +%Y%m%d)-og-link
```

### 7.3 下一轮待办

1. **openGauss 分区列存**：用 Oracle 风格月分区重建 ODS，恢复「分区裁剪 + 局部索引」，
   这是同时满足「压缩率」与「DML 性能」的唯一路径（本轮未做，因为要重装 2.7 亿）。
2. 2 亿行列存建索引停滞的根因定位（需要 openGauss 的 wait event 或 gstack）。
3. 行存装载的索引策略：装载期 `DROP INDEX` → 装完 `CREATE INDEX`，量化收益。
4. API/ES 链路在 openGauss 上的验证（本轮只到 Kafka→Flink→openGauss→Redis 关闭）。
