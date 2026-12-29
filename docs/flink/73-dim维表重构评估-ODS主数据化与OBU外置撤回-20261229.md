# dim 维表重构评估：ODS 主数据化、撤回 OBU 外置

> 日期：2026-12-29  
> 评估对象：
> - `car-monit-api` `docs/unified-lakehouse-v1` `2db7994`（含 `226fe57` 基础表补数 + `008_seed_merge_newmodel_sync.sql`）
> - `car-monit-backend` `master` `6b2aba0`
> - `car-monit-front-new` `master` `8e58028`
>
> 议题：① 基础表（ODS）数据变更后需手工同步 dim，能否直接用 ODS 表；② dim 中除 ODS 外的数据来自 seed 抽取，是否可作维度表；③ OBU 是否应从流水外置为 `dim_obu`。  
> 所有结论基于仓库代码、legacy dump `docs/jl_data01-26-11-30.sql` 实测统计、以及仓库既有验证报告；未实测项在 §9 标注。

---

## 1. 结论摘要

| 议题 | 结论 |
|---|---|
| 流水是否直接用 ODS 基础表 | **不直接 join ODS 宽表**，但**流水外键改为 ODS 基础表主键**，取消 `dim_*` 合并层。即“ODS 做唯一主数据源 + 流水存 ODS 数值主键”，不是“查询时 join ODS 的 varchar code”。 |
| dim 是否保留 | **不建议保留为独立合并表**。有权威源的（gantry/toll/section/org/service）回归 ODS；无权威源的（road/obu）先补主数据再决定；location 视 `zdata_location_dict` 为主数据后可保留。 |
| OBU 是否外置为 `dim_obu` | **撤回外置**。OBU 是卡片/交易级标识，不是车辆唯一属性；`dim_obu` 只从 1016 行 seed 反推、无 ODS 权威源。流水应保留 `obu_sn`/`obu_mac`（紧凑定长）。 |
| 当前 dim 能否作为维度表 | **大部分不能**：`dim_toll/dim_gantry/dim_section/dim_org/dim_road` 是多源合并缓存（含 location_dict、addcode、事实码、trail 站码等未审核数据），与前端 ODS 下拉口径不一致；只有 `dim_location`、清理后的 `dim_service_area` 有条件保留。 |

**一句话**：问题不是“该不该有维表”，而是“维表当前是 seed 反推的缓存，而非受治理的主数据”。目标形态是：**ODS 基础表 = 主数据（唯一写入口），流水 = ODS 主键 + 交易属性，dim 层取消**；OBU 因一对多且无权威源，必须留在流水。

---

## 2. 现状证据

### 2.1 ODS 基础表：行数少、主键为纯数值、可直接做窄外键

来自 `docs/jl_data01-26-11-30.sql` 逐行解析（脚本 `deploy/sql/legacy/opt2/analyze_ods_dim_relation.py`）：

| 基础表 | 行数 | 主键 | 主键范围 | 是否纯数值 |
|---|---:|---|---|---|
| `ods_szdn_gantry` | 1,558 | `id varchar(50)` | 1 – 1,943 | 是（1558/1558） |
| `ods_szdn_toll` | 327 | `id varchar(50)` | 1 – 626 | 是 |
| `ods_szdn_section` | 85 | `id varchar(50)` | 1 – 91 | 是 |
| `ods_yhgl_v_base_org` | 481 | `big_id varchar(50)` | 24,943 – 25,423 | 是 |
| `ods_szdn_gantry_ip` | 1,033 | `id int8` | 1 – 1,033 | 是 |
| `ods_szdn_toll_station_ip` | 302 | `id int8` | 40,005 – 40,308 | 是 |
| `ods_szdn_service` | 218 | `id varchar(50)` | 1 – 248 | 是（109 个 distinct code，存在重复行） |

结论：`gantry/toll/section` 主键可无损落入 `smallint`，`org` 可落 `int4`；用 ODS 主键替代 dim 的 `smallint` 代理键，列宽只增加 0–2 B，远小于 `docs/flink/31` P2 所述“名称外置每行省 150–300 B”。

### 2.2 dim 是多源合并产物，规模明显大于 ODS

`deploy/sql/legacy/opt2/002_dict_seed.sql` 的实际来源：

| dim 表 | seed 来源（按代码） | 行数（迁移后） |
|---|---|---|
| `dim_gantry` | `ods_szdn_gantry`(prio1) + `ods_szdn_gantry_ip` + `zdata_location_dict`(gantry 1,053) + `addcode`(249 码) + fee `gantryid` | 1,551 → **1,563**（`008` 后） |
| `dim_toll` | `ods_szdn_toll`(prio1) + `zdata_location_dict`(toll 336) + `addcode` + station + exit(入口/出口) + trail(入口/出口) + enter + fee `entollstationhex` | 912 → **917** |
| `dim_section` | `ods_szdn_section`(85) + `zdata_location_dict` + snapshot `sectioncode` + `ods_szdn_toll.section_code` + `ods_szdn_service` | — |
| `dim_org` | `ods_yhgl_v_base_org`(481) + `zdata_location_dict` + snapshot addcode + stationcapture + toll + gantry + service + section | — |
| `dim_road` | `ods_szdn_gantry.road_code` + `ods_szdn_section` + `ods_szdn_service` + `zdata_location_dict` + snapshot addcode（**无 ODS road 基础表**） | — |
| `dim_service_area` | `ods_szdn_service`(218 行/109 码) + `zdata_location_dict` service(255) | 109 |
| `dim_obu` | **仅** `fee_records.obusn/obumac`，`plate = min(split_part(vehicleplate,'_',1))` | 382 |
| `dim_location` | `zdata_location_dict`(1,644，沿用 `id` 作 `location_id`) + `002 §8.2` 补 `dim_gantry` 未收录门架码 + `§8.3` 轨迹点兜底 | 2,298 → **2,310** |

关键差额：

- `dim_toll` 917 行 vs `ods_szdn_toll` 327 行 → **约 590 行码不在 ODS 基础表**（`docs/flink/37` 第 90 行：912 = ODS 321 + location_dict 336 + 事实站码/站名对 + fee hex 补码）。
- `dim_gantry` 1,563 行 vs `ods_szdn_gantry` 1,558 行 → 有少量仅来自 location_dict/addcode 的码。
- `dim_location` 2,310 行 vs `zdata_location_dict` 1,644 行 → 660+ 行为补码/兜底。
- 仓库既有验证：`docs/flink/evidence/20261226-opt2-fullchain/validation_report.json` 记录 `dim_toll=912`、`dim_gantry=1551`、`dim_location=2298`。

### 2.3 dim 目前只能手工增量维护

全仓检索 dim 的写入点，只有两个：

1. `002_dict_seed.sql`：空库 bootstrap，用 `row_number() over (order by code)` **整表重新发号**；
2. `008_seed_merge_newmodel_sync.sql`：本次为 32 门架 / 6 收费站手工补的增量脚本。

`008` 的文件头明确写了为什么不能重跑 002：

> 002 是按 code 排序 `row_number()` 重新发号并整表 INSERT，已在切名后的事实表（`gantry_id/toll_id` 等 smallint 代理键）上引用现网维表 ID，整表重建会导致既有 ID 偏移、事实表外键全部错位；切名后事实表已丢弃原始 code 列，无法再按旧表重算。

`docs/flink/33` §4.2 也早已登记：“字典变更时的刷新策略……落地 opt2 时必须一起解决”。

→ 即：**dim 没有自动同步机制，每次基础表变更都要写一个手工脚本，且必须小心保留既有 ID。**

### 2.4 读写口径不一致：前端字典读 ODS，列表 join dim

- 字典下拉：`pro-business-api` 的 `OdsSzdnGantryMapper.xml` / `OdsSzdnTollMapper.xml` 直接 `FROM jl_data01.ods_szdn_gantry / ods_szdn_toll`；导出侧 `ExportTaskService.java:317` 也 `LEFT JOIN jl_data01.ods_szdn_gantry`。
- 事实列表：`OdsLwzxsfsjFeeRecords01Mapper.xml:327-331`、`OdsRtSzdnSnapshotFlowAddcodeMapper.xml:97-101`、`ZdataTrailTracksMapper.xml:77-78`、`TrafficDocumentLoader.java:53-106` 全部 join `dim_gantry/dim_section/dim_toll/dim_org`。

后果：dim 里 590 个非 ODS 收费站码、以及 location_dict/addcode 补出的门架，**前端下拉选不到**，但流水列表能显示。用户按 ODS 下拉筛选时，这批流水无法被筛出；反过来，按 dim 名称看到的数据在前端字典里不存在。这是“基础表补数→手工同步 dim”暴露出的直接业务问题。

### 2.5 ODS 自身也有覆盖缺口

`docs/flink/36` / `37` 记录的实测事实：

| 缺口 | 数据 |
|---|---|
| `ods_szdn_toll.hex_code` 覆盖 | 仅 16 行（共 321 行） |
| `fee.entollstationhex` 与 `ods_szdn_toll.hex_code` 匹配 | **0 / 1,016** |
| `station.orgcode` 与 `ods_yhgl_v_base_org.org_code` 匹配 | **0%** |
| `ods_szdn_gantry` 无 `device_ip` | IP 在 `ods_szdn_gantry_ip`（1,033 行） |
| 无 `ods_szdn_road` | `dim_road` 由 gantry/section/service/location_dict 拼出 |
| 无 OBU 基础表 | `dim_obu` 全部由 fee seed 反推 |
| `ods_szdn_service` 有重复 | 218 行 / 109 个 distinct code |

→ 所以“直接用 ODS”之前必须先补主数据；否则事实行会大面积关联不到名称。

---

## 3. OBU 专项：确认不适合外置

### 3.1 实测（legacy `ods_lwzxsfsj_fee_records_01`，1,016 行）

| 指标 | 结果 |
|---|---|
| 非空 `obusn` / `obumac` | 1,016 / 1,016 |
| distinct `obusn` / `obumac` | 382 / 382（基本 1:1） |
| distinct 车牌（去 `_颜色` 后缀） | 355 |
| `obusn` 长度 | 全部 16 位（1,016/1,016），全部为 16 位 hex |
| `obumac` 长度 | 全部 8 位（1,016/1,016），全部为 8 位 hex |
| **同一车牌对应多个 OBU** | **19 个车牌**；例如 `默A00000` → 6 个 OBU，`鲁ND3000`、`粤S2951R`、`浙A6P8U5`、`赣D25K89`、`闽C4879G`、`赣D0Z973`、`赣DD11765` 各 2 个 |
| 同一 OBU 对应多个车牌（本快照内） | 0 |
| `vehicleplate` 与 `obuvehicleplate` 不一致 | 0 |

### 3.2 判断

1. **一个车牌可以有多个 OBU**：19/355（5.4%）在仅 1,016 行的样本里就已出现，说明“换卡/多卡/补办”是真实存在的，`dim_obu.plate` 把 OBU→车牌压成单一属性，语义不成立。
2. **OBU 不是“车辆属性”，而是“卡片/交易属性”**：同车不同卡、同卡换车（快照内为 0，但不能证明长期 1:1）；把 OBU 做成维度后，任何换卡都会让历史行的 `obu_id → plate` 失真（历史交易应保留交易时点的卡信息，而不是当前卡档案）。
3. **`dim_obu` 无权威主数据源**：ODS 侧不存在 OBU 基础表；`002` 只从 1,016 行 fee seed 抽 382 个 `obusn`，`plate` 取 `min(vehicleplate)`；运行期 `Opt2OdsMapper.obuId()` 用 `obusn → dict.obuBySn` 反查，**新 OBU 不在 seed 中就写 NULL**，随后 API `join dim_obu` 时 `obusn/obumac` 直接丢失（`OdsLwzxsfsjFeeRecords01Mapper.xml:332`）。
4. **紧凑存储成本可接受**：`obusn` 16 位 hex → `bytea(8)`，`obumac` 8 位 hex → `bytea(4)`，共 12 B/行；100M/日约 **1.2 GB/日堆**，与“每行省 150–300 B 名称列”是同一量级内的可接受代价，且换来交易级正确性。
5. 若业务确实需要“OBU 卡档案/换卡历史”，应另建**权威卡表**（自然键 `obu_sn`，含发行方、绑定车辆、生效/失效时间、状态），流水存 `obu_sn` 或卡 ID；不能继续用 seed 反推的 `dim_obu` 兼职。

### 3.3 结论

**撤回 `dim_obu` 外置方案。** 流水保留 `obu_sn`、`obu_mac`（建议 `bytea(8)` / `bytea(4)` 或定长 char），不再把 `plate` 固化进 OBU 维度；`dim_obu` 删除或降级为只读卡档案（前提是有权威源）。`docs/flink/38` 也已指出出口表 `obuid` 被省略疑似遗漏，本次一并纠正。

---

## 4. dim 逐表评估：能否作为维度表

判定一个表能作为维度表，需同时满足：① 有权威主数据源；② 自然键稳定唯一且有约束；③ 属性是描述性的、不承载交易时点关系；④ 覆盖完整（事实行都能命中）；⑤ 有新增/改名/合并/失效的生命周期策略。

| dim 表 | 是否可作维度表 | 原因 |
|---|---|---|
| `dim_obu` | **否** | 无权威源；只从 seed 反推；19 个车牌多 OBU；把交易级卡片属性当车辆属性 |
| `dim_toll` | **否（当前）** | 10 源合并，约 590 行码不在 `ods_szdn_toll`；前端下拉只有 327 个；属“观察码目录”而非收费站主数据 |
| `dim_gantry` | **否（当前）** | 5 源合并；含 location_dict/addcode/fee 补码，未过主数据审核；与 ODS 下拉存在差集 |
| `dim_section` | **否（当前）** | 5 源聚合；含 snapshot/位置字典反推的 section，不在 `ods_szdn_section`（85 行） |
| `dim_org` | **否（当前）** | 8 源聚合；`station.orgcode` 与 ODS 机构编码 0% 匹配，靠拼凑 |
| `dim_road` | **否（当前）** | 无 ODS road 基础表；名称靠 `array_agg(order by road_name)` 任取，无权威值 |
| `dim_service_area` | **有条件可以** | 以 `ods_szdn_service` 为权威源、按 code 去重并定义优先级后可作维度；当前 218 行/109 码需先规范 |
| `dim_location` | **有条件可以** | `zdata_location_dict`（1,644 行）本即现网位置字典，可作主数据；但 660+ 行补码/兜底需固化为规则并审计 |

---

## 5. 目标架构

```
            ┌─────────────────────────────────────────┐
            │ ODS 基础表（唯一主数据，唯一写入口）        │
            │ ods_szdn_gantry / toll / section        │
            │ ods_yhgl_v_base_org / ods_szdn_service  │
            │ zdata_location_dict（位置）              │
            │ + 待补：road 主数据、OBU 卡档案（可选）    │
            └───────────────┬─────────────────────────┘
                            │ 数值主键（smallint/int4）
                            ▼
            ┌─────────────────────────────────────────┐
            │ 流水表（fee / snapshot / trail）          │
            │ gantry_id / section_id / toll_id /       │
            │ org_id / location_id（均指向 ODS 主键）   │
            │ obu_sn bytea(8) / obu_mac bytea(4)       │
            └───────────────┬─────────────────────────┘
                            │ 需要名称时
                            ▼
            ┌─────────────────────────────────────────┐
            │ 只读视图（兼容层，可选）                   │
            │ dim_gantry 等改为 view，不再存合并数据     │
            └─────────────────────────────────────────┘
```

要点：

1. **ODS 是唯一主数据**：新增门架/收费站/路段/机构只改 ODS，不再改 dim；前端下拉天然与流水口径一致。
2. **流水只存 ODS 数值主键**：`gantry_id/section_id/toll_id/org_id/location_id` 语义改为“ODS 主键”，不再是 `row_number` 代理键；`smallint/int4` 宽度不变。
3. **dim 层取消**：可先保留同名 **view**（`dim_gantry` = `ods_szdn_gantry` + `ods_szdn_gantry_ip` 补 IP 等），让 API/ES/Flink 平滑过渡，验证后删表。
4. **OBU 留在流水**：交易级信息不维度化；如需要卡档案，另建 `obu_card` 权威表。
5. **名称不再反范式到事实表**：保持 `docs/flink/31` P2 的收益（每行省 150–300 B），但名称改为 join ODS 或视图，不再 join 合并 dim。

---

## 6. 迁移路径

### 第 1 步：审计（必须先做，不改数据）

```sql
-- 1.1 dim 码 → ODS 主键映射与命中率
SELECT 'toll' AS dim, count(*) AS dim_rows,
       count(o.id) AS matched_ods,
       count(*) - count(o.id) AS not_in_ods
FROM jl_data01.dim_toll d
LEFT JOIN jl_data01.ods_szdn_toll o ON o.toll_code = d.toll_code
UNION ALL
SELECT 'gantry', count(*), count(o.id), count(*) - count(o.id)
FROM jl_data01.dim_gantry d
LEFT JOIN jl_data01.ods_szdn_gantry o ON o.gantry_code = d.gantry_code
UNION ALL
SELECT 'section', count(*), count(o.id), count(*) - count(o.id)
FROM jl_data01.dim_section d
LEFT JOIN jl_data01.ods_szdn_section o ON o.section_code = d.section_code;

-- 1.2 事实行受影响面（以收费流水为例）
SELECT count(*) AS fee_rows,
       count(*) FILTER (WHERE d.toll_code IS NOT NULL AND o.id IS NULL) AS toll_not_in_ods
FROM jl_data01.ods_lwzxsfsj_fee_records_01 f
LEFT JOIN jl_data01.dim_toll d ON d.toll_id = f.entry_station_id
LEFT JOIN jl_data01.ods_szdn_toll o ON o.toll_code = d.toll_code;

-- 1.3 OBU 多卡车牌
SELECT plate, count(DISTINCT obu_sn) AS obu_cnt, array_agg(DISTINCT obu_sn) AS obus
FROM jl_data01.ods_lwzxsfsj_fee_records_01
WHERE obu_sn IS NOT NULL
GROUP BY plate HAVING count(DISTINCT obu_sn) > 1;
```

产出：每张 dim 的 `matched / not_in_ods` 清单、受影响事实行数、OBU 多卡车牌清单。

### 第 2 步：ODS 主数据治理

- 审计中确认**有效**的非 ODS 码（如真实存在但漏采的收费站/门架）补入 ODS 基础表，带来源标记与审核人；
- 无效码（脏码、占位 `-1/0`、合并码）进入 `unmapped/quarantine` 表，不回填 ODS；
- 补 `device_ip`（`ods_szdn_gantry_ip`）、road 主数据（可从 `ods_szdn_section` 抽取并审核）、可选 OBU 卡档案；
- 给 ODS 加约束：`id` 转 `smallint/int4`（或加 `id_num GENERATED ALWAYS AS (id::int) STORED`）、`*_code` UNIQUE NOT NULL、禁止重灌改 id。

### 第 3 步：流水回填 ODS 主键

- 建映射表 `dim_id → dim_code → ods_pk`；
- 按分区回填流水表的 `gantry_id/section_id/toll_id/org_id/location_id`；无法映射的置 NULL 并记录到 `unmapped`；
- 索引定义不变（列仍是 smallint），只换取值域。

### 第 4 步：切换读路径

- `dim_*` 改为 view（基于 ODS + IP 表 + location 字典），API/ES/Flink 不改 SQL 即可先跑通；
- 验证：孤儿数 0、前端下拉集合 = 流水可筛集合、ES 文档名称字段与视图一致。

### 第 5 步：删除 dim 与手工脚本

- 确认无读依赖后 `DROP` dim 表与 `002/008` 同步脚本；
- 保留审计表、映射表、回滚脚本与 legacy 备份。

---

## 7. 风险与回滚

| 风险 | 说明 | 应对 |
|---|---|---|
| 非 ODS 码导致关联丢失 | 约 590 个 toll 码、少量 gantry/section 码不在 ODS | 第 1 步审计 + 第 2 步补码；无法补的置 NULL 并保留原始码列（或审计表）供回查 |
| ODS 主键被重灌改变 | `id` 是 varchar 业务主键，历史上有重灌 | 加不可变数值列 + 约束 + 变更流程，禁止改 id |
| 视图性能 | 视图含多表 join，热点查询可能变慢 | 视图只用于名称回填（按主键点查），不做范围过滤；必要时用物化视图 |
| ES 文档缺名称 | 投影依赖 dim join | 先切视图，ES 回填后校验名称一致再删表 |
| OBU 占用空间 | 12 B/行 × 100M/日 | 已知代价；用 `bytea` 而非 varchar，避免 TOAST |
| 回滚 | 切读后发现问题 | 保留 legacy 表与映射表，按分区反向回填；dim 表删除前保留 dump |

---

## 8. 验收标准

1. `dim_*` 与 ODS 的码差集为 0，或差集行全部登记在 `unmapped/quarantine` 并有人工结论。
2. 流水表所有 `*_id` 均能在对应 ODS 基础表命中（孤儿数 0，允许显式 NULL 且有登记）。
3. 前端字典下拉集合 = 流水列表可筛选集合（按 code 抽样比对）。
4. `dim_obu` 已删除或明确降级；流水 `obu_sn/obu_mac` 非空率与 legacy 一致（1,016/1,016）。
5. 列表/导出/ES 回填的名称与 ODS 视图一致（抽样 + 全量 count 比对）。
6. 索引与查询计划不退化（`EXPLAIN` 对比切换前后，关键查询仍走 B-tree/覆盖索引）。

---

## 9. 证据与复现

| 证据 | 位置 |
|---|---|
| ODS 行数/主键范围、OBU-车牌关系、service code 重复 | `deploy/sql/legacy/opt2/analyze_ods_dim_relation.py` 运行输出 |
| dim seed 来源与优先级 | `car-monit-api/deploy/sql/legacy/opt2/002_dict_seed.sql` |
| dim 手工增量同步与 ID 不可重发原因 | `car-monit-api/deploy/sql/legacy/opt2/008_seed_merge_newmodel_sync.sql`、同目录 `README.md` |
| dim 行数（912/1551/2298） | `car-monit-api/docs/flink/evidence/20261226-opt2-fullchain/validation_report.json` |
| dim_toll 构成与 0/1016 hex 匹配 | `docs/flink/37-雪花ID主键与opt2表结构迁移落地.md` 第 90–91、180 行 |
| ODS 覆盖缺口（hex 16 行、org 0% 匹配） | `docs/flink/36-表结构迁移工作量评估与落地方案.md` §2.3、§3.2 |
| 字典刷新策略未解决 | `docs/flink/33-流水表与轨迹表全链路优化v2-25M实测.md` §4.2 |
| OBU 字段省略记录 | `docs/flink/38-opt2字段缺失核对与去除理由.md` 第 110、235–313 行 |
| 前端字典读 ODS | `pro-business-api/.../mapper/xml/OdsSzdnGantryMapper.xml`、`OdsSzdnTollMapper.xml`、`ExportTaskService.java:317` |
| 列表 join dim | `OdsLwzxsfsjFeeRecords01Mapper.xml:327-332`、`OdsRtSzdnSnapshotFlowAddcodeMapper.xml:97-101`、`ZdataTrailTracksMapper.xml:77-78`、`TrafficDocumentLoader.java:53-106` |

复现：

```bash
git clone --depth=40 -b docs/unified-lakehouse-v1 https://github.com/kai-cn/car-monit-api.git
cd car-monit-api
python3 deploy/sql/legacy/opt2/analyze_ods_dim_relation.py docs/jl_data01-26-11-30.sql
```

### 未实测/待确认

- dim 与 ODS 的**精确码差集**未在数据库上跑（本次用行数差与代码来源推断，精确值需执行 §6 第 1 步 SQL）；
- 生产库真实行数（非 legacy 1,016 行样本）未获取，OBU 多卡比例可能更高；
- ODS `id` 在历史重灌中是否曾变更，需查运维记录；
- 视图替代 dim 后的查询计划与延迟未压测。
