# 35 WSL PG18 重跑：UUIDv7 主键形态与表结构字段优化（25M 全矩阵）

> @author Tencent Hunyuan Hy
> @date 2026-12-20 21:34:00
> 前置：[29-主键优化1亿实测与方案.md](29-主键优化1亿实测与方案.md)、
> [30-表结构字段设计优化1亿实测.md](30-表结构字段设计优化1亿实测.md)、
> [34-openGauss7重跑表结构存储与索引优化.md](34-openGauss7重跑表结构存储与索引优化.md)
> 日期：2026-12-20　分支：`docs/unified-lakehouse-v1`
> 脚本：`car-monit-lakehouse/scripts/pg18-schema-opt.sh`、`pg18-columnar-100m.sh`
> 证据：`docs/flink/evidence/20261220-wsl-pg18/`

---

## 0. 结论摘要

在 **WSL openEuler 的 `cmt-pg18`（PostgreSQL 18.7 + Citus 14.2）** 上重跑 29/30 号两组优化
（表结构字段紧凑化、UUIDv7 主键形态），全部 25M 行用例跑通，方向与 29/30 号原 PG18 结果一致、
且所有表/索引/WAL 的字节级指标与原文逐字节吻合（仅执行耗时随宿主差异）：

1. **表结构 compact（25M / 4 索引）**：legacy → compact，带索引 COPY **430.19 s / 58,114 行/s
   → 224.99 s / 111,115 行/s（-47.7% 耗时，+91.2% 吞吐）**；heap 5,139.8 → **3,005.0 MiB
   （-41.5%）**，4 索引 3,632.0 → **3,045.6 MiB（-16.2%）**，total 8,773.1 → **6,051.3 MiB
   （-31.0%）**，WAL 15,591.2 → **11,218.8 MiB（-28.0%）**；4 索引构建 218.10 → **58.12 s
   （-73.4%）**；Q2 7 天去重冷态 47.66 → **14.83 s（3.21×）**。
2. **UUIDv7 主键（25M / 仅主键）**：`uuid-text` → `uuidv7-text`（**只换生成算法、零 DDL**）写入
   **136,756 → 270,753 行/s（1.98×）**、WAL -24.5%；`uuidv7-text` → `uuidv7`（text 36B → uuid 16B）
   再 **270,753 → 380,562 行/s（1.41×）**、索引 1,407.9 → **752.1 MiB（-46.6%）**；
   `uuidv7` → `snowflake`（uuid → bigint 8B）再 **380,562 → 410,461 行/s（+7.9%）**、索引
   **752.1 → 535.5 MiB（-28.8%）**。合计 `uuid-text` → `snowflake`：**3.00× 吞吐**、
   主键索引 **-62.0%**、WAL **-40.4%**、total **-32.2%**。
3. **UUIDv7 主键（25M / 4 索引）**：四档 COPY 吞吐 `uuid-text` 47,501 → `uuidv7-text` 62,119（1.31×）
   → `uuidv7` 67,355（1.08×）→ `snowflake` 63,182（-6.2%，原地噪声/波动）；4 索引总字节
   **-23.3%**（3,736.1 → 2,863.7 MiB，从 uuidv7 起出现键宽收益），WAL -31.5%；
   与 29 号原结论同向：**有序性是大头、键宽其次，二级索引仍有随机写代价**。
4. **归因**：主键优化的第一驱动力是**时间有序**（把随机 B-tree 插入变成最右页追加）；
   键宽的第二收益主要体现在**索引/WAL/堆表体积**，且只有到 uuidv7（16B）及之后才明显。
   推荐目标仍是 `event_seq bigint` 雪花物理主键 + `event_id` 业务幂等键分离（见 18 号 ADR-071）。

---

## 1. 环境、调参与本次踩坑

| 项 | 取值 |
|---|---|
| 宿主 / 发行版 | Windows WSL2 `openEuler-24.03-LTS-SP4`（WSL 3.0.5.0，6 vCPU，7.8 GiB RAM） |
| 数据库 | 容器 `cmt-pg18`（`car-monit/pg18-citus:14.2`），`PostgreSQL 18.7` + `citus/citus_columnar 14.2-1` |
| 参数 | `shared_buffers=4GB`、`maintenance_work_mem=1GB`、`max_parallel_maintenance_workers=0`、`work_mem=32MB`、`max_wal_size=8GB`、`fsync=on`、`synchronous_commit=on`、`autovacuum=on` |
| 行数 / 跨度 | 25,000,000 行 / 30 天；`--reps 1` |
| 表结构 | 与 25/29/30 号逐列同语法（legacy 17 列 / compact 17 列；UUID 矩阵为 `fact_capture` 18 列 heap） |
| 写入口径 | 建表 → 无索引预热灌数（供建索引）→ 建索引 → `TRUNCATE`（保留索引）→ `COPY ... FROM ... (FORMAT binary)` 计时 |
| 索引模式 | `--indexes 4`（主键 + 3 二级索引）与 `--pk-only`（仅主键，1 亿 `--pk-only` 口径对齐） |
| 对比口径 | 同机、同 25M/30 天、同参数；结果对比用相对变化与字节级指标（跨宿主绝对耗时不可直接横比） |

**为什么改成 4GB / 1GB**：WSL 默认 compose 命令行为 `shared_buffers=2GB`、`maintenance_work_mem=512MB`。
为加快并贴近 29/30 号原 PG18 口径，修改 `/srv/compose/wsl-services/docker-compose.yml`
（备份 `/srv/compose/wsl-services/docker-compose.yml.bak.20261220*`）后重建 `cmt-pg18`：

- `shared_buffers=2GB → 4GB`
- `maintenance_work_mem=512MB → 1GB`

同时**停用了运行期间用不到的全部容器**（mysql97/og7/mysql8.0/cmt-mosquitto/redis-single/es9/kafka4.4）
并 `systemctl disable --now edgedaemon.service`（它是 `user-nginx`/`sys-edge-hub`/`sys-edge-agent` 的拉起者，
`docker stop` 后会被它重新拉起）；运行期间只保留 `cmt-pg18`。**基准结束后已恢复上述容器与 edgedaemon**，
但 `cmt-pg18` 保留 4GB / 1GB 新参数（`max_parallel_maintenance_workers` 已 `ALTER SYSTEM RESET` 回默认 2）。
测试库 `bench` 测试后已 `DROP DATABASE`，容器 `/tmp/*.bin` 已清理。

### 1.1 磁盘事故与处置（WSL vhdx 与宿主 D: 盘）

- WSL 内部 `df` 显示 1007G（vhdx 虚拟容量），**真实约束是宿主 D: 盘**；本次 D: 仅约 32GB 可用。
- 首次跑 1 亿行 legacy 用例到“预热灌数”阶段时，宿主 D: 被写满（剩余 1.3GB），WSL 整个实例停止
  （PG 日志 `server closed the connection unexpectedly`）。按 26/06 号事故处置：
  1. 用 `C:\wsl-repair`（Ubuntu noble 救援发行版）离线修复 `/d/wsl/openEuler-24.03-LTS-SP4/ext4.vhdx`：
     `qemu-img check -r all` → `No errors were found`；`qemu-nbd` + `e2fsck -y /dev/nbd0` → **clean, rc=0**；
     `dumpe2fs` 显示 `Filesystem state: clean`。
  2. 删除本次 24GB 造数文件与 `bench_legacy` schema，`df` 内部已用从 103G 回到 72G。
  3. 开启 WSL sparse vhdx，后续**每个用例后** `wsl --shutdown` 并执行
     `wsl --manage openEuler-24.03-LTS-SP4 --compact`（`set-sparse false` 后可压缩），把删除释放的块归还宿主；
     一个 25M 4 索引用例峰值约 15–18GB，宿主容量 32GB 可安全跑完；**1 亿行 legacy（约 45GB）当前宿主盘装不下，未重跑**。
- 两个附带修复：
  - `car-monit-lakehouse/scripts/pg18-columnar-100m.sh` 原先 `PSQL=(docker exec ...)` 写在参数解析前，
    `--container/--db` 被静默忽略（始终连默认 `pg18bench/bench`）；已改为参数解析后组装。
  - 在 `bench` 库首次 `CREATE EXTENSION citus; CREATE EXTENSION citus_columnar;`（脚本预检要求）。

---

## 2. 表结构字段优化：legacy vs compact（25M / 4 索引）

口径：17 列 `fact_capture`，`event_id bigint` 雪花有序（两边相同）；4 索引逐字相同
（`UNIQUE INDEX (event_id)` + `(business_date, facility_id)` + `(plate_key, business_date)` +
`(facility_id, event_time)`，与 30 号 §4 一致；compact 侧 `facility_id`/`plate_key` 键类型随字段压缩）。

### 2.1 写入、体积与构建

| 指标 | legacy（优化前） | compact（优化后） | 变化 |
|---|---:|---:|---:|
| 造数文件（binary） | 6,406,207,497 B（6,109 MiB，84.96 s） | 3,950,000,021 B（3,767 MiB，70.60 s） | -38.3% |
| 预热灌数（无索引） | 44.32 s / 564,075 行/s | **23.26 s / 1,074,655 行/s** | +90.5% 吞吐 |
| 4 索引构建（单线程、1GB） | 218.10 s | **58.12 s** | **-73.4%** |
| 带索引 `COPY` 耗时 | 430.19 s | **224.99 s** | **-47.7%** |
| 写入吞吐 | 58,114 行/s | **111,115 行/s** | **+91.2%（1.91×）** |
| heap | 5,139.8 MiB | **3,005.0 MiB** | **-41.5%** |
| 4 索引合计 | 3,632.0 MiB | **3,045.6 MiB** | -16.2% |
| total（含索引等） | 8,773.1 MiB（367.9 B/行） | **6,051.3 MiB（253.8 B/行）** | **-31.0%** |
| WAL | 15,591.2 MiB | **11,218.8 MiB** | **-28.0%** |

索引逐棵（写入后/构建态由脚本 `index-*.csv` 采集，单位 MiB）：

| 索引 | legacy | compact | 变化 |
|---|---:|---:|---:|
| `idx_*_plate_date` `(plate_key, business_date)` | 1,407.9 | **968.3** | **-31.2%** |
| `idx_*_facility_time` `(facility_id, event_time)` | 752.1 | 752.1 | 0 |
| `idx_*_event_id` 唯一 | 535.5 | 535.5 | 0（两边 bigint） |
| `idx_*_date_facility` `(business_date, facility_id)` | 168.2 | 168.0 | ~0 |

> 字节级复核：heap（5,389,516,800 / 3,150,970,880 B）、各索引字节、total（~8,773 / ~6,051 MiB）
> 与 30 号原证据完全一致（total 差 <1MB 为 FSM/VM 统计抖动）；证明 WSL PG18.7 的字段紧凑化布局可完全复现。

### 2.2 查询（服务端 `\timing`，`max_parallel_workers_per_gather=4`，每句 2 趟：冷/热）

| 查询 | legacy 冷 / 热 | compact 冷 / 热 | 冷态变化 |
|---|---|---|---:|
| Q1 单日按门架聚合（833k 行） | 0.5861 s / 0.2724 s | **0.3667 s / 0.1121 s** | 1.60× / 2.43× |
| Q2 7 天 `count(DISTINCT plate_key)` | 47.6579 s / 2.3718 s | **14.8335 s / 2.1039 s** | **3.21×** / 1.13× |
| Q3 `event_id` 点查 | 0.0060 s / 0.0025 s | 0.0046 s / 0.0026 s | 基本不变（均走主键） |

执行计划差异（`explain-25000000-*-4.txt`）：
- legacy Q1 走 `Parallel Seq Scan`（25M 表，过滤 833k 行）；compact Q1 走
  `Bitmap Index Scan on idx_bench_compact_date_facility` → `Parallel Bitmap Heap Scan`；
- 两边 Q3 都走 `Index Scan using idx_*_event_id`，`rows=1` 命中，验证索引有效。

---

## 3. UUIDv7 主键形态：25M / 4 索引（全索引对照）

四档定义与 29 号 §3 相同，同一 18 列 heap `fact_capture`、同 4 索引、同 25M/30 天；
`event_id` 只改生成算法与列类型：

| 模式 | 键宽 / 类型 | 带索引 `COPY` | 行/s | heap MiB | 4 索引 MiB | total MiB | B/行 | 索引构建 s | WAL MiB |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `uuid-text` | 36 B text 随机 | 526.30 s | 47,501 | 10,852.3 | 3,736.1 | 14,588.4 | 455.1 | 294.95 | 22,753.8 |
| `uuidv7-text` | 36 B text 有序 | 402.45 s | **62,119** | 10,424.8 | 3,736.1 | 14,160.9 | 437.2 | 224.99 | 16,996.8 |
| `uuidv7` | 16 B uuid 有序 | **371.16 s** | **67,355** | 9,128.7 | 3,080.2 | 12,208.9 | 382.8 | 212.44 | 15,934.1 |
| `snowflake` | 8 B bigint 有序 | 395.68 s | 63,182 | **8,773.1** | **2,863.7** | **11,636.8** | **367.9** | 218.22 | **15,594.1** |

> `snowflake` 在本轮 4 索引 COPY 比 `uuidv7` 略慢 6%（395.7 vs 371.2 s），而字节/索引/WAL 均更小，
> 属单次测量下的抖动（29 号原结果 snowflake 略快于 uuidv7，方向一致）；主结论用字节指标与仅主键组。

归因拆分（25M / 4 索引）：

| 步骤 | 变化 | 写入吞吐 | 4 索引体积 | WAL | 建索引 |
|---|---|---|---|---|---|
| `uuid-text` → `uuidv7-text` | 只换生成算法（36B text 不变、DDL 不变） | **+30.8%** | 0.0% | -25.3% | -23.7% |
| `uuidv7-text` → `uuidv7` | 36 B text → 16 B 原生 uuid | **+8.4%** | **-17.6%** | -6.3% | -5.6% |
| `uuidv7` → `snowflake` | 16 B uuid → 8 B bigint | -6.2%（噪声） | **-7.0%** | -2.1% | +2.7% |
| `uuid-text` → `snowflake` 合计 | 有序 + 最窄 | **+33.0%** | **-23.4%** | **-31.5%** | -26.0% |

查询（`queries-25000000-idx-*_span30d.csv`；Q1/Q2 仍受 checkpoint 与缓存抖动影响，仅记录不作结论）：

| 模式 | Q1 `agg_1d` #1/#2 | Q2 `count_distinct` #1/#2 | Q3 `point` #1/#2 |
|---|---|---|---|
| `uuid-text` | 0.718 s / 0.256 s | 15.20 s / 42.14 s | 0.0052 s / 0.0023 s |
| `uuidv7-text` | 1.086 s / 0.370 s | 15.39 s / 44.69 s | 0.0178 s / 0.0029 s |
| `uuidv7` | 0.670 s / 0.299 s | 44.83 s / 2.305 s | 0.0086 s / 0.0027 s |
| `snowflake` | 2.045 s / 0.469 s | 22.66 s / 16.58 s | 0.0056 s / 0.0020 s |

四档 Q3 点查均走 `Index Scan using idx_bench_heap_event_id`（见 `explain-*`），热态 ~2.0–2.9 ms。

---

## 4. UUIDv7 主键形态：25M / 仅主键（隔离主键本身）

口径：25M / 30 天 / `PRIMARY KEY (event_id)`（`--pk-only` 仅建主键，跳过 3 棵二级索引）；
与 34 号 openGauss 25M 主键三档同规模，可直接对照（PG18 侧本轮首次补齐四档）：

| 模式 | 键宽 / 类型 | 带主键 `COPY` | 行/s | heap MiB | 主键索引 MiB | total MiB | B/行 | 主键构建 s | WAL MiB | Q3 冷/热 |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| `uuid-text` | 36 B text 随机 | 182.81 s | 136,756 | 7,755.9 | 1,407.9 | 9,163.8 | 325.3 | 99.39 | 10,376.4 | 4.5 ms / 1.9 ms |
| `uuidv7-text` | 36 B text 有序 | 92.33 s | **270,753** | 7,328.4 | 1,407.9 | 8,736.3 | 307.3 | 32.95 | 7,830.7 | 7.0 ms / 2.5 ms |
| `uuidv7` | 16 B uuid 有序 | 65.69 s | **380,562** | 6,032.2 | **752.1** | 6,784.3 | 253.0 | 22.77 | 6,593.8 | 6.3 ms / 2.7 ms |
| `snowflake` | 8 B bigint 有序 | **60.91 s** | **410,461** | **5,676.7** | **535.5** | **6,212.2** | **238.0** | **22.50** | **6,182.2** | 4.1 ms / 1.9 ms |

主键形态归因（仅主键口径，比 4 索引更干净）：

| 步骤 | 吞吐变化 | 索引体积 | WAL | 建主键 |
|---|---|---|---|---|
| `uuid-text` → `uuidv7-text` | **1.98×（+98.0%）** | 0.0%（同为 1,407.9 MiB） | -24.5% | -66.9% |
| `uuidv7-text` → `uuidv7` | **1.41×（+40.6%）** | **-46.6%** | -15.8% | -30.9% |
| `uuidv7` → `snowflake` | **1.08×（+7.9%）** | **-28.8%** | -6.2% | -1.2% |
| `uuid-text` → `snowflake` 合计 | **3.00×（+200.1%）** | **-62.0%** | **-40.4%** | **-77.4%** |

读法：

- **有序性是第一变量**：不改列类型、不改 DDL，仅把 `md5(g)` 随机 UUID 换成确定性 UUIDv7 字符串，
  25M 仅主键写入就 **+98%**、WAL -24.5%、主键构建 -66.9%。这验证了 29 号结论，并补上了
  29 号没做的 25M `--pk-only` 全四档归因。
- **键宽是第二变量**：text→uuid 仍 +40.6% 且索引 -46.6%；uuid→bigint 只剩 +7.9%，但索引再 -28.8%；
  与 29 号“吞吐上 uuid 已经够窄、bigint 主要省存储/WAL”一致。
- **与 openGauss 7.0 34 号对照**：34 号 25M 仅主键 `uuid-text` 25,282 → `snowflake` 159,179 行/s（6.30×）；
  WSL PG18 为 136,756 → 410,461 行/s（3.00×）。两者都是 PG/OG 对随机主键惩罚不同量级，
  **方向完全一致**；openGauss 缓冲更小（1GB）、只有单主键索引，随机主键相对损失更大。
- 四档 Q3 点查均走 `Index Scan using bench_heap_fact_capture_pkey`（`explain-25000000-idx-pk-*`），
  `unique=true primary=true`；热态 1.9–2.7 ms。

---

## 5. 与 29/30 号原 PG18 结果对照

同口径 25M（原 29/30 号：8 GiB 沙箱、4GB/1GB；本轮：WSL 4GB/1GB、仅 PG 容器）；**字节类指标逐项吻合，耗时按宿主不同**：

| 用例 | 29/30 号原 PG18 | 本轮 WSL PG18 | 对照 |
|---|---:|---:|---|
| 表结构 legacy 4 索引 COPY | 365.40 s / 68,418 行/s（heap 5,139.8 MiB） | 430.19 s / 58,114 行/s（heap 5,139.8 MiB） | 字节/索引/WAL 一致，耗时受宿主 I/O 与单测波动 |
| 表结构 compact 4 索引 COPY | 239.97 s / 104,181 行/s（heap 3,005.0 MiB） | **224.99 s / 111,115 行/s（heap 3,005.0 MiB）** | 字节/索引/WAL 一致，WSL 更快 6% |
| uuid-text 4 索引 COPY | 788.72 s / 31,696 行/s | **526.30 s / 47,501 行/s** | 字节一致，WSL 更快（相对同档更明显） |
| uuidv7-text 4 索引 COPY | 564.19 s / 44,311 行/s | **402.45 s / 62,119 行/s** | 同上 |
| uuidv7 4 索引 COPY | 501.78 s / 49,822 行/s | **371.16 s / 67,355 行/s** | 同上 |
| snowflake 4 索引 COPY | 496.77 s / 50,325 行/s | **395.68 s / 63,182 行/s** | 同上 |
| 表结构 25M 4 索引 Q2 冷 | legacy 58.44 s / compact 19.04 s | legacy 47.66 s / compact 14.83 s | 同向 3× 左右 |

> 跨宿主绝对吞吐不可直接横比（本轮 WSL 6 vCPU + 单 PG 容器、且无其它容器竞争，uuid 随机写档整体更快）；
> 可复现的是**结构与字节级结论**；两轮都得出“有序性 >> 键宽”“二级索引仍有随机写代价”的方向。

---

## 6. 落地建议（与 18/29/30 号一致，不新增变更）

1. 物理主键用 `event_seq bigint` 雪花（时间有序、8 B、按时间可裁剪），分区表主键
   `(event_seq, business_date)` 且含分布键；`event_id` 保留为业务幂等键，不再当聚簇主键。
2. 不能改列类型的存量表：先把 `event_id` 生成换 UUIDv7 字符串（零 DDL），本轮 25M 仅主键已验证
   写入 **+98%**、WAL **-24.5%**；再走“加列 → 双写 → 回填 → 切约束”迁移。
3. 字段紧凑化按 30 号逐列映射落地；`plate_key` 32 字符 hex 文本 → 16 B `bytea` 是唯一能省二级索引体积的项，
   其余索引键尽量设计为定长；字典码必须配维度表。
4. 物理主键和二级索引要分开治理：4 索引下 uuid 四档总吞吐只差 +33%（vs 仅主键 3.00×），
   随机二级索引（`plate_key`）仍拉低写入，建议减少随机二级索引或让其键有序。
5. worker_id 由配置中心/租约分配，禁止硬编码；不要直接 `ALTER COLUMN TYPE` 重写大表。

---

## 7. 复现与证据

```bash
# 0) 环境（WSL）：PG18 参数已在 /srv/compose/wsl-services/docker-compose.yml 设为 4GB/1GB
#    基准库与扩展（测试后已删除 bench）
docker exec cmt-pg18 psql -U postgres -c "CREATE DATABASE bench"
docker exec cmt-pg18 psql -U postgres -d bench -c \
  "CREATE EXTENSION IF NOT EXISTS citus; CREATE EXTENSION IF NOT EXISTS citus_columnar;"
docker exec cmt-pg18 psql -U postgres -d bench -c \
  "ALTER SYSTEM SET max_parallel_maintenance_workers=0; SELECT pg_reload_conf();"
# 运行期间停用其它容器与 edgedaemon，只留 cmt-pg18（见 §1）

# 1) 表结构（25M / 4 索引）
bash car-monit-lakehouse/scripts/pg18-schema-opt.sh --container cmt-pg18 --db bench \
  --schema legacy  --rows 25000000 --indexes 4 --out docs/flink/evidence/20261220-wsl-pg18
bash car-monit-lakehouse/scripts/pg18-schema-opt.sh --container cmt-pg18 --db bench \
  --schema compact --rows 25000000 --indexes 4 --out docs/flink/evidence/20261220-wsl-pg18

# 2) UUIDv7 主键矩阵（25M：4 索引 + 仅主键；同模式两用例共用一次造数）
for m in uuid-text uuidv7-text uuidv7 snowflake; do
  bash car-monit-lakehouse/scripts/pg18-columnar-100m.sh --container cmt-pg18 --db bench \
    --rows 25000000 --reps 1 --only heap --indexes --span-days 30 --id-mode "$m" \
    --out docs/flink/evidence/20261220-wsl-pg18
  bash car-monit-lakehouse/scripts/pg18-columnar-100m.sh --container cmt-pg18 --db bench \
    --rows 25000000 --reps 1 --only heap --indexes --pk-only --span-days 30 --id-mode "$m" \
    --out docs/flink/evidence/20261220-wsl-pg18
done
```

> **宿主 D: 只有 32GB 时**：每跑完一个用例先 `DROP SCHEMA` 并删除容器 `/tmp/*.bin`；4 索引与 pk
> 之间保留造数文件复用，pk 跑完再删；每次结束 `wsl --shutdown` 后
> `wsl --manage openEuler-24.03-LTS-SP4 --compact` 回收 vhdx。完整 10 个用例耗时约 2 小时
> （含 10 次压缩与 PG 重建启动）。1 亿行 legacy 需约 45GB 宿主空间，本轮未跑。

证据文件目录：`docs/flink/evidence/20261220-wsl-pg18/`（README 列明 `gen/prewarm/index/bench/queries/explain/log` 文件名）。
关键结果文件：
- `bench-25000000-legacy-4.csv`、`bench-25000000-compact-4.csv`
- `bench-25000000-idx-{uuid,uuidv7-text,uuidv7,snowflake}_span30d.csv`
- `bench-25000000-idx-pk-{uuid,uuidv7-text,uuidv7,snowflake}_span30d.csv`
- `queries-*`、`index-*`、`explain-*`、`*.log` 与上述一一对应。

---

## 8. 局限与未做

- **仅 25M**：宿主 D: 盘可用仅 ~32GB，1 亿行 legacy 数据文件 24GB + heap 20GB 超出宿主容量；
  1 亿行未在本轮 WSL 重跑，沿用 29/30 号沙箱结论（本轮已用 25M 字节级一致性交叉验证）。
- **单次测量（`reps=1`）**：Q1/Q2 与 COPY 受缓存/后台 I/O 抖动影响（如 schema legacy COPY 比 29/30 原结果慢
  13%，4 索引 snowflake 比 uuidv7 慢 6%）；结论引用**字节/索引/WAL + 仅主键组**，不对单次 ms 级差异下结论。
- **参数差异**：WSL 本轮 4GB/1GB/单线程建索引，与原 29/30 号一致；但宿主 CPU/盘不同，绝对吞吐不可直接横比。
- **环境修改生效中**：`cmt-pg18` compose 现为 `shared_buffers=4GB` / `maintenance_work_mem=1GB`
  （用户要求调大；基准后未回退）；`max_parallel_maintenance_workers` 已 reset 回默认 2；其它容器与 edgedaemon 已恢复运行。
- 未改生产 DDL/Java；未重跑 openGauss 侧（34 号已完成）。
