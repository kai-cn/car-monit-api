# opt2 迁移落地脚本（雪花 big_id 主键 + opt2 表结构）

> 对应报告：[37-雪花ID主键与opt2表结构迁移落地.md](../../../../docs/flink/37-雪花ID主键与opt2表结构迁移落地.md)
> 评估基线：[36-表结构迁移工作量评估与落地方案.md](../../../../docs/flink/36-表结构迁移工作量评估与落地方案.md)
> dim 重构评估：[73-dim维表重构评估-ODS主数据化与OBU外置撤回-20261229.md](../../../../docs/flink/73-dim维表重构评估-ODS主数据化与OBU外置撤回-20261229.md)
> 目标库：WSL `cmt-pg18`（PostgreSQL 18.7 + Citus 14.2），库 `traffic`，schema `jl_data01`

## 文件

| 文件 | 作用 |
|---|---|
| `000_legacy_seed_merge_c.sql` | legacy 种子合并补丁：以 J（`jl_data01`）为主基准，补入 C（`carmonitdb.sql` 早期快照）独有的 32 条门架（`ods_szdn_gantry` id 1912~1943）+ 6 条收费站（`ods_szdn_toll` id 621~626），同 id 字段冲突保持 J 不变，`ON CONFLICT (id) DO NOTHING` 幂等（历史脚本） |
| `010_sync_backend_base_20261229.sql` | 以 backend `carmonitdb-2026-12-29` 导出为准覆盖 API 基础表：`ods_szdn_gantry` 1558、`ods_szdn_toll` 327、`ods_szdn_section` 85、`ods_yhgl_v_base_org` 481、`dwd_lczt_fwqjcxx` 218；新增 `ods_szdn_toll_hex` 1764 行；与 `docs/jl_data01-2026-12-29.sql` 保持一致，幂等可重复执行 |
| `011_merge_backend_flow_20261229.sql` | 合并 backend `carmonitdb-2026-12-29` 中与 API legacy 流水表非子集的 4 张流水表数据：`snapshot_flow_addcode` +200、`provcapture` +200、`stationcapture` +200、`province_border_vehicle_weight` +200，共 +800 行；backend 其余流水表经逐行比对均为 API 子集，不重复写入；幂等可重复执行 |
| `008_seed_merge_newmodel_sync.sql` | 将合并后的 legacy 门架/收费站增量同步到新模型 `dim_toll`/`dim_gantry`/`dim_location`：保留既有 smallint 代理键 ID（避免事实表引用错位），按 002 优先级刷新既有行属性，缺失码以 `max(id)+1` 追加，可重复执行 |
| `001_shadow_ddl.sql` | 元数据表（`opt2_*`）、雪花编解码函数、`opt2_ip2int/opt2_hex2bigint`、8 张 `dim_*`、11 张 `*_opt2` 影子表 + 索引 + `zdata_trail_fitting_opt2` 日分区（按 legacy extime 范围自动建 59 个日分区 + default）。可重复执行（先 DROP 影子对象） |
| `002_dict_seed.sql` | 字典种子：`dim_road/section/org/toll/gantry/service_area/obu/location`（维表 ∪ 事实表码/名称对 ∪ 兜底补码）+ `opt2_code_map`（13 个枚举域） |
| `003_transform_ods.sql` | 8 张 ODS/Outbox 表 SQL 变换（addcode/prov/station/fee/enter/exit/cxzt/outbox），按 `opt2_id_alloc` 关联雪花 `big_id`，未映射项写 `opt2_unmapped` |
| `migrate_opt2.py` | 编排：001 → 002 → 雪花 ID 分配（`opt2_id_alloc`/`opt2_id_map`）→ 003 → weight/trail Python 变换 → `opt2_migration_progress` |
| `validate_opt2.py` | 行数/列数/雪花布局与事件时间一致/业务唯一/金额重量守恒/字典孤儿/码表覆盖/轨迹 codec v2 逐点回环/称重轴重逐行回环 + 39 号补列/ext 逐列 md5 全量比对 + enter/exit/ext 金额「分」原值守恒校验，写 `opt2_validation_results` 并输出 JSON |
| `009_ods_pk_integer_id.sql` | ODS 基础表主键整型化：`big_id→id`、`varchar(50)/int8→smallint/integer`、非数字/前导零冲突/溢出预检、`CHECK (id > 0)`、`<表>_id_seq` 自增默认值（起点 max+1000），幂等可重跑 |
| `check_old_api_code_maps.py` | 按 193b14c3（1 年前 API）实际 code map 键（toll_code∪state_code_merge、gantry_code、location raw_code、section_code）复核 legacy 映射缺失，含轨迹点/旧 SQL 直连统计 |
| `check_legacy_ods_coverage.py` | 对比 legacy SQL 中 ODS 基础表 code 与流水种子 code（gantry/hex/toll/state_code/section/org/service/location），输出缺失集合与受影响行数，不连库 |
| `repro_009_ods_pk_integer_id.py` | 009 的实机复现：灌入 legacy 7 张基础表 → 注入坏主键验证预检 → 连跑两次验证幂等/类型/行数守恒/自增取号 |
| `analyze_ods_dim_relation.py` | 只读分析 legacy dump：ODS 基础表行数/主键范围/纯数值性、`ods_szdn_service` code 重复、收费流水 `obusn/obumac/vehicleplate` 一对多关系（为 73 号 dim 重构评估提供证据，不连库、不写库） |
| `004_cutover.sql` | 切名：legacy → `*_legacy`，`*_opt2` → 原表名（事务内） |
| `005_rollback.sql` | 回滚：反向改名，legacy 数据未删可完整恢复 |
| `007_runtime_helpers.sql` | 运行时只读解码函数：`opt2_int2ip`（IP 回环）、`opt2_axle_array_json`（轴重 JSON）、`opt2_trailpoints_json`（codec v2 → 标准 JSON 数组并补齐位置/路段编码），全部对象带 `jl_data01.` 全限定名，切名前后均可执行 |
| `006_column_comments.sql` | 全量字段注释：11 张 opt2 表 + 8 张 `dim_*` + 6 张 `opt2_*` 元数据表（表注释 + 逐列注释），并把 `zdata_trail_fitting` 列注释同步到全部分区；在切名后最终表名上执行，可重复执行 |
| `cutover_smoke.py` | 切名/回滚/再切名演练 + 列数/分区/约束/索引 `EXPLAIN` 冒烟（最终切名后自动执行 `006_column_comments.sql`） |

## 与 `car-monit-flink/deploy/sql/opt2/` 的差异（36 号文档 B1~B7 的落地决策）

| 阻塞 | 落地决策 |
|---|---|
| B1/B2 | 影子表列名与 legacy→opt2 映射后的最终列完全一致；读写代码改造另立任务（本轮只落 DB 侧） |
| B3 | `zdata_trail_fitting_opt2` 按 `extime` 日分区，`PK(big_id, extime)`、`UNIQUE(cid, extime)` 均含分区键 |
| B4 | 保留 `UNIQUE(cid, extime)`（修复 E-9 重复插入问题） |
| B5 | `search_sync_outbox_opt2` 统一 13 列、`status smallint`（0=PENDING / 1=SENT / 2=FAILED）、`UNIQUE(event_id)`、部分索引 `WHERE status=0`；payload 保持原 JSON（v4 字段改名延期） |
| B6 | `terminal_no/terminal_trans_no` 改 `bigint`（hex→bit(48)，可逆）；`fee.rate_version` 保留 `smallint` 但经 `opt2_code_map('fee_rate_version')` 无损映射 4 个含竖线原值；`weight.vehicle_color/vehicle_type` 经码表映射（`Z`/`X99`→0） |
| B7 | 新建 `ods_raw_event_archive_opt2`（空表起步）；`dim_service_area` 补 `service_code`；`weight.location_id` 改 `integer` 对齐 `dim_location.location_id` |

## 雪花主键口径

- 布局：`1 位符号(0) | 41 位毫秒（epoch=1704067200000=2024-01-01T00:00:00Z）| 10 位 worker_id | 12 位序列`，与 18 号文档及四端生成器一致。
- 迁移期：`migrate_opt2.py` 以 `worker_id=0`，按各表事件时间升序（同时间按旧键排序）生成，保证同表内 `big_id` 单调、同毫秒序列自增、4096 溢出逻辑时间 +1ms；legacy timestamp 无时区按 `Asia/Shanghai` 解释。
- 旧键→新雪花 ID 全量记录在 `opt2_id_map(table_name, old_key, new_big_id, reason)`（6,890 行），迁移期分配在 `opt2_id_alloc`。
- 11 张表物理主键：10 张 `big_id`，outbox 为 `id`；轨迹为 `(big_id, extime)` 复合主键。原业务键保留唯一约束（`datauuid`/`event_id`/`(cid, extime)`）。
- 运行时新写入仍由四端雪花生成器产生（见 18 号文档）；数据库侧仅提供 `opt2_snowflake_encode/decode` 供校验与运维排查。

## 复现（WSL）

```bash
cd /mnt/d/work/IdeaProjects/car-monit-api
export PGPASSWORD=pg-test-2026 PGCLIENTENCODING=UTF8

# 0) 前置：traffic.jl_data01 已恢复基准 dump（见 37 号文档 §5 步骤 1，含 PG18 shim）
# 1) 全量重建影子表 + 字典 + 雪花分配 + 变换
cd deploy/sql/legacy/opt2
python3 migrate_opt2.py
# 2) 校验（输出 JSON，写入 opt2_validation_results）
python3 validate_opt2.py > /tmp/validation_report.json
# 3) 切名 / 回滚 / 再切名演练（最终 opt2 live，并自动补全字段注释）
python3 cutover_smoke.py > /tmp/cutover_smoke_report.json
# 单独补字段注释（可重复执行）
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1 -f 006_column_comments.sql
```

## 39 号重设计扩展（已合入，见 docs/flink/39-opt2省略与疑似遗漏字段重设计.md）

> opt2 基础之上扩展：
> 主表补 18 列（10 张主表合计 244 → 262 列）+ 新增 4 张 1:1 扩展表（`prov_ext` 9 列 / `fee_ext` 75 列 / `enter_ext` 8 列 / `exit_ext` 22 列）。
> `001/002/003/004/005/006`、`migrate_opt2.py`、`validate_opt2.py`（268 项校验）、`cutover_smoke.py` 均已同步。
> 扩展表命名：迁移期为 `*_ext_opt2`，切名后为 `*_ext`（无 legacy 对应表，切名只改 ext 表名不改 legacy）。
> 所有脚本支持环境变量 `PGDATABASE` 指定库（默认 `traffic`）；隔离验证库 `opt2_design` 可用
> `docs/flink/evidence/20261224-opt2-migration/design/run_design_verify.sh` 一键重建复现。
>
> **金额口径更正（2026-12-25 用户明确确认）**：`feeRecords`（收费流水主表及 ext 金额列）的钱单位是**分**，按原值 `round(col)::integer` 保留，**不乘 100、也不除以 100**；非金额列（里程、重量）保持原整数化缩放；`enter`/`exit` 金额单位同样为**分**（2026-12-26 用户确认）：`enter.trans_fee`、`exit.fee/pay_fee/trans_fee/discount_fee` 及 `exit_ext.obu_total_amount/obu_total_discount_amount/prov_fee/short_fee` 均按原值 `round(col)::integer` 整数化，不 ×100/÷100，并由 `validate_opt2.py` 16b/16c 逐行/合计/最大值守恒校验。此前文档写「金额单位为元（用户已确认）」为错误记录，已更正。
> 原说明中的数值整数化规则为：`round(col)::integer`；
> 基准小数部分全为 0，整数化无损）；ext 表数字/金额列由 `numeric` 统一整数化与主表对齐，
> 仅 `balance_after`/`balance_before`/`card_fee_sum_after`/`card_fee_sum_before` 因 max `4,294,967,295.00` 超 int4 用 `bigint`。
> 比例/坐标缩放列维持原口径（`fee_rate`/`load_rate` ×10000、`lon`/`lat` ×1000000，非金额）。

## legacy 种子数据合并记录（2026-12-29）

> @author Tencent Hunyuan Hy
> @date 2026-12-29 18:55:00

**口径**：以 J（`docs/jl_data01-26-11-30.sql`，即 `traffic.jl_data01` 基准）为主；C（早期 legacy 快照 `carmonitdb.sql`）中与 J 无交集的数据（按主键 `id` 判定）补入 J；同 `id` 字段值冲突保留 J 不改。

| 项 | 结果 |
|---|---|
| C 独有数据 | 仅 2 张表：`ods_szdn_gantry` 32 行（id 1912~1943，G76/S81 门架）、`ods_szdn_toll` 6 行（id 621~626，S81 收费站，`open_date` 为 NULL）；其余表 C 独有行 = 0、C 独有非空字段 = 0 |
| 补入方式 | `000_legacy_seed_merge_c.sql`：`INSERT ... ON CONFLICT (id) DO NOTHING`（幂等）；同时以同样行追加进权威基准 dump `docs/jl_data01-26-11-30.sql`（头部注释标注合并基准），重建基准即含合并结果 |
| 最早权威基准 | `docs/jl_data01-26-02-11.sql`：由 `D:\jl_data01.sql`（Navicat 2026-02-11 最早快照，44 表，CRLF/UTF-8）补入同样的 32 门架 + 6 收费站行后入库托管，`ods_szdn_gantry` 1526→1558、`ods_szdn_toll` 321→327；与 `docs/jl_data01-26-11-30.sql` 的共有表逐行完全一致（仅 11-30 快照多出 12 张后续新增表及 `addcode` +36 行等运行期数据），因此 opt2 迁移复现仍以 11-30 快照为准，legacy 最早基线追溯/API legacy 表初始化以 02-11 快照为准；38 条新增 INSERT 已在临时表事务中试跑通过（32/6 行，ROLLBACK 无残留） |
| 冲突保留 J 的字段 | gantry `hex_code`（2 行：id 1897 J `386F23` vs C `386F25`、id 1898 J `396F24` vs C `396F26`）；section `open_date`(85)/`start_pile_no`(53)/`end_pile_no`(82)/`mileage`(79)；toll `open_date`(260)；`zdata_location_dict` 时间精度差异；`ods_yhgl_v_base_org` `big_id`/`load_time` |

**执行结果（WSL `cmt-pg18` → `traffic` schema `jl_data01`）**：

1. 执行 `000_legacy_seed_merge_c.sql`：`ods_szdn_gantry` 1526 → 1558（+32），`ods_szdn_toll` 321 → 327（+6）；重复执行 `INSERT 0 0`（幂等）。
2. 新模型同步（`008_seed_merge_newmodel_sync.sql`）——未直接重跑 `002_dict_seed.sql` 的原因：002 按 `row_number() over (order by code)` 整表发号并整表 INSERT，切名后的事实表已只保存 smallint 代理键（无原始 code 列），重跑会使既有维表 ID 偏移、事实引用错位且维表主键冲突。因此 008 采用「保留既有 ID + 按 002 优先级（`ods_szdn_*` 为 prio 1）刷新既有行 + 缺失码 `max(id)+1` 追加」的幂等增量口径：
   - `dim_toll`：912 → 917；既有 1 行按 prio 1 刷新（id 788 `S0081360050030`：名称 `江西崇义南站`→`崇义南收费站`、`org_id` 补 421、`source` `trail_exit`→`ods_szdn_toll`）；新增 5 行 id 913~917（`S0081360040010` 黄坑 / `S0081360040020` 左安 / `S0081360050010` 水岩 / `S0081360050020` 阳明湖 / `S0081360050040` 浮江）。
   - `dim_gantry`：1551 → 1563；既有 20 行（原来自 `zdata_location_dict`）按 prio 1 刷新：补 `hex_code` 18 行、`pile_no` 恢复 `Kxxx+xxx` 格式 20 行，ID 与 `device_ip` 不变；新增 12 行 id 1552~1563（原 J 与 location_dict 均无的站前/虚拟门架，`S0081360050002*/0004*/0007*/0009*`、`S0081360040002*/0004*`，`toll_id` 关联上一步新增收费站）。
   - `dim_location`：2298 → 2310；按 002 §8.2 口径追加 `dim_gantry` 未收录的 12 个门架码，id 2300~2311。6 个新增收费站未补入 `dim_location`（与 002 原口径一致：只有 `zdata_location_dict` 里的 toll 才进 `dim_location`，基线中另有 11 个 legacy 收费站同样不在该表）。
   - 事实表（`ods_lwzxsfsj_fee_records_01` 100000、`ods_rt_szdn_snapshot_flow_addcode` 120000、`ods_lwzxsfsj_fee_station_enter_01` 15000）行数未变，既有引用不受影响。
3. 复核：`000` 与 `008` 二次执行均为 `0 行` 变更；legacy 门架/收费站到 `dim_gantry`/`dim_toll` 孤儿数 = 0；32 个新增门架均能在 `dim_gantry` 与 `dim_location` 命中，6 个新增收费站均能在 `dim_toll` 命中，门架→收费站 `toll_id` 引用一致数 = 0 异常。

