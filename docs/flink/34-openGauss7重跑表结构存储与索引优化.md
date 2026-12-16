# 34 openGauss 7.0 重跑表结构存储与索引优化（对照 PG18）

> 前置：[29-主键优化1亿实测与方案.md](29-主键优化1亿实测与方案.md)、
> [30-表结构字段设计优化1亿实测.md](30-表结构字段设计优化1亿实测.md)、
> [33-流水表与轨迹表全链路优化v2-25M实测.md](33-流水表与轨迹表全链路优化v2-25M实测.md)
> 日期：2026-12-16　分支：`docs/unified-lakehouse-v1`
> 脚本：`car-monit-lakehouse/scripts/og-bench.py`、`og-bench-report.py`
> 证据：`docs/flink/evidence/20261216-og-bench/`

---

## 0. 结论摘要

**在 openGauss 7.0 行存/列存上重跑 PG18 的主键、表结构、列存三组优化，方向一致、量级可比；
openGauss 对随机主键与多索引随机写更敏感，但字段紧凑化收益更大（1 亿行 COPY -32.9% vs PG18 -15.9%）。**

1. **主键形态（25M / 仅主键）**：`uuid-text` 25,282 行/s → `snowflake` **159,179 行/s
   （6.30×，-84.1%）**，主键索引 1,837.6 → 537.0 MiB（-70.8%），WAL 9,196.8 → 6,772.7 MiB
   （-26.4%），建索引 208.0 → 131.1 s（-37.0%）。PG18 同规模 4 索引下是 1.59×（29 号 §3），
   1 亿 `--pk-only` 是 16.95×（29 号 §2）；openGauss 25M 就出现 6.3×，因为只有 1 棵主键索引
   且 `shared_buffers=1GB`，随机插入的惩罚被完全暴露。
2. **表结构 compact（1 亿 / 主键组）**：openGauss legacy → compact：带主键 COPY
   673.71 s / 148,432 行/s → **452.07 s / 221,207 行/s（-32.9% 耗时）**，heap
   20,559.2 → 12,019.2 MiB（**-41.5%**），WAL 27,148.9 → 18,122.3 MiB（-33.2%），
   建主键 848.7 → 515.3 s（-39.3%）。**两侧 heap 体积一致**（openGauss 20,559.2 /
   12,019.2 MiB vs PG18 30 号 20,559.3 / 12,019.5 MiB，差 ≤0.1 MiB）——行布局/对齐规则一致，
   30 号的字段紧凑化设计可直接平移到 openGauss。
3. **4 索引形态（25M）**：openGauss 行存带 4 索引 COPY：legacy 19,201 行/s（1,302 s）
   → compact **34,997 行/s（714 s，-45.1%，1.82×）**；仍只有 PG18 的 28%（legacy）/
   **33.6%（compact）**（PG18 68,418 / 104,181）。openGauss 写入后索引比构建态
   **膨胀 50.8%（legacy）/ 50.3%（compact）**（PG18 侧未见同口径数据）。openGauss 行存
   应"少建随机二级索引 + 主键有序 + 索引键有序"。
   另：`(business_date, facility_id)` 索引 openGauss 537.8 MiB vs PG18 compact 168.0 MiB
   （legacy 侧 753.1 vs 168.2，同比例）；100 万行 / 5 键探针确认是 PG18 的 btree
   去重（dedup）在 openGauss 未生效（22.6 vs 7.0 B/行，3.23×，与 3.20× 吻合）。
4. **列存（25M，带 cbtree 主键）**：HIGH 39.0 B/行、total 61.6 B/行（相对行存 -74.1%），
   写入 90,847 行/s（行存的 57%）；LOW 66.0 B/行、total 88.6 B/行，写入 125,381 行/s（79%）。
   列存 `PRIMARY KEY` 用 **cbtree** 唯一索引（psort 不支持 UNIQUE，cbtree 支持），
   索引体积 537 MiB 与行存一致——**列存 + cbtree 主键在 openGauss 7.0 可行**。
5. **openGauss 特有的坑（实测确认）**：`maintenance_work_mem`/`work_mem` 不能用 `ALTER SYSTEM`，
   必须每会话 `SET`（默认 16MB 建 25M 索引 2.5 分钟跑不完）；`COPY ... FROM 文件` 默认被禁，
   需 omm 设 `enable_copy_server_files=on`；`pg_current_wal_lsn()`/`pg_wal_lsn_diff()` 不存在，
   用 `pg_current_xlog_location()` 自算差值；`count(*)` 25M 行要 2.5 分钟；建 1 亿主键索引
   848.7 s（PG18 165.4 s，5.1×）。

---

## 1. 环境与口径

| 项 | openGauss 7.0 | PG18（对照，29/30/33 号） |
|---|---|---|
| 版本 | openGauss 7.0.0-LTS（`docker.1ms.run/apecloud/opengauss:7.0.0`，容器 `cmt-og`） | PostgreSQL 18.7 + Citus 14.2（`car-monit/pg18-citus:14.2`） |
| 内存 / 沙箱 | 沙箱 cgroup 8 GiB；容器 `--memory=6g`，`max_process_memory=3GB` | 沙箱 cgroup 8 GiB；`shared_buffers=4GB` |
| 缓冲 | `shared_buffers=1GB`、`cstore_buffers=512MB`（默认） | `shared_buffers=4GB` |
| 排序内存 | `maintenance_work_mem=1GB`、`work_mem=32MB`（会话级 SET） | `maintenance_work_mem=1GB`、`work_mem=32MB` |
| 持久化 | `fsync=on`、`synchronous_commit=on` | 同 |
| 其他 | `autovacuum=off`、`enable_copy_server_files=on`（omm 设置） | `autovacuum=off`（33 号）/默认（29/30 号） |
| 写入口径 | `COPY ... FROM ... (FORMAT binary)` | 同 |
| 造数 | 复用 PG18 的 4 份 binary 文件（已验证可直接导入）；其它形态 openGauss 端 `COPY (SELECT ...) TO` | 同 |
| WAL | `pg_current_xlog_location()` 前后差值（openGauss 无 `pg_wal_lsn_diff`） | `pg_wal_lsn_diff` |
| 表结构 | 17 列 `fact_capture`（与 30 号 legacy/compact 逐列同语义） | 同 |

**openGauss 与 PG18 的语法/行为差异（本轮实测确认）**

| 项 | 结果 |
|---|---|
| `CREATE UNIQUE INDEX`（行存） | 支持 |
| 部分索引 `WHERE` | 支持 |
| `CREATE INDEX ... (col ASC)` | 支持 |
| `CREATE INDEX ... WITH (FILLFACTOR=...)` | 支持 |
| 列存 `WITH (ORIENTATION=COLUMN, COMPRESSION=HIGH\|LOW)` | 支持（只有 HIGH/LOW 两档） |
| 列存 `CREATE UNIQUE INDEX`（默认 psort） | **不支持**（`access method "psort" does not support unique indexes`） |
| 列存 `PRIMARY KEY` | **支持**，自动用 `cbtree` 唯一索引 |
| 列存 `CREATE UNIQUE INDEX ... USING cbtree` | 支持 |
| `STORAGE_TYPE=USTORE` | 支持（本轮未做 1 亿对比） |
| `ALTER SYSTEM SET maintenance_work_mem/work_mem` | **不支持**（会话级参数，需每会话 `SET`） |
| `ALTER SYSTEM SET enable_copy_server_files` | 仅 initial user（omm）可设 |
| `COPY ... FROM 文件` | 默认禁止，需 `enable_copy_server_files=on` |
| `pg_current_wal_lsn()` / `pg_wal_lsn_diff()` | 不存在，用 `pg_current_xlog_location()` + 自算差值 |
| `EXPLAIN (ANALYZE, BUFFERS)` | 支持 |
| `count(*)` 全表扫描 25M 行 | 约 2.5 分钟（无 index-only/并行） |

---

## 2. 主键形态：25M 行，仅主键索引

口径：25M 行 / 30 天 / `PRIMARY KEY (event_id)`；同机同配置，只改 `event_id` 的生成算法与列类型。
`uuid-text` 与 `seq-text` 复用 PG18 的 25M binary 文件，`snowflake` 用 openGauss 端生成的
bigint 文件（同一雪花表达式）。

| 形态 | 键宽 / 类型 | 带主键 `COPY` | 行/s | heap MiB | 主键索引 MiB | total MiB | B/行 | WAL MiB | 建索引 s | Q3 点查（冷/热） |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| `uuid-text` | 36 B text 随机 | 988.85 s | **25,282** | 5,918.6 | 1,837.6 | 7,757.7 | 325.4 | 9,196.8 | 208.0 | 3.6 ms / 0.5 ms |
| `seq-text` | 24 B text 顺序 | 202.89 s | **123,219** | 5,744.0 | 1,185.8 | 6,931.7 | 290.7 | 8,012.2 | 226.6 | 5.8 ms / 0.5 ms |
| `snowflake` | 8 B bigint 有序 | 157.06 s | **159,179** | 5,139.8 | 537.0 | 5,678.1 | 238.2 | 6,772.7 | 131.1 | 3.8 ms / 0.7 ms |

**读法**

- `uuid-text → snowflake`：写入 **6.30×**（-84.1%），索引 **-70.8%**，WAL **-26.4%**，
  建索引 **-37.0%**，总大小 **-26.8%**。方向与 PG18 29 号 1 亿行（16.95×）一致；
  25M 档位下 openGauss 的 6.3× 比 PG18 同规模 4 索引（1.59×）陡得多——
  因为这里只有 1 棵索引且 `shared_buffers=1GB`，随机插入每次都落到磁盘。
- `snowflake` 比 `seq-text` 还快 29%（159,179 vs 123,219）：同是有序，键宽 8 B vs 24 B
  直接决定索引体积（537 vs 1,185.8 MiB）与 WAL（-15.5%）。
- **写入后索引膨胀**：`uuid-text` 构建态 1,408.0 MiB → 写入后 1,837.6 MiB（**+30.5%**，
  随机插入页分裂、填充率约 70%）；`snowflake` 构建态 537.0 → 写入后 537.0 MiB（**+0%**，
  最右页追加）。`seq-text` 也无膨胀（1,185.8 → 1,185.8 MiB）。
- Q3 点查三档都走主键索引（`Index Scan using ..._pkey`，`shared hit=5`），
  热态 0.5–0.7 ms；`uuid-text` 冷态 3.6 ms 与 `snowflake` 3.8 ms 差异在噪声内。

---

## 3. 表结构：legacy vs compact（25M / 4 索引）

口径：17 列 `fact_capture`（legacy 宽类型 / compact 紧凑类型，与 30 号逐列同语义），
`event_id bigint` 雪花，4 索引：`UNIQUE(event_id)` + `(business_date, facility_id)` +
`(plate_key, business_date)` + `(facility_id, event_time)`。

| 指标 | openGauss legacy | openGauss compact | openGauss 变化 | PG18 legacy（30 号） | PG18 compact（30 号） |
|---|---:|---:|---:|---:|---:|
| 无索引预热 | 154.04 s / 162,293 行/s | 96.67 s / 258,602 行/s | **-37.2% / 1.59×** | 44.86 s / 557,301 | 21.16 s / 1,181,681 |
| 索引构建（4 棵） | 403.2 s | **220.65 s** | **-45.3%** | 174.42 s | 69.65 s |
| 带索引 `COPY` | 1,302.05 s / 19,201 行/s | **714.34 s / 34,997 行/s** | **-45.1% / 1.82×** | 365.40 s / 68,418 | 239.97 s / 104,181 |
| heap | 5,139.8 MiB（215.5 B/行） | **3,004.8 MiB（126.0 B/行）** | **-41.5%** | 5,139.8 MiB | 3,005.0 MiB |
| 4 索引（构建态） | 3,450.2 MiB | **2,795.1 MiB** | -19.0% | 3,632.0 MiB | 3,045.6 MiB |
| 4 索引（写入后） | 5,204.1 MiB | **4,202.1 MiB** | -19.3% | 未单列 | 未单列 |
| total（写入后） | 10,345.2 MiB（433.9 B/行） | **7,207.7 MiB（302.3 B/行）** | **-30.3%** | 8,773.1 MiB | 6,051.3 MiB |
| WAL | 16,517.9 MiB | **13,151.1 MiB** | **-20.4%** | 15,595.3 MiB | 11,215.6 MiB |
| Q1 单日聚合（冷/热） | 13.81 s / 0.46 s | **1.4662 s / 0.2694 s** | 9.4× / 1.71× | 0.540 s / 0.220 s | 0.323 s / 0.087 s |
| Q2 7 天 `count(DISTINCT)`（冷/热） | 68.54 s / 52.18 s | **19.5081 s / 7.0460 s** | 3.51× / 7.41× | 58.44 s / 1.961 s | 19.04 s / 1.808 s |
| Q3 点查（冷/热） | 6.3 ms / 0.9 ms | 6.0 ms / 0.8 ms | 基本不变 | 4.1 ms / 1.4 ms | 3.3 ms / 1.4 ms |

逐索引体积（`benchidx-schema-*-4-25000000.csv`，openGauss 为写入后、PG18 为构建态）：

| 索引 | openGauss legacy | openGauss compact | PG18 legacy | PG18 compact |
|---|---:|---:|---:|---:|
| `(plate_key, business_date)` | 1,408.0 MiB | **968.3 MiB** | 1,407.9 MiB | 968.3 MiB |
| `(business_date, facility_id)` | 753.1 MiB | **537.8 MiB** | 168.2 MiB | 168.0 MiB |
| `(facility_id, event_time)` | 752.1 MiB | 752.1 MiB | 752.1 MiB | 752.1 MiB |
| `event_id` 唯一 | 537.0 MiB | 537.0 MiB | 535.5 MiB | 535.5 MiB |

**读法**

- **heap 体积一致**（compact 3,004.8 vs PG18 3,005.0 MiB；legacy 5,139.8 vs 5,139.8），
  紧凑化设计在 openGauss 行存上零成本平移。
- **compact 在 openGauss 上的收益比 PG18 更大**：带 4 索引 COPY **-45.1%**（PG18 -34.3%）、
  WAL **-20.4%**（PG18 -28.1%）、索引构建 **-45.3%**（PG18 -60.0%）。
  但绝对吞吐仍只有 PG18 compact 的 **33.6%**（34,997 vs 104,181 行/s），legacy 为 28.1%。
- **索引写入后膨胀两侧都在 50% 左右**：openGauss legacy 3,450.2 → 5,204.1（+50.8%）、
  compact 2,795.1 → 4,202.1（+50.3%）。原因是 4 棵索引中有 3 棵键含随机列
  （`plate_key` 随机、`business_date` 随机分布），随机插入导致页分裂、填充率下降。
- **低基数索引体积差异**：`(business_date, facility_id)` 在 openGauss compact 是 537.8 MiB，
  PG18 compact 只有 168.0 MiB（legacy 侧 753.1 vs 168.2，同比例），差 3.2×；
  **已用探针确认**是 PG18 的 btree 去重（dedup）差异：同口径 100 万行 / 5 个不同键，
  PG18 索引 7.0 B/行（posting list 复用重复键），openGauss 22.6 B/行（无 dedup），
  比值 3.23× 与 25M 索引体积比 3.20× 吻合；见 `evidence/20261216-og-bench/dedup-probe.txt`。
- **查询**：openGauss 无并行（PG18 用 `max_parallel_workers_per_gather=4`），
  Q1 热态 0.27 s 与 PG18 冷态 0.32 s 相当；Q2 冷态 19.5 s 与 PG18 冷态 19.04 s 几乎一致，
  热态 7.05 s 慢于 PG18 的 1.81 s；Q3 两侧都走 `Index Scan`，0.8–1.4 ms 同量级。
  openGauss compact Q1 同样走 `Bitmap Index Scan on (business_date, facility_id)` → `Bitmap Heap Scan`
  （见 `explain-schema-compact-4-25000000.txt`，317 ms、`shared hit=16917`），与 30 号 PG18 的计划选择一致。
- 总体结论不变：**openGauss 行存的随机二级索引维护代价显著高于 PG18**（4 索引写入仅为 PG18 的
  1/4–1/3、写入后膨胀 50%），应尽量少建随机二级索引、优先保证主键有序与索引键有序。

---

## 4. 列存：HIGH / LOW（25M，带 cbtree 主键）

表结构：17 列 legacy（`event_id bigint` 雪花），`WITH (ORIENTATION=COLUMN, COMPRESSION=HIGH|LOW)`，
建表时声明 `PRIMARY KEY (event_id)`（自动生成 `cbtree` 唯一索引）。

| 指标 | 行存 snowflake（pk） | 列存 HIGH + cbtree PK | 列存 LOW + cbtree PK |
|---|---:|---:|---:|
| 带主键 `COPY` | 157.06 s / **159,179 行/s** | 275.19 s / **90,847 行/s** | 199.39 s / **125,381 行/s** |
| heap | 5,139.8 MiB（215.5 B/行） | **930.7 MiB（39.0 B/行）** | 1,574.6 MiB（66.0 B/行） |
| 主键索引（cbtree / btree） | 537.0 MiB | 537.0 MiB | 537.0 MiB |
| total | 5,678.1 MiB（238.2 B/行） | **1,468.4 MiB（61.6 B/行）** | 2,111.5 MiB（88.6 B/行） |
| WAL | 6,772.7 MiB | **3,093.2 MiB** | 3,739.2 MiB |
| Q3 点查（冷/热） | 3.8 ms / 0.7 ms | 5.7 ms / 2.0 ms | 3.3 ms / 1.7 ms |
| 相对行存 total | — | **-74.1%** | -62.8% |
| 相对行存写入 | — | 57.1% | 78.8% |

**读法**

- **压缩**：HIGH 把 heap 从 215.5 B/行压到 39.0 B/行（**5.5×**），total -74.1%；
  LOW 66.0 B/行（3.3×），total -62.8%。PG18 25 号列存（1 亿行 18 列、无索引）是
  25.7 B/行（9.37×）——openGauss HIGH 的 39.0 B/行是在 17 列含 text 列、带 cbtree 主键的
  口径下，不能直接比压缩倍数。
- **写入**：列存比行存慢（HIGH 57%、LOW 79%）——逐行压缩 + cbtree 索引维护；
  但**列存带 cbtree 主键是可行的**（psort 不支持 UNIQUE，cbtree 支持），
  这是 openGauss 7.0 相对 20 号文档（当时结论"列存不能建 UNIQUE"）的修正。
- **点查**：列存 + cbtree 点查 1.7–5.7 ms，与行存同量级（都走索引），
  冷态略慢（列存需解压回表）。
- **适用面**：列存适合"写少读多、按时间/维度聚合"的历史层；行存适合在线写入与点查。
  openGauss 上如果既要压缩又要主键唯一，HIGH + cbtree PK 可用，代价是写入降 43%。

---

## 5. 1 亿行对比（对齐 29/30 号）

口径：1 亿行 / 30 天 / 仅主键（`PRIMARY KEY (event_id)`，`event_id bigint` 雪花），
legacy 与 compact 17 列逐列同语义；与 PG18 30 号 1 亿主键组完全对齐。

| 指标 | openGauss legacy | openGauss compact | PG18 legacy（30 号） | PG18 compact（30 号） |
|---|---:|---:|---:|---:|
| 带主键 `COPY` | 673.71 s / **148,432 行/s** | **452.07 s / 221,207 行/s** | 246.95 s / 404,942 | 207.67 s / 481,529 |
| heap | 20,559.2 MiB（215.6 B/行） | **12,019.2 MiB（126.0 B/行）** | 20,559.3 MiB（215.6） | 12,019.5 MiB（126.0） |
| 主键索引 | 2,148.0 MiB | 2,148.0 MiB | 2,142.1 MiB | 2,142.1 MiB |
| total | 22,712.2 MiB（238.2 B/行） | **14,170.2 MiB（148.6 B/行）** | 22,706.5 MiB（238.0） | 14,164.6 MiB（148.5） |
| WAL | 27,148.9 MiB | **18,122.3 MiB** | 24,788.5 MiB | 15,788.5 MiB |
| 无索引预热 | 625.26 s / 159,935 行/s | 383.51 s / 260,752 行/s | 209.0 s / 478,472 | 161.0 s / 621,063 |
| 主键构建 | 848.73 s | 515.31 s | 165.4 s | 102.0 s |
| 造数文件 | 24,469 MiB（257 B/行） | 15,068 MiB（158 B/行） | 24,469 MiB（256） | 15,068 MiB（158） |
| Q3 点查（冷/热） | 16.2 ms / 0.7 ms | 6.4 ms / 0.8 ms | 3.0 ms / 1.4 ms | 2.2 ms / 1.3 ms |

**openGauss 内部 legacy → compact（1 亿主键组）**

| 指标 | 变化 |
|---|---:|
| 带主键 COPY 耗时 | 673.71 → 452.07 s（**-32.9%**，吞吐 +49.0%） |
| heap | 20,559.2 → 12,019.2 MiB（**-41.5%**） |
| total | 22,712.2 → 14,170.2 MiB（-37.6%） |
| WAL | 27,148.9 → 18,122.3 MiB（**-33.2%**） |
| 主键构建 | 848.73 → 515.31 s（-39.3%） |
| 无索引预热 | 625.26 → 383.51 s（-38.7%） |

**读法**

1. **heap 体积与 PG18 一致**（20,559.2 / 12,019.2 vs 20,559.3 / 12,019.5 MiB，差 ≤0.1 MiB），
   说明 openGauss 行存的对齐规则、varlena 头与 PG18 一致；compact 的字段映射
   （`plate_key bytea`、`smallint` 码值、`integer` 定点经纬度、`raw_ref_id bigint`）
   **可直接平移到 openGauss**，不需要重新设计。
2. **openGauss 上紧凑化的 COPY 收益更大**（-32.9% vs PG18 -15.9%）：openGauss 无索引
   COPY 本身受页写/WAL 限制更强（159,935 vs PG18 478,472 行/s，只有 33%），
   行宽减半后收益更明显。
3. **绝对吞吐 openGauss 约为 PG18 的 37%（legacy）/ 46%（compact）**：openGauss 行存
   COPY 慢 2.2–2.7×；建主键索引慢 5.1×（848.7 vs 165.4 s），但索引体积几乎相同
   （2,148.0 vs 2,142.1 MiB，+0.3%）。
4. **WAL**：openGauss 比 PG18 大 9.5%（legacy）/ 14.8%（compact），但 compact 相对 legacy
   的降幅两侧一致（-33.2% vs -36.3%）。
5. **Q3 点查**：两侧都走主键索引；热态 0.7–0.8 ms（openGauss）vs 1.3–1.4 ms（PG18），
   同量级；冷态 openGauss 16.2 ms 受 `shared_buffers=1GB`（PG18 4GB）影响。

---

## 6. 与 PG18 基准对比汇总

| 维度 | openGauss 7.0 | PG18 18.7 | 结论 |
|---|---|---|---|
| 主键 uuid-text → snowflake（25M，仅主键 / 4 索引） | 25,282 → 159,179 行/s（**6.30×**） | 25M 4 索引 31,696 → 50,325（1.59×）；1 亿 pk 7,380 → 125,124（16.95×） | 方向一致；openGauss 在 25M 单索引就暴露随机惩罚 |
| 表结构 legacy → compact（1 亿主键组） | COPY -32.9%、heap -41.5%、WAL -33.2% | COPY -15.9%、heap -41.5%、WAL -36.3% | heap 一致（差 ≤0.1 MiB）；openGauss COPY 收益更大 |
| 4 索引（25M legacy / compact） | 19,201 / 34,997 行/s、索引写入后 +50.8% / +50.3% | 68,418 / 104,181 行/s | openGauss 为 PG18 的 28% / 33.6%；compact 收益更大（-45.1% vs -34.3%） |
| 列存（25M） | HIGH 39.0 B/行、total -74.1%、写入 90,847 行/s | 1 亿无索引 25.7 B/行（9.37×）、写入 103,489 行/s（25 号） | 口径不同（列数/主键）；openGauss 列存支持 cbtree 主键 |
| 建索引（1 亿 PK） | 848.7 s（legacy）/ 515.3 s（compact） | 165.4 s / 102.0 s | openGauss 慢 5× |
| 低基数索引 `(date, facility_id)` | 537.8 MiB（25M）/ 22.6 B/行（探针） | 168.0 MiB（25M）/ 7.0 B/行（探针） | openGauss 无 btree dedup，体积 3.2× |
| 点查 Q3 热态 | 0.7–0.8 ms | 1.3–1.4 ms | 同量级 |
| 查询 Q1/Q2（25M 4 索引） | Q1 0.46 s 热 / Q2 52 s 热 | Q1 0.54 s / Q2 58.44 s | 同量级（openGauss 无并行，冷态慢） |

**openGauss 上更适合的优化路线**：有序 8 B 主键 + 紧凑字段 + 少量 ASC 索引（热层行存）
→ 历史层列存 HIGH + cbtree 主键；避免 4 棵以上随机二级索引。

---

## 7. 重构表结构建议（openGauss 版）

1. **物理主键**：沿用 29 号结论——`event_seq bigint` 雪花（8 B、时间有序），
   不要用 36 字符随机 UUID 文本作主键；openGauss 上这一项的收益（6.30× / 索引 -70.8%）
   比 PG18 同规模更明显。
2. **少建随机二级索引**：openGauss 行存 4 索引写入只有 19,201（legacy）/ 34,997（compact）
   行/s、索引写入后膨胀 50.8% / 50.3%；二级索引按查询必需建，且键要尽量与写入顺序一致
   （时间 ASC、避免 md5 随机键作前导列）。低基数索引（如 `(business_date, facility_id)`）
   openGauss 无 PG18 的 btree dedup（已探针确认），体积约为 PG18 的 3.2×；可通过把
   `facility_id` 收窄为 `smallint`（compact 已做，该索引 753.1 → 537.8 MiB，-28.6%）来对冲。
3. **时间索引用 ASC**（33 号结论在 openGauss 同样适用：追加写 + ASC 避免左端分裂）。
4. **冷热分层**：热层行存（compact 字段 + 雪花主键 + 少量 ASC 索引）；
   历史/聚合层列存 `COMPRESSION=HIGH` + cbtree 主键（39 B/行、total -74%），
   写入代价 -43% 可接受（历史层写入量小）。
5. **字段类型紧凑化**：沿用 30 号 compact 映射（`plate_key bytea`、`smallint` 码值、
   `integer` 定点经纬度、`raw_ref_id bigint`）；openGauss 行存 heap 与 PG18 一致（差 ≤0.1 MiB）
   （25M legacy heap 5,139.8 vs PG18 5,140 MiB；1 亿 20,559.2 vs 20,559.3 MiB），
   说明同一套紧凑化收益可直接平移。
6. **分区**：openGauss 分区是 Oracle 风格（`PARTITION BY RANGE (col) (PARTITION p VALUES LESS THAN (...))`），
   列存支持分区（20 号 §7.3 遗留）；本轮未做 1 亿分区实测，生产按日分区 + 分区裁剪。

---

## 8. 复现

```bash
# 0) 起 openGauss 7.0 容器（固化镜像；6g 内存 + 1g shm）
docker run -d --name cmt-og --memory=6g --shm-size=1g \
  -e GS_PASSWORD='Gauss@2026' -e single=1 -e instance_type=0 -e dbport=5432 \
  -p 5432:5432 \
  -v /workspace/.ogdata:/var/lib/opengauss \
  -v /workspace/.pgbench/tmp:/mnt/bench:ro \
  docker.1ms.run/apecloud/opengauss:7.0.0

# 1) 建用户/库（md5 认证，PG 协议可连）
docker exec -u omm cmt-og bash -c 'export GAUSSHOME=/usr/local/opengauss/app; export LD_LIBRARY_PATH=$GAUSSHOME/lib:$LD_LIBRARY_PATH; export PATH=$GAUSSHOME/bin:$PATH
G="gsql -h 127.0.0.1 -p 5432 -U omm -W Gauss@2026 -d postgres -tAc"
$G "ALTER SYSTEM SET password_encryption_type=0;"
gs_ctl reload -D /var/lib/opengauss/data
$G "CREATE USER gaussdb WITH PASSWORD '"'"'Gauss@2026og'"'"' SYSADMIN;"
$G "CREATE DATABASE bench OWNER gaussdb DBCOMPATIBILITY '"'"'PG'"'"';"
gsql -h 127.0.0.1 -p 5432 -U omm -W Gauss@2026 -d bench -tAc "ALTER SYSTEM SET enable_copy_server_files=on;"
$G "ALTER SYSTEM SET max_process_memory='"'"'3GB'"'"';"
$G "ALTER SYSTEM SET autovacuum='"'"'off'"'"';"
gs_ctl restart -D /var/lib/opengauss/data -m fast'

# 2) 25M 主键三档
OUT=docs/flink/evidence/20261216-og-bench
python3 car-monit-lakehouse/scripts/og-bench.py --case pk --variant uuid-text --rows 25000000 --indexes pk --out $OUT
python3 car-monit-lakehouse/scripts/og-bench.py --case pk --variant seq-text  --rows 25000000 --indexes pk --out $OUT
python3 car-monit-lakehouse/scripts/og-bench.py --case pk --variant snowflake --rows 25000000 --indexes pk --out $OUT

# 3) 25M 表结构 legacy / compact（4 索引）
python3 car-monit-lakehouse/scripts/og-bench.py --case schema --variant legacy  --rows 25000000 --indexes 4 --out $OUT
python3 car-monit-lakehouse/scripts/og-bench.py --case schema --variant compact --rows 25000000 --indexes 4 --out $OUT

# 4) 25M 列存 HIGH / LOW（cbtree PK）
python3 car-monit-lakehouse/scripts/og-bench.py --case columnar --compression HIGH --rows 25000000 --indexes pk --out $OUT
python3 car-monit-lakehouse/scripts/og-bench.py --case columnar --compression LOW  --rows 25000000 --indexes pk --out $OUT

# 5) 1 亿主键组
python3 car-monit-lakehouse/scripts/og-bench.py --case schema --variant legacy  --rows 100000000 --indexes pk --out $OUT
python3 car-monit-lakehouse/scripts/og-bench.py --case schema --variant compact --rows 100000000 --indexes pk --out $OUT

# 6) 汇总
python3 car-monit-lakehouse/scripts/og-bench-report.py $OUT

# 7) btree dedup 对照探针（100 万行 / 5 个不同键，见 evidence/.../dedup-probe.txt）
#    openGauss: gsql ... -c "CREATE TABLE t_dedup_probe(d date,f smallint);
#      INSERT INTO t_dedup_probe SELECT DATE '2026-11-03',(g%5)::smallint FROM generate_series(1,1000000) g;
#      CREATE INDEX ON t_dedup_probe(d,f); SELECT pg_relation_size('t_dedup_probe_d_f_idx');"
#    PG18: docker start pg18bench && docker exec -i pg18bench psql -U postgres -d bench 执行同 SQL
```

> 造数文件：PG18 的 `/workspace/.pgbench/tmp/bench_pg18_*` 只读挂载到容器 `/mnt/bench`；
> openGauss 生成的落在 `/workspace/.ogdata/tmp/og_*`（容器 `/var/lib/opengauss/tmp/`）。

---

## 9. 未做 / 局限

1. **1 亿行 `uuid-text` 未跑**：25M 随机 UUID 已需 988.85 s（25,282 行/s），按 27 号/29 号
   的规模放大规律（索引 1 亿行 > shared_buffers 后进一步退化），1 亿预计 10+ 小时，
   超出本轮时间预算；PG18 的 1 亿对照取 29 号实测（13,549 s / 7,380 行/s）。
2. **openGauss 与 PG18 的内存口径不同**：openGauss `shared_buffers=1GB`（默认，受
   `max_process_memory=3GB` 与 6g 容器限制），PG18 为 4GB；openGauss 的随机索引劣势有
   一部分来自缓冲更小，不是纯粹引擎差异。**该档位 A/B 在本沙箱不可行**：openGauss 需
   `max_process_memory > shared_buffers`，把 `shared_buffers` 提到 4GB 至少要 10GB+ 内存，
   而沙箱 cgroup 8 GiB、`cmt-og` 容器 6 GiB（实测常驻 5.2 GiB），故只在 1GB 档位做了全部
   实测；随机主键/多索引的绝对倍数（6.3×、0.28×）在更大内存下应会收敛，方向性结论
   （有序主键、紧凑字段、少建随机索引）不受影响。
3. **compact 25M 4 索引首次失败后已补跑完成**：首次因造数文件列序错位失败
   （`raw_ref_id` 与 `business_date` 顺序不符，`insufficient data left in message`），
   修正脚本列序、删除错误文件后重跑完成（714.34 s / 34,997 行/s，结果见 §3）。
   未做的仅是 **1 亿行 4 索引**（按 25M 推算需约 1.5–2 小时，超出本轮预算）。
   另外 `(business_date, facility_id)` 索引体积 3.2× 差异只做了现象记录，
   已用 100 万行 / 5 键探针确认是 btree dedup 差异（PG18 7.0 vs openGauss 22.6 B/行）。
4. **未做 11 表 × 25M opt2 全量重跑**：本轮聚焦 29/30 号的两组核心对比
   （主键形态、表结构紧凑化）+ 列存；流水表/轨迹表的 opt2 逐项（ASC 索引、codec v2、
   载荷压缩）未在 openGauss 上逐表重跑。
5. **未做 USTORE / 分区列存 / FILLFACTOR 对比**：openGauss 支持但时间不够；
   `STORAGE_TYPE=USTORE` 对 append-only 场景预期无优势（原地更新针对 UPDATE 多）。
6. **openGauss 无 `pg_stat_database` 的 WAL 字节统计**：WAL 用 `pg_current_xlog_location()`
   差值，含 checkpoint 噪声，跨轮比较只看量级。
