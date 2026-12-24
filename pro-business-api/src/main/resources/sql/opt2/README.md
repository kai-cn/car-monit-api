# opt2 迁移落地脚本（雪花 big_id 主键 + opt2 表结构）

> 对应报告：[37-雪花ID主键与opt2表结构迁移落地.md](../../../../../../docs/flink/37-雪花ID主键与opt2表结构迁移落地.md)
> 评估基线：[36-表结构迁移工作量评估与落地方案.md](../../../../../../docs/flink/36-表结构迁移工作量评估与落地方案.md)
> 目标库：WSL `cmt-pg18`（PostgreSQL 18.7 + Citus 14.2），库 `traffic`，schema `jl_data01`

## 文件

| 文件 | 作用 |
|---|---|
| `001_shadow_ddl.sql` | 元数据表（`opt2_*`）、雪花编解码函数、`opt2_ip2int/opt2_hex2bigint`、8 张 `dim_*`、11 张 `*_opt2` 影子表 + 索引 + `zdata_trail_fitting_opt2` 日分区（按 legacy extime 范围自动建 59 个日分区 + default）。可重复执行（先 DROP 影子对象） |
| `002_dict_seed.sql` | 字典种子：`dim_road/section/org/toll/gantry/service_area/obu/location`（维表 ∪ 事实表码/名称对 ∪ 兜底补码）+ `opt2_code_map`（13 个枚举域） |
| `003_transform_ods.sql` | 8 张 ODS/Outbox 表 SQL 变换（addcode/prov/station/fee/enter/exit/cxzt/outbox），按 `opt2_id_alloc` 关联雪花 `big_id`，未映射项写 `opt2_unmapped` |
| `migrate_opt2.py` | 编排：001 → 002 → 雪花 ID 分配（`opt2_id_alloc`/`opt2_id_map`）→ 003 → weight/trail Python 变换 → `opt2_migration_progress` |
| `validate_opt2.py` | 127 项校验（行数/列数/雪花布局与事件时间一致/业务唯一/金额重量守恒/字典孤儿/码表覆盖/轨迹 codec v2 逐点回环/称重轴重逐行回环），写 `opt2_validation_results` 并输出 JSON |
| `004_cutover.sql` | 切名：legacy → `*_legacy`，`*_opt2` → 原表名（事务内） |
| `005_rollback.sql` | 回滚：反向改名，legacy 数据未删可完整恢复 |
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
cd pro-business-api/src/main/resources/sql/opt2
python3 migrate_opt2.py
# 2) 校验（输出 JSON，写入 opt2_validation_results）
python3 validate_opt2.py > /tmp/validation_report.json
# 3) 切名 / 回滚 / 再切名演练（最终 opt2 live，并自动补全字段注释）
python3 cutover_smoke.py > /tmp/cutover_smoke_report.json
# 单独补字段注释（可重复执行）
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1 -f 006_column_comments.sql
```

## 未提交的工作树扩展（重设计，见 docs/flink/39-opt2省略与疑似遗漏字段重设计.md）

> 当前工作树（未提交 git）已在原 opt2 基础上扩展：
> 主表补 18 列（10 张主表合计 244 → 262 列）+ 新增 4 张 1:1 扩展表（`prov_ext` 9 列 / `fee_ext` 75 列 / `enter_ext` 8 列 / `exit_ext` 22 列）。
> `001/002/003/004/005/006`、`migrate_opt2.py`、`validate_opt2.py`（268 项校验）、`cutover_smoke.py` 均已同步。
> 扩展表命名：迁移期为 `*_ext_opt2`，切名后为 `*_ext`（无 legacy 对应表，切名只改 ext 表名不改 legacy）。
> 所有脚本支持环境变量 `PGDATABASE` 指定库（默认 `traffic`）；隔离验证库 `opt2_design` 可用
> `docs/flink/evidence/20261224-opt2-migration/design/run_design_verify.sh` 一键重建复现。
>
> **金额口径（业务已确认，单位：元）**：主表金额/数字列统一 `integer`（`round(col)::integer`，不做 ×100 存分；
> 基准小数部分全为 0，整数化无损）；ext 表数字/金额列由 `numeric` 统一整数化与主表对齐，
> 仅 `balance_after`/`balance_before`/`card_fee_sum_after`/`card_fee_sum_before` 因 max `4,294,967,295.00` 超 int4 用 `bigint`。
> 比例/坐标缩放列维持原口径（`fee_rate`/`load_rate` ×10000、`lon`/`lat` ×1000000，非金额）。
