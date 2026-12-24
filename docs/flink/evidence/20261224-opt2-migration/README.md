# 2026-12-24 雪花 ID 主键 + opt2 表结构迁移落地证据

> 对应报告：[37-雪花ID主键与opt2表结构迁移落地.md](../../../37-雪花ID主键与opt2表结构迁移落地.md)
> 目标库：WSL `cmt-pg18`（PostgreSQL 18.7 + Citus 14.2）/ `traffic` / schema `jl_data01`
> 输入：`docs/jl_data01-26-11-30.sql`（56 表 / 6,890 行目标数据 / 5,610 行字典源）

## 文件清单

| 文件 | 说明 |
|---|---|
| `00_pre_env.txt` / `00_pre_tables.txt` | 迁移前（旧 benchmark 残留 jl_data01：100M 行 addcode 等 33 表）环境与表体积快照 |
| `01_drop_and_shim.log` | `DROP SCHEMA jl_data01 CASCADE` + `CREATE SCHEMA` + PG18 兼容 shim 执行日志 |
| `01_restore.log` | `psql -f docs/jl_data01-26-11-30.sql` 完整输出（0 ERROR，56 表恢复） |
| `baseline_profile.json` | 10 张目标表逐列画像（非空/基数/取值分布） |
| `probe_values.out.txt` | 迁移前关键取值探针（车道后缀、站码形态、UUID 形态、车牌后缀、脏值等） |
| `02_ddl.log` / `03_dict.log` | `001_shadow_ddl.sql` / `002_dict_seed.sql` 执行输出 |
| `04_migrate.log` | `migrate_opt2.py` 执行输出（分配/变换行数） |
| `validation_report.json` | `validate_opt2.py` 完整报告（127 项检查全过 + 轨迹 codec/字典/未映射/体积摘要） |
| `cutover_smoke_report.json` | 切名 → 冒烟（列数/分区/约束/EXPLAIN）→ 回滚 → 再切名 全流程结果 |
| `final_state.txt` | 最终态快照：表清单/行数/60 日分区/约束索引/雪花解码范围/校验汇总/未映射/进度/字典/legacy 保留表 |
| `column_comments_verify.txt` | 全量字段注释校验：25 张表（11 opt2 + 8 dim + 6 opt2_* 元数据）逐表列注释覆盖 100%、表注释 25/25、分区列注释同步抽查 |
| `column_set_diff.json` | 原始列集合差异（legacy vs opt2，名称级 397 dropped / 161 added） |
| `field_diff_matrix.csv` | **480 列逐列归属矩阵**（表/列/类型/非空行数/归属/类别/目标列/理由，UTF-8 BOM） |
| `field_diff_report.json` | 字段归属汇总、逐表统计、14 个疑似遗漏字段与全量明细 |
| `field_diff_summary.txt` | 字段归属人读摘要（保留 217 / dim 32 / 拆分 3 / 去除 228 = 480） |
| `probe_missing_fields.txt` | 缺失字段关键事实探针（fee.cid/vehicletype/transfee 非空数、exit.splitprovince distinct、obuid 匹配数等） |
| `summary_compare.txt` | 体积与列数对比（legacy vs opt2） |
| `scripts/00_pg18_compat_shim.sql` | PG18 恢复 dump 的兼容 shim（`int1` domain、`pg_systimestamp()`） |
| `scripts/profile_baseline.py` / `profile_trailpoints.py` / `probe_values.py` / `inspect_schema.py` | 基线画像与取值探针脚本 |
| `scripts/psql_run.sh` / `final_state.sql` / `summary_compare.sql` / `verify_column_comments.sql` | psql 执行封装、最终态快照 SQL、字段注释覆盖率校验 SQL |
| `scripts/compare_columns.py` / `analyze_field_diff.py` / `probe_missing_fields.sql` | 列集合差异、480 列归属分类、缺失字段事实探针 |

迁移脚本本体在 `pro-business-api/src/main/resources/sql/opt2/`（001~005、`migrate_opt2.py`、`validate_opt2.py`、`cutover_smoke.py`）。

## 复现顺序（WSL，`cmt-pg18` 在跑、`traffic` 库可连 `127.0.0.1:5433`）

```bash
cd /mnt/d/work/IdeaProjects/car-monit-api
export PGPASSWORD=pg-test-2026 PGCLIENTENCODING=UTF8

# 1. 重建 jl_data01 并加载基准 dump（openGauss→PG18 shim）
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -c 'DROP SCHEMA IF EXISTS jl_data01 CASCADE'
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -c 'CREATE SCHEMA jl_data01'
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1 \
  -f docs/flink/evidence/20261224-opt2-migration/scripts/00_pg18_compat_shim.sql
psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -f docs/jl_data01-26-11-30.sql > /tmp/restore.log 2>&1

# 2. 画像/探针（可选）
cd docs/flink/evidence/20261224-opt2-migration/scripts
python3 profile_baseline.py > ../baseline_profile.json
python3 probe_values.py > ../probe_values.out.txt

# 3. 迁移 + 校验 + 切名演练
cd /mnt/d/work/IdeaProjects/car-monit-api/pro-business-api/src/main/resources/sql/opt2
python3 migrate_opt2.py
python3 validate_opt2.py > /tmp/validation_report.json
python3 cutover_smoke.py > /tmp/cutover_smoke_report.json
```

> 注：`psql` 在 Windows Git Bash 调用 WSL 时需 `MSYS_NO_PATHCONV=1` 或直接使用 `scripts/psql_run.sh`。
