# 统一平台迁移集

本目录由 `tools/unified-platform/gen_migrations.py` 从
`docs/unified-platform/appendix/E-核心DDL.sql` 生成，**请勿手改**。

## 为什么分两个目录

| 目录 | 引擎 | 执行方式 | 说明 |
|---|---|---|---|
| `ctl/` | PostgreSQL / openGauss | Flyway、psql | 控制面：审计、起点、缺口、修订、选主、导出、图片元数据 |
| `lake/` | Iceberg v2 | `spark-sql -f` | 湖仓：Bronze/Silver/Gold；`USING iceberg` 语法 Flyway 不支持 |

混在一个文件里会导致"只建了一半表"，所以按引擎拆开，各自独立演进。

## 执行顺序

1. `lake/V1__bronze.sql` —— Bronze 必须先于 Archive 启动（本脚本生成）
2. `ctl/V1__baseline.sql` —— 控制面，Archive 启动前必须存在
3. `lake/V2__silver.sql` —— Silver 作业上线前（由 `car-monit-lakehouse/scripts/gen_lake_migrations.py` 生成）
4. `lake/V3__gold.sql` —— Gold 物化任务上线前（同上）

`ctl` 的 `V1` 是基线：新建库用 `flyway baseline` 后再 migrate。

## 校验

```bash
# 1) 迁移集与 DDL 附录是否一致
python3 tools/unified-platform/gen_migrations.py --check

# 2) 建表数量：ctl 7 张；lake = bronze 1 + silver 16 + gold 9
grep -c 'CREATE TABLE' deploy/sql/unified-platform/ctl/*.sql
grep -c 'CREATE TABLE' deploy/sql/unified-platform/lake/*.sql

# 3) lake 迁移与代码表定义一致（V2/V3 由代码派生）
cd car-monit-lakehouse && PYTHONPATH=src python3 scripts/gen_lake_migrations.py --check
```

## 注意

- 附录 E 是**设计基线**，不是生产变更脚本；执行前必须按目标引擎方言复核。
- `lake.*` 表的分区与 `TBLPROPERTIES` 直接影响小文件数量与查询成本，改动需走 ADR。
- 时间列统一 `timestamptz`（UTC）；业务日期由 `event_time` 派生，不单独存本地日期。
- 禁止在 Iceberg 表里存图片/视频二进制，只存 `image_id`/`object_key`/`sha256`。
