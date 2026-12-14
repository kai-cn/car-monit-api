# 26 BRIN 与索引增量成本实测

> 日期：2026-12-14　宿主：32 vCPU / 123 GiB / overlay 盘（与 25 号文档 §8 同一台）
> 镜像：`postgres:18.7` + `citus 14.2-1` / `citus_columnar 14.2-1`
> 脚本：`car-monit-lakehouse/scripts/pg18-columnar-100m.sh`（本轮新增 `--index-ramp`、`--brin`、`--span-days`）
> 证据：`docs/flink/evidence/20261214-brin-and-index-ramp/`
> 前置：`25-PG18-1亿行列存实测.md` §8（4 个 btree 的写入/查询 A/B）

---

## 0. 结论摘要

1. **列存不支持 BRIN。** `citus_columnar 14.2` 直接拒绝：
   `ERROR: unsupported access method for the index on columnar table fact_capture`。
   25 号文档 §8.6 第 7 条"列存上可用 BRIN 替日期 btree"是**错的**，本轮改正。
2. **BRIN 的成本侧确实接近零**：1 亿行 heap 上，写入 365,540 行/s（无索引 367,310，差 0.5%），
   索引 **600 KiB**——同样支撑日期过滤的 btree 是 **555 MiB**，差 **约 900 倍**。
3. **但 BRIN 在可测规模下没被规划器选中**：86% / 14% / 3.6% 三档选择性全部走 `Parallel Seq Scan`。
   同表 A/B：14% 那档有索引 20.03 s、无索引 19.76 s（**差 1%**，等于没影响）；
   强制 `enable_seqscan=off` 后才显出 **2.4×**（8.16 s）。
   把 `random_page_cost` 调到 1.1 也不改变选择——**表能进内存时，顺序扫就是更便宜的**。
4. **最贵的索引不是 `event_id`，是 `(plate_key, business_date)`**：10M 阶梯里，
   加它让写入从 163,514 掉到 85,478 行/s（**-48%**），单棵占索引空间的 45%。
   要优化写入，砍这棵比换 BRIN 有效得多。
5. **覆盖索引 `(business_date, facility_id)` 值这个价**：30 天分布、单日 3.3% 选择性下，
   Q1 从 0.53 s（无索引）→ **0.10 s**（5.3×），点查从 0.40 s → **1.7 ms**（235×）。
   代价是写入 9.8× 变慢（515,173 → 52,366 行/s）。
6. **顺带复现了 `citus_columnar` 的统计缺陷**：1 亿行列存 `ANALYZE` 后
   `reltuples` 报 10.46 亿（高估 **10.46×**），1000 万行只高估 1.076×。
   优化器看到的是"10 倍大的表"，再好用的索引也可能不被选中（§4.4）。

---

## 1. 为什么要做这一轮

25 号文档 §8.6 第 7 条写了：

> `(facility_id, event_time)` 与 `(business_date, facility_id)` 功能重叠，append-only 表上
> 后者可用 **BRIN** 替代（索引体积约为 btree 的 1/1000，写入几乎零代价）。本轮没测 BRIN。

这条是**推断**，不是实测。而且它混了两件事：
"BRIN 很便宜"（大概率成立）和"BRIN 能替代 btree 的查询能力"（不一定）。
如果不测就写进生产建议，最可能的结局是：索引换成 BRIN、写入确实快了，
**查询悄悄退化成全表扫**，而没人发现——因为没有人会去比对执行计划。

另外，25 号文档里"4 个索引一起量"只能得出"总共掉了 35 倍"，
**不知道哪一棵最贵**。不知道这个，就不知道该砍谁。

---

## 2. 方法

### 2.1 索引增量阶梯（`--index-ramp`）

同一张表，从无索引开始，**每次只加一个索引**，`TRUNCATE` 后重灌一遍计时。
每步只比上一步多一棵 B-tree，**差值就是这棵树的边际写入代价**。

顺序按生产实际（幂等键 → 车牌轨迹 → 门架分页 → 日期聚合），越靠后测到的代价越大
（前面几棵也在维护）。这是刻意的：生产是逐步加索引，不是一次加满。

最后一步把日期 btree **换成** BRIN，直接对比"同样支撑 Q1，两棵树差多少"。

| 项 | 值 |
|---|---|
| 行数 | 10,000,000（单轮 20~215 s，全阶梯 27 分钟） |
| 数据 | 与 1 亿行同一套造数公式，271 B/行，2,590 MiB |
| 参数 | `shared_buffers=2GB`、`maintenance_work_mem=4GB`、`autovacuum=off`、`fsync=on` |
| 每步 | 建索引 → `TRUNCATE`（保留索引）→ `CHECKPOINT` → 计时 `COPY FROM` |

### 2.2 30 天分布（`--span-days 30`）

造数公式原本"想"覆盖 30 天，实际跨度 = `ROWS/1000` 秒：1 亿行只有 1.16 天。
于是"单日聚合"命中 **86%** 的行，选择性完全失真——这是 25 号文档 §8.7 的勘误，
但那一轮只能"承认失真"，不能"消除失真"。

本轮给脚本加了 `--span-days N`：把 `event_time` 均匀铺到 N 天，
单日选择性变成 `1/N`。**默认不开**（保持与历史证据可比），开了以后数据文件名与输出后缀
都带 `_span30d`，不会覆盖旧证据。

> 实现细节：`event_time = base + (g * SPAN_SEC / ROWS)`。当 `SPAN_SEC = ROWS/1000` 时
> 与旧公式 `base + g/1000` **逐行相同**，所以默认路径的数据分布没有任何变化。

### 2.3 三配置查询对比

10M 行 × 30 天（单日 333k 行 = 3.3%），三种索引配置各跑一遍，SQL 完全相同：

| 配置 | 索引 |
|---|---|
| 无索引 | — |
| BRIN | `USING brin (business_date)` |
| 4 btree | 25 号文档 §8 那 4 棵，逐字相同 |

---

## 3. 结果一：索引增量成本（10M 行阶梯）

| 存储 | 步骤 | 索引数 | 索引体积 | COPY | 行/s | 相对上一步 |
|---|---|---|---|---|---|---|
| heap | 无索引 | 0 | — | 27.50 s | 363,658 | — |
| heap | +`UNIQUE(event_id)` | 1 | 474 MiB | 61.16 s | 163,514 | **-55%** |
| heap | +`(plate_key, business_date)` | 2 | 1,205 MiB | 116.99 s | 85,478 | **-48%** |
| heap | +`(facility_id, event_time)` | 3 | 1,589 MiB | 160.20 s | 62,422 | **-27%** |
| heap | +`(business_date, facility_id)` | 4 | 1,653 MiB | 191.89 s | 52,112 | **-17%** |
| heap | 换 BRIN（拆掉日期 btree） | 4 | 1,589 MiB | 166.31 s | 60,129 | **+15%** |
| columnar | 无索引 | 0 | — | 54.12 s | 184,772 | — |
| columnar | +`UNIQUE(event_id)` | 1 | 474 MiB | 82.51 s | 121,197 | **-34%** |
| columnar | +`(plate_key, business_date)` | 2 | 1,205 MiB | 141.20 s | 70,822 | **-42%** |
| columnar | +`(facility_id, event_time)` | 3 | 1,589 MiB | 183.01 s | 54,643 | **-23%** |
| columnar | +`(business_date, facility_id)` | 4 | 1,653 MiB | 214.58 s | 46,601 | **-15%** |
| columnar | 换 BRIN | — | — | — | **unsupported** | 见 §4.3 |

**每行插入的边际成本（µs/行，10M 行）**：

| 索引 | heap | columnar |
|---|---|---|
| `UNIQUE(event_id)` | 3.37 | 2.84 |
| `(plate_key, business_date)` | **5.58** | **5.87** |
| `(facility_id, event_time)` | 4.32 | 4.18 |
| `(business_date, facility_id)` | 3.17 | 3.16 |
| BRIN(`business_date`) | **≈0.6**（推算） | 不支持 |

三件事值得记：

1. **索引维护成本与表格式几乎无关**（同一行里 heap 与 columnar 的 µs/行 差 10% 以内）。
   这印证了 25 号文档 §8.2 的判断：btree 维护的是"键 + TID"，与表怎么存无关。
2. **最贵的是 `plate_key`**：`md5(g)` 让插入位置在整棵树里均匀分布，每次插入都要读一个
   冷页、改完再刷出去。`event_id` 是单调的，插在最右端，理论最便宜——但实测它也不便宜
   （3.37 µs/行），因为 1 亿行的索引本来就装不进 2 GB 缓冲池。
3. **BRIN 的边际成本约 0.6 µs/行**，是它替掉的那棵 btree（3.17）的 **1/5**。
   拆掉日期 btree 换 BRIN，写入从 52,112 回到 60,129 行/s（**+15%**）——
   注意只有 15%，因为"最贵的那两棵"还在。

---

## 4. 结果二：BRIN 能不能替日期 btree

### 4.1 成本侧：几乎免费（1 亿行 heap）

| 项 | 无索引 | BRIN(`business_date`) | 4 个 btree |
|---|---|---|---|
| 写入 | 272.2 s / **367,310 行/s** | 273.6 s / **365,540 行/s** | 9,599.6 s / 10,417 行/s |
| 索引体积 | — | **600 KiB** | 13,187 MiB（建索引时） |
| 索引构建 | — | 174.7 s | 722.6 s |

- 写入差 **0.5%**，在单轮噪声内：**BRIN 的写入代价可以当 0**。
- 体积 **600 KiB vs 555 MiB**（单看日期那棵 btree）= **1/947**，与"约 1/1000"的经验值吻合。
- 构建要 174.7 s（扫全表算摘要），比 btree 的 722.6 s 快 4 倍，但**不是零成本**。

### 4.2 查询侧：规划器不选它（这是关键）

1 亿行、数据覆盖 1.16 天。**同一张表**做 A/B：先带 BRIN 跑两趟，`DROP INDEX` 后再跑两趟，
中间不重建表、不动数据——只有这样，差异才归因于索引而不是缓存。

| 查询 | 选择性 | 无 BRIN | 有 BRIN（未强制） | 强制走 BRIN |
|---|---|---|---|---|
| Q1 单日聚合 11-01 | 86% | 38.83 s | 52.47 / 36.65 s | 规划器仍选 seq |
| Q1n 次日聚合 11-02 | 14% | 19.76 s | 20.03 s | **8.16 s（2.4×）** |
| Q1h 一小时窗口 | 3.6% | 15.96 s | 16.93 s | 不适用（见下） |

- **Q1n 差 1%**（19.76 vs 20.03）：BRIN 在场但没被选中，执行路径完全一样。
- **Q1 / Q1h 两侧差 4%~35%，但执行计划都是 `Parallel Seq Scan`**——差异来自缓存抖动，
  不能算成索引效果。Q1 有 BRIN 时 52.47 s 那一趟就是冷缓存（表刚重建完），
  第二趟 36.65 s 就回来了。**这也是为什么必须同表 A/B、且要看执行计划。**
- **Q1h 的谓词在 `event_time` 上，索引建在 `business_date` 上**——本来就不适用，
  是我设计这组查询时的疏忽，如实记录（它至少证明：BRIN 不会让不相关的查询变慢）。

强制 `enable_seqscan=off` 后 BRIN 的真实能力才显出来：

```
->  Parallel Bitmap Heap Scan on fact_capture  (actual time=135..3194 rows=2720000 loops=5)
      Recheck Cond: (business_date = '2026-11-02'::date)
      ->  Bitmap Index Scan on idx_bench_heap_date_brin  (rows=4001280)
Execution Time: 8159.432 ms
```

**8.16 s vs 19.76 s = 2.4×**，Recheck 只剔掉 819 行（摘要很准），代价是回表取 13.6M 行的其他列。

为什么规划器不选：

- 本机 123 GiB 内存，23 GB 的表**基本能全缓存**，顺序扫 2.68M 页比"位图 + 随机回表"便宜；
- 把 `random_page_cost` 从 4 调到 1.1 再试，**仍然选 seq scan**（20.26 s）——
  说明不是参数没调对，是**在这个数据量级上 BRIN 本来就不划算**。

> 换句话说：BRIN 的价值要在"表远大于内存、过滤又能裁掉 95% 以上"时才出现。
> 1 亿行 / 23 GB 在 123 GiB 的机器上够不着这个门槛。要验证它得跑到 30 亿行
> （30 天 × 1 亿），本轮没有那个环境（见 §8）。

### 4.3 列存：直接不支持

```
ERROR:  unsupported access method for the index on columnar table fact_capture
```

`citus_columnar 14.2` 只接受 btree。BRIN / GiST / hash 全部不行。
所以"列存上把日期 btree 换成 BRIN"这条路**在 14.2 上不存在**，
25 号文档 §8.6 第 7 条必须改写（已在那边加订正注）。

> 这个错误还暴露了脚本的一个缺陷：`prepare_indexed` 没检查 psql 退出码，
> 于是"建索引失败"被记成"0.1 秒建了 0 MiB 索引"，后面照常出 CSV——
> 一个完全无效的对照组看起来像成功的实验。已改成**校验期望索引数**并 FATAL。

### 4.4 顺带确认：`citus_columnar` 的 `reltuples` 高估 10.46 倍

25 号文档 §8.8 记了一条"列存 `reltuples` 报 1.046e9、实际 1 亿"，当时只是观察。
本轮重建 1 亿行列存表后复现：

```
 reltuples  | relpages
------------+----------
 1046440000 |   313932     ← ANALYZE 之后
 count(*)   → 100000000
```

- **1 亿行：高估 10.46×**（`relpages` 313,932 页 = 2.4 GB 是对的，错的只有行数）。
- **1000 万行：只高估 1.076×**（10,757,667 vs 10,000,000）。

同一个版本、同一条 COPY 路径，10M 正常、1e8 差 10 倍，说明不是"抽样误差"，
是**按页外推行数**的那一步在列存上算错了（列存的"页"里放的是压缩后的 chunk，
不是定长的堆元组）。

**影响**：规划器以为表有 10 亿行，任何"按行数估成本"的决策都会偏——
连接顺序、聚合方式、是否走索引，全都会按一个 10 倍大的表来算。
25 号文档 §8.8 说"列存 Q2 的计划可能不是最优"，根因就在这里。

**建议**：给上游提 issue（`citus_columnar` 的 `reltuples` 外推）。
临时绕过只能是 `ANALYZE` 后手工改 `pg_class.reltuples`，但那是把统计信息当配置用，
**不建议进生产**——先让上游修。

> 这一条不影响本轮 BRIN 的结论（BRIN 在 heap 上测），但它是列存选型必须知道的坑：
> **优化器看到的行数不对，再好的索引也可能不被选中。**

---

## 5. 结果三：30 天分布下，三种配置的真实取舍

10M 行 × 30 天（单日 333k = 3.3%，7 天 23%）：

| 配置 | 写入 | 索引体积 | Q1 单日(3.3%) | Q2 七天(23%) | Q3 点查 |
|---|---|---|---|---|---|
| 无索引 | 19.41 s / **515,173 行/s** | — | 0.532 s | **2.440 s** | 0.404 s |
| BRIN | 20.21 s / **494,794 行/s** | **72 KiB** | 0.498 s | 2.480 s | 0.406 s |
| 4 btree | 190.96 s / **52,366 行/s** | 1,405 MiB | **0.101 s** | 4.656 s | **0.0017 s** |

四件事：

1. **BRIN 在这一档完全没帮上忙**（Q1 0.498 s ≈ 无索引 0.532 s），因为它没被选中——
   表才 2.3 GB，全在内存里。
2. **覆盖索引把 Q1 打到 0.101 s（5.3×）**，代价是写入 9.8× 变慢
   （515,173 → 52,366）。这是**真正的取舍**，BRIN 不在这个取舍里。
3. **索引让 Q2 变慢了 1.9×**（2.440 → 4.656 s）。7 天占 23%，规划器选了索引路径，
   而"读索引 + 回表"比顺序扫全表更贵。**索引不是单调的好**——这条以前只是推测，现在有数字。
4. **点查 235×**（0.404 s → 1.7 ms），这是 btree 唯一无可替代的地方（唯一性约束 + 详情页）。

> 顺带得到一个**列存无索引写入的第二个样本**：本轮重建 1 亿行列存表时
> 522.5 s / 191,399 行/s，与 25 号文档的 544.2 s / 183,757 差 4%——
> 说明那轮的写入基线是稳的，不是一次性抖动。

---

## 6. 生产建议（修订 25 号文档 §8.6）

| 原建议 | 修订 |
|---|---|
| 7. 列存上 `(business_date, facility_id)` 可用 BRIN 替代 | **作废**。列存不支持 BRIN，日期索引只能 btree，或者干脆不建 |
| —（新增） | **heap 上 BRIN 是"省空间/省写入"的选项，不是"加速查询"的选项**：写入≈0、体积 1/947，但只有在表远大于内存且过滤 <5% 时才会被规划器选中 |
| 6. 索引数按"能否装进 shared_buffers"定 | **成立，且更具体**：先砍 `(plate_key, business_date)`（最贵，-48% 写入），再砍 `(facility_id, event_time)`，日期索引最后动 |
| 2. 点查必须单独建索引 | **成立**：235×，且唯一性约束绕不开 |

**新增两条：**

10. **别用"索引让写入掉多少倍"做决策，用"每行多少微秒"。** 倍数随基数变化
    （同一棵树在 1M 是 -56%、在 10M 是 -55%、在 1 亿是 -35%），µs/行 才可比。
11. **轨迹查询别只靠 `(plate_key, business_date)` 索引。** 它是最贵的一棵，
    而轨迹查询天然带时间范围——用分区裁剪 + 时间条件先缩小范围，索引可以只建
    `(plate_key)` 甚至不建。**这一条是估算，没实测**（见 §8）。

---

## 7. 复现

```bash
# 1) 索引增量阶梯（10M，约 27 分钟；heap 6 步 + columnar 5 步）
bash car-monit-lakehouse/scripts/pg18-columnar-100m.sh \
  --rows 10000000 --index-ramp \
  --out docs/flink/evidence/20261214-brin-and-index-ramp

# 2) 1 亿行 heap + BRIN（约 20 分钟：灌数 4.6min + 建索引 2.9min + 写入 4.6min + 查询 8min）
bash car-monit-lakehouse/scripts/pg18-columnar-100m.sh \
  --rows 100000000 --reps 1 --brin --only heap \
  --out docs/flink/evidence/20261214-brin-and-index-ramp

# 3) 30 天分布三配置（各约 3 分钟）
for mode in "" "--brin" "--indexes"; do
  bash car-monit-lakehouse/scripts/pg18-columnar-100m.sh \
    --rows 10000000 --span-days 30 --reps 1 --only heap $mode \
    --out docs/flink/evidence/20261214-brin-and-index-ramp
done

# 4) BRIN 查询 A/B（同表，有/无索引；注意 BRIN 需要先汇总）
docker exec -i pg18bench psql -U postgres -d bench -c \
  "SELECT brin_summarize_new_values('bench_heap.idx_bench_heap_date_brin');"
docker exec -i pg18bench psql -U postgres -d bench -X -q \
  < docs/flink/evidence/20261214-brin-and-index-ramp/brin-q-ab.sql
```

### 7.1 一个必须知道的坑：BRIN 不汇总就是瞎的

`TRUNCATE` + `COPY` 之后，BRIN 索引里所有 range 都是"未汇总"状态，
**规划器无法用它裁剪**（本轮实测 22,978 个 range 全部未汇总）。
必须 `VACUUM` 或 `brin_summarize_new_values()` 之后才生效。
本机 `autovacuum=off`，所以第一次跑查询时 BRIN 等于不存在——如果不查
`pg_stat_progress` / 不看执行计划，会得出"BRIN 没用"的错误结论。

> 生产上如果关掉 autovacuum（或大批量导入后立刻查），BRIN 会有一段时间完全无效。
> 这是选 BRIN 必须接受的运维约束。

---

## 8. 没做的事

- **没在"表远大于内存"的规模上测 BRIN**。1 亿行 / 23 GB 在 123 GiB 的机器上能全缓存，
  BRIN 的价值体现不出来。要验证得跑到 30 亿行（30 天 × 1 亿），
  本轮磁盘（剩 199 GB）和时间都不够。
- **没测"只建 `(plate_key)`"的写入代价**。§6 第 11 条的建议是估算，不是实测。
- **没测 BRIN 的 `pages_per_range` 调参**。用默认 128，没做 32/512 的对比。
- **30 天分布只跑了 10M 档**。1 亿行 × 30 天要重新造数（26 GB，约 6 分钟）+ 三种配置
  （其中 4 btree 那轮写入要 2.7 小时），时间不够。
  → **2026-12-15 补测**：`shared_buffers` 档位与 UUID 形态见
  [27-shared_buffers与UUID形态重测.md](27-shared_buffers与UUID形态重测.md)；
  结论有订正（UUID 形态写入 **-48%**、"装得下"只回 **+23%**）。
- **没给 `citus_columnar` 提 issue**。§4.4 的 `reltuples` 高估有完整证据，
  但提 issue 要上游仓库权限，本轮只落在文档里。

---

## 9. 证据清单（`docs/flink/evidence/20261214-brin-and-index-ramp/`）

| 文件 | 内容 |
|---|---|
| `ramp-10000000.csv` | 索引增量阶梯：heap 6 步 + columnar 5 步，每步的索引数/体积/构建耗时/COPY 耗时 |
| `bench-100000000-brin.csv` | 1 亿行 heap + BRIN 的写入（两次：273.6 s / 277.2 s） |
| `index-100000000-brin.csv` | BRIN 构建耗时与体积（128.9~174.7 s、600 KiB） |
| `brin-q-ab.sql` | 查询 A/B 的 SQL（三档选择性 + 两条执行计划），可直接重跑 |
| `brin-q-ab-with-brin.txt` | 同表 A/B：**有** BRIN，两趟 |
| `brin-q-ab-no-brin.txt` | 同表 A/B：**无** BRIN（`DROP INDEX` 后），两趟 |
| `brin-q-ab-forced.txt` | `enable_seqscan=off` 强制 BRIN（8.16 s）与 `random_page_cost=1.1`（仍 seq scan） |
| `brin-q-ab-unsummarized.txt` | **未汇总**状态下的查询（证明 BRIN 此时等于不存在） |
| `bench-10000000_span30d.csv` / `-brin_` / `-idx_` | 30 天分布、10M 行、三种索引配置的写入 |
| `queries-10000000*span30d.csv` | 同上三种配置的 Q1/Q2/Q3 |
| `explain-10000000-*_span30d.txt` | 三种配置的执行计划（证明 BRIN 未被选中） |
| `reltuples-100000000.txt` | 列存 `reltuples` 高估 10.46× 的原始输出 |
| `bench-100000000.csv` | 列存无索引写入的第二个样本（522.5 s / 191,399 行/s） |
