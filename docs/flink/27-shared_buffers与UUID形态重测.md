# 27 shared_buffers 档位与真实 UUID 形态重测

> 前置：[25 号](25-PG18-1亿行列存实测.md) §8（4 个 btree 的写入 A/B）、
> [26 号](26-BRIN与索引增量成本实测.md) §6 第 6 条（索引数按能否装进 shared_buffers 定）
> 日期：2026-12-15　分支：`docs/unified-lakehouse-v1`

---

## 0. 结论摘要

1. **8 GiB cgroup 是这轮实验的硬上限**。`shared_buffers=32GB`（第一次）与
   `3GB + 排序 3GB`（第二次）都在建索引时被 OOM killer 杀（`memory.events` 的
   `oom_kill` 累计 4 次）。1 亿行 4 索引的体积是 **13.8 GB**（顺序 `event_id`）/ **14.6 GB**（UUID），要把它装进
   `shared_buffers` 至少需要 16 GB 缓冲 + 4 GB 排序 + OS —— 本环境（8 GiB）**不可达**。
2. **在"装得下"的规模（2500 万行 / 30 天 / 4 索引 = 3.5 GB）做 A/B**：
   `shared_buffers` 1 GB → 4 GB，写入 **35,294 → 43,269 行/秒（+23%）**，
   建索引 **282.9 → 265.1 秒（-6%）**。
   方向与 26 号 §6 第 6 条一致，但**幅度只有 +23%**——比"砍一棵索引"（-48%）小一半。
3. **真实 UUID 形态（`event_id = md5(g)::uuid`，36 字符随机）代价很大**：
   同机同配置 2500 万行下，写入 **35,294 → 18,470 行/秒（-48%）**，
   索引体积 **+6.3%**，建索引 **+30%**。
   → 25 号 §8 的「4 个 btree → 10,417 行/秒」是**顺序 `event_id` 的乐观值**；
   生产 UUID 形态要按**约一半**估。

---

## 1. 为什么 32 GB 那一档做不了（硬约束，不是偷懒）

| 尝试 | 配置 | 结果 | 证据 |
|---|---|---|---|
| A | `shared_buffers=32GB`、排序 4 GB、并行建索引 | 建索引阶段 OOM，容器被 kill | `evidence/20261214-sb32-idx-30d/` |
| B | `shared_buffers=3GB`、排序 3 GB、并行建索引 | 建索引 2 分钟 OOM（`oom_kill=4`） | `evidence/20261215-sb3g-idx-30d/` |
| C | `shared_buffers=2GB`、排序 1.5 GB、**关并行** | 可跑：4 索引建了 1628 s（27 分钟），写入跑到 35M 行终止（§4.4） | `evidence/20261215-uuid-100m/` |

根因不是"机器内存不够"（`docker info` 显示 123.3 GiB），而是**沙箱本身在 8 GiB cgroup 里**：

```bash
$ cat /sys/fs/cgroup/memory.max
8589934592                      # 8 GiB，且只读，改不了
$ docker inspect pg18bench --format 'Mem={{.HostConfig.Memory}}'
Mem=0                           # 容器没设 limit，继承父 cgroup = 8 GiB
$ cat /sys/fs/cgroup/memory.events | grep oom_kill
oom_kill 4
```

`shared_buffers` 是匿名内存，不能回收；26 GB 造数文件的页缓存可以回收，所以
"缓冲 32 GB + 页缓存" 里先被杀的一定是 PostgreSQL 进程。**只要在 8 GiB 里，
`shared_buffers` 就不可能超过约 4 GB（还得给排序留 1.5 GB）。**

---

## 2. 方法：把实验缩到"装得下 / 装不下"可比的规模

`shared_buffers` 的作用是让索引页常驻内存。要验证"索引装得下就不贵"，需要
**同一份数据、同样 4 棵索引**，只改缓冲大小，且索引体积落在两档之间：

| 参数 | 值 | 为什么 |
|---|---|---|
| 行数 / 跨度 | 25,000,000 / 30 天 | 4 索引 ≈ 3.5 GB，落在 1 GB 与 4 GB 之间 |
| 索引 | 与 25 号 §8 逐字相同的 4 棵 btree | 可比性 |
| `max_parallel_maintenance_workers` | **0** | 8 GiB 下并行建索引内存翻倍，直接 OOM（§1 尝试 B） |
| `maintenance_work_mem` | 1536 MB | 2500 万键排序约 0.95 GB，不落盘；给缓冲留出空间 |
| `reps` | 1 | 单轮 10 分钟级，够看差异 |
| 查询 | `--skip-queries` | 本轮只问写入与建索引 |

```bash
# 配置 A：索引 3.5 GB 装不进 1 GB 缓冲
SHARED_BUFFERS=1GB MAINTENANCE_WORK_MEM=1536MB bash car-monit-lakehouse/scripts/pg18-bench-setup.sh
docker exec pg18bench psql -U postgres -d bench -c "ALTER SYSTEM SET max_parallel_maintenance_workers = 0"
bash car-monit-lakehouse/scripts/pg18-columnar-100m.sh --rows 25000000 --reps 1 \
  --only heap --indexes --span-days 30 --skip-queries \
  --out docs/flink/evidence/20261215-fit-25m

# 配置 B：同一份数据，缓冲 4 GB（索引装得下）
SHARED_BUFFERS=4GB MAINTENANCE_WORK_MEM=1536MB bash car-monit-lakehouse/scripts/pg18-bench-setup.sh
bash car-monit-lakehouse/scripts/pg18-columnar-100m.sh --rows 25000000 --reps 1 \
  --only heap --indexes --span-days 30 --skip-queries \
  --out docs/flink/evidence/20261215-fit-25m-sb4g
```

---

## 3. 结果一：`shared_buffers` 档位（25M / 30 天 / 4 索引）

| 配置 | 建索引 | 索引体积 | 写入 2500 万行 | 行/秒 | 表体积 |
|---|---|---|---|---|---|
| `shared_buffers=1GB`（装不下） | 282.9 s | 3.43 GiB | 708.3 s | **35,294** | 420.6 B/行 |
| `shared_buffers=4GB`（装得下） | 265.1 s | 3.43 GiB | 577.8 s | **43,269** | 420.6 B/行 |

**两点解读：**

1. **写入 +23%**：索引 3.5 GB、缓冲从 1 GB 到 4 GB，命中率从约 30% 变成约 100%，
   随机读少了一大截。但**只回了 23%**——写入的大头是 WAL 与随机页脏写，
   不是"索引页读不到"。这和 26 号 §6 第 6 条"索引数按能否装进 shared_buffers 定"
   方向一致，但**"装得下"带来的收益被高估了**：同一份数据上，**砍掉一棵
   `(plate_key, business_date)` 能回 48%**（26 号 §3），比把缓冲翻 4 倍（+23%）还多一倍。
2. **建索引几乎不受缓冲影响（-6%）**：`CREATE INDEX` 是"排序 + 自底向上顺序写"，
   不依赖 buffer 命中率；`maintenance_work_mem` 才是它的关键参数（26 号 §2.1 已经证明：
   512 MB 时单个 UNIQUE 索引要 19 分钟）。

---

## 4. 结果二：真实 UUID 形态（第 7 项）

### 4.1 为什么必须重测

25 号 §4 已经指出：Q3 点查的 **2,700×** 是"造数 `event_id = 'HG'||lpad(g,22,'0')`
单调"的副产品（列存靠 stripe 的 min/max 裁剪）。同一件事在**写入侧**的影响更大：
`UNIQUE (event_id)` 在顺序 ID 下**永远插最右页**（1–2 个页常驻缓冲），
生产 UUID 是在整棵 B-tree 上**均匀随机插入**——和 `plate_key`（md5）一个性质，
而 26 号已经证明 `plate_key` 那棵是最贵的。

### 4.2 2500 万行同机同配置 A/B（`shared_buffers=1GB`）

| 指标 | 顺序 `event_id` | UUID `event_id` | 变化 |
|---|---|---|---|
| 写入 2500 万行 | 708.3 s / **35,294 行/秒** | 1353.5 s / **18,470 行/秒** | **-48%** |
| 4 索引体积 | 3,433 MiB | 3,651 MiB | +6.3% |
| 建索引（4 棵） | 282.9 s | 367.0 s | +30% |
| 表体积 | 420.6 B/行 | 455.1 B/行 | +8.2% |
| 造数文件 | 272 B/行 | 284 B/行 | +4.4% |

**-48% 不是"UUID 长一点"的存储开销（那只有 +6%），是插入位置的随机性**：
每次插入都要在 3.5 GB 的索引里随机找一个叶页，缓冲装不下时就是一次随机读 + 一次脏写。
顺序 ID 只碰最右路径，几乎全命中。

### 4.3 1 亿行 UUID（`shared_buffers=2GB`，单线程建索引）

| 指标 | 值 |
|---|---|
| 造数（30 天跨度） | 27,139 MiB（26.5 GB），546.7 s，284 B/行 |
| 预热灌数 | 276.5 s（361,678 行/秒，无索引） |
| 建索引（4 棵，`max_parallel_maintenance_workers=0`，`maintenance_work_mem=1.5GB`） | **1628.5 s**，**14,944 MiB** |
| 写入 1 亿行 | 见 §4.4 |

对照 25 号 §8 的顺序 `event_id` 基线（另一台 32 vCPU 机器、并行建索引、4 GB 排序内存）：
索引 **13,188 MiB → 14,944 MiB（+13%）**，建索引 722.6 s → 1628.5 s
（**跨机器且并行度不同，不可直接相除**；同机同配置的比例看 §4.2 的 +30%）。

### 4.4 1 亿行 UUID 的写入（跑到 3500 万行终止）

8 GiB 沙箱里这轮跑到 **3500 万行 / 41 分钟** 时终止（PostgreSQL 报错上下文
`COPY fact_capture, line 35029000`）：瞬时速率已掉到 **3,347 行/秒**，按曲线外推还要 8 小时以上
（根因是缓冲 2 GB 装不下 14.6 GB 索引，见 §1）。观测点全部留在
`evidence/20261215-uuid-100m/partial-write-observations.txt`：

| COPY 已运行 | 表+索引 | 120 s 窗口瞬时行/秒 | 说明 |
|---|---|---|---|
| 0:10:15 | 6.15 GB | ~8,900 | 索引还小，多数页在缓冲里 |
| 0:18:18 | 11 GiB | — | |
| 0:27:23 | 13 GiB | — | |
| 0:37:00 | 14 GiB | — | |
| 0:41:00 | 16.0 GB | **3,347** | 取消 → 事务回滚（`count(*)=0`） |

41 分钟处理约 3500 万行，**平均 14,240 行/秒**；但平均被前 10 分钟拉高，
瞬时在 41 分钟处只有 **3,347**。25 号 §8 的 1 亿行顺序基线是 **10,417 行/秒**（整轮平均），
所以生产 UUID 形态的 1 亿行写入**不会好于顺序基线的一半**——与 §4.2 的 -48% 同向，
且规模越大差距越大。

**外推口径**（标注为外推，不是实测）：

- 25 号 §8：1 亿行顺序 + 4 btree = **10,417 行/秒**（2.7 小时/轮）；
- 2500 万行同机 A/B：UUID = 顺序的 **-48%**（§4.2）；1 亿行跑到 35M 处瞬时已到 **3.3k**（§4.4）；
- → 生产 UUID 形态的 1 亿行批量回灌按 **5 小时上下**（≥2.7 小时 × 2）估。

---

## 5. 对前两轮建议的订正

| 原结论 | 出处 | 订正 |
|---|---|---|
| "4 个 btree → 10,417 行/秒" | 25 号 §8 | 这是**顺序 event_id** 的乐观值；UUID 形态按 **-48%** 估（2500 万行同机实测） |
| "Q3 点查 2,700×" | 25 号 §4 | 只在顺序 ID 下成立；UUID 形态没有 stripe 裁剪，也没有最右页局部性 |
| "索引数按能否装进 shared_buffers 定" | 26 号 §6 第 6 条 | 方向对，但**实测收益只有 +23%**（25M，1GB→4GB）；**砍索引（-48%）比加缓冲有效一倍**。优先顺序应是：先砍索引数 → 再看缓冲 |
| "1 亿行 × 30 天 4 btree 写入要 2.7 小时" | 26 号 §8 | 顺序 ID 2.7 小时；**UUID 约 5 小时**（外推，§4.4） |

---

## 6. 复现

```bash
cd /workspace/repo
# 0) 容器（镜像固化版本 car-monit/pg18-citus:14.2，见 scripts/Dockerfile.pg18-citus）
SHARED_BUFFERS=1GB MAINTENANCE_WORK_MEM=1536MB bash car-monit-lakehouse/scripts/pg18-bench-setup.sh
docker exec pg18bench psql -U postgres -d bench -c "ALTER SYSTEM SET max_parallel_maintenance_workers = 0"

# 1) 25M 顺序 / sb=1GB（对照 A）
bash car-monit-lakehouse/scripts/pg18-columnar-100m.sh --rows 25000000 --reps 1 \
  --only heap --indexes --span-days 30 --skip-queries --out docs/flink/evidence/20261215-fit-25m

# 2) 25M 顺序 / sb=4GB（对照 B，装得下）
SHARED_BUFFERS=4GB MAINTENANCE_WORK_MEM=1536MB bash car-monit-lakehouse/scripts/pg18-bench-setup.sh
bash car-monit-lakehouse/scripts/pg18-columnar-100m.sh --rows 25000000 --reps 1 \
  --only heap --indexes --span-days 30 --skip-queries --out docs/flink/evidence/20261215-fit-25m-sb4g

# 3) 25M UUID（同机同配置，对比 1）
bash car-monit-lakehouse/scripts/pg18-columnar-100m.sh --rows 25000000 --reps 1 \
  --only heap --indexes --span-days 30 --skip-queries --uuid-event-id \
  --out docs/flink/evidence/20261215-uuid-25m

# 4) 1 亿行 UUID（8 GiB 下需要数小时）
SHARED_BUFFERS=2GB MAINTENANCE_WORK_MEM=1536MB bash car-monit-lakehouse/scripts/pg18-bench-setup.sh
bash car-monit-lakehouse/scripts/pg18-columnar-100m.sh --rows 100000000 --reps 1 \
  --only heap --indexes --span-days 30 --skip-queries --uuid-event-id \
  --out docs/flink/evidence/20261215-uuid-100m
```

`--uuid-event-id` 是本次新增的开关：`event_id` 从 `'HG'||lpad(g,22,'0')` 换成
`md5(g::text)::uuid::text`（36 字符随机，确定性可复现），输出与数据文件都带 `-uuid`/`_uuid`
后缀，**不会覆盖顺序 ID 的证据**；默认行为不变。

---

## 7. 没做 / 限制

- **1 亿行的 `shared_buffers ≥ 16GB` 档**：需要 ≥32 GB 内存的机器；本沙箱 8 GiB 不可达（§1）。
- **1 亿行 × 30 天 × 4 btree 的"顺序 vs UUID"同机对照**：各要 2.7 / 5 小时，8 GiB 下单线程建索引
  还要 27 分钟，本轮只做了 2500 万行的同机对照（§4.2）与 1 亿行 UUID 的索引侧（§4.3）。
- **BRIN 在 UUID 形态下的收益**：BRIN 建在 `business_date` 上，与 `event_id` 形态无关，
  26 号 §4 的结论不受影响，未重测。
- **UUID 的具体格式**：用的是 `md5::uuid`（v3 形态、确定性）。生产若用 UUID v4 或雪花 ID，
  随机性等价、长度可能更短（雪花 19 位），写入代价应略好于本测（36 字符）。
