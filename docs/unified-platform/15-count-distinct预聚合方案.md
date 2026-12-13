# count(DISTINCT) 预聚合方案

> 状态：**方案待口径 owner 确认**，本文不含生产代码改动。
> 触发：`docs/unified-platform/parallel-dev/10-第八轮交接.md` §3.1 第 3 项
> 证据：`docs/flink/evidence/20261213-pg18-columnar-100m/queries-100000000.csv`
> 撰写：2026-12-13（第九轮）

---

## 0. 一句话结论

列存对 `count(DISTINCT)` **没有稳定优势**——100 万与 1 亿两档实测都是如此，
冷缓存下甚至更慢。所以这个问题**不能靠换存储解决**，只能靠**预聚合**：
把"每次查询现算去重"改成"读一张已经算好的每日去重表"，跨日汇总再走 HLL。

本方案给出两层的拆法、表结构、刷新策略与口径风险点。**先定口径再写代码**：
"全省去重车辆数"到底按日去重再相加、还是按区间整体去重，两个答案差一个量级。

---

## 1. 为什么不能靠列存

1 亿行实测（`queries-100000000.csv`，同数据、同 SQL、各跑 2 趟）：

| 查询 | heap | columnar（冷） | columnar（热） | 判断 |
|---|---|---|---|---|
| Q2 七天去重计数 | 308.4 s | 352.5 s | 206.0 s | 冷慢 14%、热快 43%，**无稳定优势** |

原因不在压缩率，在算法：`count(DISTINCT)` 要把去重键**全部装进内存**做哈希集合。
列存省的是"读多少字节"，省不了"要记多少个不同的键"。去重键的基数一旦超过
`work_mem`，两种存储都会落盘做外部聚合，差距被抹平。

> 推论：给 `plate_key` 加 btree 索引也救不了 Q2。索引能加速"定位少量行"，
> 但 Q2 要扫全窗口的所有行、只是最后去重——这是聚合，不是点查。

---

## 2. 两类去重，必须分开处理

注册表 `C-指标注册表.csv` 里的 10 个 `count_distinct` 指标，按去重键分两类，
它们的正确解法**完全不同**：

| 类 | 去重键 | 指标 | 语义 | 解法 |
|---|---|---|---|---|
| **A. 事件去重** | `event_id` / `incident_id` | `highway.overview.total_flow`、`traffic.flow.series`、`traffic.rank.*`、`incident.count`、`highway.overview.incident_count` | 同一事件只算一次，**天然不跨窗口** | 窗口内精确去重，**不需要预聚合** |
| **B. 主体去重** | `plate_key` | `boundary.cross_province_flow`、`vehicle.distinct_daily` | "多少辆车"，**跨日不能相加** | 日粒度预聚合 + 跨日 HLL |

### 2.1 为什么 A 类不用预聚合

`event_id` 是主键级唯一，同一事件不会在窗口里出现两次（Bronze 有 `dedupe` 去重，
Silver 有 `sourceVersion` 收敛）。所以 `COUNT(DISTINCT event_id)` 在窗口内
**等价于 `COUNT(*)`**——去重是白做的。

> 这一点值得单独确认：如果某个来源确实会重复投递同一 `event_id`，那说明
> Bronze 去重有漏，应该修管道，而不是在查询侧兜底。**用预聚合掩盖重复投递，
> 会让上游的 bug 永远发现不了。**

建议：A 类指标改为 `count_rows`（`KIND_COUNT_ROWS`），并在双跑里验证与现有
`count_distinct` 结果一致。若不一致，先查 Bronze 去重，不要改口径。

### 2.2 B 类才是真问题

`plate_key` 是"这辆车"，同一辆车一天内多次经过同一门架只算 1 辆，
跨天则**不能把每天的 distinct 相加**——同一辆车连续 7 天出行会被算成 7 辆。

这就是 `vehicle.distinct_daily` 的注释写的：

> 禁止跨日 SUM(car_cnt) 当去重车辆数（09 §9.3）；90 天内精确，跨日汇总才走 HLL。

---

## 3. 方案：日粒度精确表 + 区间 HLL 汇总

### 3.1 新增 Gold 表：`dws_vehicle_distinct_1d`

| 列 | 类型 | 说明 |
|---|---|---|
| `business_date` | date | 业务日（Asia/Shanghai） |
| `org_code` | string | 机构维度；`*` 表示全省汇总 |
| `vehicle_type_code` | string | 车型维度；`*` 表示不拆 |
| `distinct_vehicle_cnt` | long | **当日**去重车辆数（精确） |
| `plate_hll` | binary | 当日去重键的 HLL 草图（用于跨日合并） |
| `hll_precision` | int | HLL 精度参数（如 14 → 误差约 0.81%） |
| `computed_at` | timestamptz | 物化时刻 |

设计要点：

1. **日粒度必须是精确值**。90 天内的查询直接读这张表，`distinct_vehicle_cnt`
   是精确数，对外 `approximate=false`。这与注册表"90d 内精确"一致。
2. **HLL 草图按日存**，不是按区间存。跨日查询时把 N 天的草图 `merge` 再估算，
   误差随天数增长但可控（HLL 的误差与集合大小无关，只与精度参数有关）。
3. **`org_code`/`vehicle_type_code` 用 `*` 表示汇总行**，与现有 Gold 的
   "汇总行单独成 series"约定一致（`router.py` 已按 `*` 区分，不能与明细相加）。
4. **`plate_hll` 是二进制**。Iceberg 支持 `binary`；StarRocks 侧用 `varbinary`。
   如果目标库不支持，退化成"只存日精确值、跨日查询拒绝并说明原因"——
   **不要**悄悄退化成"日值相加"。

### 3.2 刷新策略

| 项 | 做法 | 理由 |
|---|---|---|
| 触发 | Gold 日批跑完后追加一次 | 与现有 `gold` 命令同一入口，不新增调度 |
| 幂等 | 按 `business_date` 分区覆盖写 | 与现有 Gold `table.overwrite` 一致 |
| 回填 | `lakehouse gold --since --until` 已有区间参数 | 复用现有 CLI，不新增命令 |
| 迟到数据 | 重算受影响的那一天（整日覆盖） | 日粒度是幂等单元，不做增量合并 |

### 3.3 在线接口怎么读

```
请求：/metrics/vehicles?start=...&end=...&orgCode=...
  │
  ├─ 区间 ≤ 90 天 且 恰好整天 → 读 dws_vehicle_distinct_1d 的日值
  │     · 单日：直接返回 distinct_vehicle_cnt，approximate=false
  │     · 多日：merge plate_hll → 估算，approximate=true + hll_precision
  │
  └─ 区间 > 90 天 → 仍走 HLL，但响应头标 degraded=true + reason=HLL_APPROX
```

**绝不能做的三件事**：

1. 不要把多日的 `distinct_vehicle_cnt` 相加当区间去重值。
2. 不要在 `plate_hll` 缺失时"退化成相加"——要么报 503，要么标 `approximate=true`
   并明确写"按日相加，非真实去重"。
3. 不要把 HLL 估算值当精确值返回（`approximate` 字段必须是 `true`）。

---

## 4. 口径确认清单（写代码前必须逐条回答）

| # | 问题 | 备选答案 | 影响 |
|---|---|---|---|
| Q1 | "全省去重车辆数"是**按日去重**还是**按区间整体去重**？ | 按日 / 按区间 | 决定是否需要 HLL；按日则日表直接相加即可 |
| Q2 | 跨日查询的**最大区间**是多少？ | 7 天 / 30 天 / 90 天 / 不限 | 决定 HLL 精度与是否要分档 |
| Q3 | HLL 误差上限可接受多少？ | 1% / 2% / 5% | 决定 `hll_precision`（14→0.81%，12→1.6%，10→3.25%） |
| Q4 | 车型维度是否参与去重？ | 参与 / 不参与 | 参与则 HLL 要按 (org, vehicle_type) 分组存，存储翻数倍 |
| Q5 | 历史数据要回填多久？ | 30 天 / 90 天 / 全量 | 决定回填窗口与首次构建成本 |
| Q6 | `approximate=true` 时前端怎么展示？ | 加"约"字 / 不变 / 隐藏 | 影响契约字段，需与前端约定 |

> 这 6 个问题不确认就写代码，最可能的结局是：表建好了、数算出来了，
> 但业务方说"我要的不是这个口径"，然后整张表推倒重来。

---

## 5. 验收标准（口径确认后）

| 项 | 标准 | 怎么验 |
|---|---|---|
| 日精确性 | 日值 = 明细 `COUNT(DISTINCT plate_key)` | 抽 3 天，逐日对拍 |
| 跨日近似 | HLL 估算与精确值的相对误差 ≤ 1% | 抽 7 天区间，精确算一遍对比 |
| 幂等 | 同一天重算两次，结果字节级一致 | 重跑 + 比对 |
| 不静默降级 | `plate_hll` 缺失时必须报错或标 `approximate` | 构造缺失样本 |
| 不冒充精确 | 跨日响应 `approximate=true` | 契约测试 |
| 双跑兼容 | 与现有 `vehicle.distinct_daily` 在日粒度上 0 差 | `gold/dualrun.py` 扩展一列 |

---

## 6. 与现有代码的衔接点

| 位置 | 现状 | 需要改什么 |
|---|---|---|
| `gold/registry.py` | 10 个 `KIND_COUNT_DISTINCT` | A 类改 `KIND_COUNT_ROWS`（需先验证等价）；B 类保留 |
| `gold/tables.py` | 9 张 Gold 表 | 新增 `dws_vehicle_distinct_1d` |
| `gold/compute.py` | 内存 `set()` 去重 | 日批改为写 HLL 草图（`datasketches` 或自实现） |
| `query/router.py` | `/metrics/vehicles` 读 Gold 列 | 多日区间改读 HLL 并标 `approximate` |
| `C-指标注册表.csv` | `vehicle.distinct_daily` 标"超 90d 近似" | 补 `plate_hll` 与精度说明 |

> 依赖：HLL 需要引入 `datasketches-cpp` 的 Python 绑定，或自己实现
> （约 200 行，但误差分析要写对）。**建议用成熟库**，不要自己写 HLL——
> 估计量的偏差校正很容易写错，而错了不会报错，只会让数字慢慢偏。

---

## 7. 结论与建议

1. **A 类（事件去重）不需要预聚合**，应该先确认能否改成 `count_rows`。
   这是成本最低、收益最直接的一步。
2. **B 类（主体去重）需要日粒度预聚合 + HLL**，但**必须先确认 §4 的 6 个口径问题**。
3. 在口径确认前，**不要动代码**。当前 `vehicle.distinct_daily` 的日粒度值是精确的，
   跨日查询由调用方自己保证不相加——这个约束已经写在注册表和 `09 §9.3` 里。
4. 如果业务方坚持"跨日也要精确"，那就只能全量扫明细，1 亿行下约 300 s 量级，
   不可能压进在线接口。这时唯一的选择是**把该查询挪到异步导出**（已有
   `/v1/exports` 通道），而不是硬优化。
