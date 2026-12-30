# 2026-12-30 实机复现脚本与证据

## 目标
- backend 12-29 作为基础数据基准；API 最新合并 29 号作为 legacy 基准
- API 去 dim 表，流水/轨迹直接关联 ODS 主键
- 轨迹 codec v3 / 版本管理 / 流水回溯 / pointUuid 回查
- 实机跑通 PG → Flink CDC → ES → Iceberg 数据链路并留存证据

## 脚本
- `init_jl29.sh`：重建 PostgreSQL `jl_data01`（legacy 29 号合并导出 + opt2 001~010 + trail v3 回填与切读）
- `build_api_flink.sh`：Maven 构建 unified-contract、API、Flink 模块
- `install_download.sh` / `install_download2.sh`：下载 Flink/Kafka/ES 等实机依赖
- `sync_api_base_data.py`：从 backend 导出同步基础表到 API legacy SQL
- `merge_flow.py`：合并 backend 非子集流水到 API legacy SQL
- `parse_sql.py` / `parse_mysql.py` / `diff_rows.py` / `compare_tables.py`：导出 SQL 解析与逐行对比
- `analyze_diff.py` / `analyze_all.py` / `analyze_flows.py`：表/行差异分析

## 证据
- `evidence/restore29.log`：legacy 29 号合并导出恢复日志
- `evidence/migrate_opt2.log`：opt2 001~003 迁移日志
- `evidence/009.log`：ODS 主键整型化迁移日志
- `evidence/010.log`：去 dim 迁移日志
- `evidence/v3_migrate.log`：身份 v3、轨迹 v3 回填、切读日志
- `evidence/pg-init.log`：PostgreSQL 初始化日志
- `evidence/audit_after_dedim.log`：去 dim 迁移终态核验（审计行数、FK 空值、orphan=0、OBU 回填、位置字典吸收、轨迹 v3）

## 说明
- 脚本按自身位置推导仓库根目录（`SCRIPT_DIR/../../..`），不再硬编码 `/tmp`；实机工作目录现为 `/workspace/car-monit-api`。
- 日志默认输出到 `/workspace/.local/logs`（可用 `LOG_DIR` 覆盖）。
- 运行日志以实机输出为准，未做删改；`evidence/` 下历史日志中的 `/tmp/api-latest` 为当时路径，仅作记录。
- 2026-12-30 复测修复：`10-ods-pk-fk.sql` 中“未映射 FK 置 NULL”的 `NOT EXISTS` 子查询未限定 `m.new_id IS NOT NULL`，
  导致映射表中 `new_id IS NULL` 的行仍被命中、旧 dim 外键值原样保留（可能与新 ODS 主键撞号）。
  修复后重跑 `init_jl29.sh`，各表 FK 空值与 `ods_fk_remap_audit` 行数一致，非空 FK 在 ODS 主表中 0 孤儿。
