# 2026-12-20 WSL PG18 重跑：UUIDv7 主键与表结构字段优化证据（35 号文档）

> @author Tencent Hunyuan Hy
> @date 2026-12-20 21:32:00
> @description: 在 WSL openEuler 的 cmt-pg18（PostgreSQL 18.7 + Citus 14.2）上重跑 25M 行
>   表结构字段优化（legacy/compact，4 索引）与 UUIDv7 主键形态矩阵（4 索引 / 仅主键）。
> @dependencies: docs/flink/35-WSL-PG18重跑UUIDv7主键与表结构优化.md、
>   car-monit-lakehouse/scripts/pg18-schema-opt.sh、car-monit-lakehouse/scripts/pg18-columnar-100m.sh

## 口径

- 容器 `cmt-pg18`，库 `bench`（测试后已删除；扩展 `citus` / `citus_columnar` 仅在该库创建）
- 参数：`shared_buffers=4GB`、`maintenance_work_mem=1GB`、`max_parallel_maintenance_workers=0`、
  `work_mem=32MB`、`max_wal_size=8GB`、`fsync=on`、`synchronous_commit=on`
- 行数：25,000,000；时间跨度：30 天；`--reps 1`
- 运行期间仅保留 `cmt-pg18` 容器；停止其它容器并停用 `edgedaemon.service`（结束后已恢复）

## 用例清单

| 类别 | 用例 | 输出后缀 |
|---|---|---|
| 表结构（4 索引） | legacy / compact | `25000000-legacy-4` / `25000000-compact-4` |
| UUID 主键（4 索引） | uuid-text / uuidv7-text / uuidv7 / snowflake | `25000000-idx-<mode>_span30d` |
| UUID 主键（仅主键） | uuid-text / uuidv7-text / uuidv7 / snowflake | `25000000-idx-pk-<mode>_span30d` |

## 文件说明

- `gen-*.csv` / `gen-*.txt`：造数耗时与 binary COPY 文件字节数
- `prewarm-*.csv`：无索引预热灌数（供建索引，不计写入吞吐）
- `index-*.csv`：索引逐棵体积 / 主键构建耗时与体积
- `bench-*.csv`：带索引/带主键 COPY：秒、行/s、heap/idx/total 字节、B/行、WAL 字节
- `queries-*.csv`：Q1 单日按门架聚合 / Q2 7 天 `count(DISTINCT plate_key)` / Q3 点查（每项 2 趟）
- `explain-*.txt`：`EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)`
- `bench-*.log`：完整运行日志（PG 版本、GUC、每步 NOTICE）

## 运行期间的特殊处置

1. 宿主 D: 盘仅约 32GB 可用，WSL 内部 `df` 为 vhdx 虚拟容量；每个用例后先删除数据文件与
   schema，再 `wsl --shutdown` 执行 `wsl --manage openEuler-24.03-LTS-SP4 --compact` 回收空间。
2. 首次 1 亿行 legacy 用例跑数阶段把 D: 写满导致 WSL 停止；用 `wsl-repair` 执行
   `qemu-img check -r all`（No errors）与 `e2fsck -y`（clean，rc=0）修复，清理半成品后放弃 1 亿行。
3. `car-monit-lakehouse/scripts/pg18-columnar-100m.sh` 的 `PSQL` 数组原先在参数解析前组装，
   `--container/--db` 被静默忽略；已改为解析后组装。
