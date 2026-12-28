# 验收库 SQL 结构导出（2026-12-28）

由 `pg_dump 18.7`（容器 `cmt-pg18`，与库版本一致；宿主 pg_dump 16 会因版本不匹配拒绝）导出，已去掉
`--no-owner --no-privileges` 与 pg_dump 18.7 的 `\restrict / \unrestrict` 元命令，可直接用 psql 16/18 回放。

| 文件 | 内容 | 规模 |
|---|---|---|
| `jl_identity-schema.sql` | 验收库 schema（1 万轨迹 + 8 张流水表 + 维度表 + 版本/锚点表），本轮所有标识/质量/版本校验都在此库执行 | 32 表 / 27 索引 |
| `jl_data01-schema.sql` | 基线库 schema（legacy 原表 + `opt2_*` 函数 + 全部历史表），用于对照与函数定义 | 160 表 / 229 索引 / 20 函数 |

## 复现命令

```bash
docker exec -e PGPASSWORD="$PGPASSWORD" cmt-pg18 pg_dump \
  -h 127.0.0.1 -U postgres -d traffic -n jl_identity \
  --schema-only --no-owner --no-privileges \
  | grep -v -E '^\\(un)?restrict ' \
  > docs/flink/evidence/20261228-identity-v3/schema/jl_identity-schema.sql
```

## 关键结构（与 67/68 号契约对应）

| 表 | 关键列 | 说明 |
|---|---|---|
| `jl_identity.zdata_trail_fitting` | `cid bytea`(16) / `version_no smallint NOT NULL DEFAULT 1` / `updated_at` / `trailpoints_bin bytea` | 当前态；本轮 `cid` 保持 `bytea(16)`（非 additive 迁移见待办） |
| `jl_identity.zdata_trail_fitting_patch` | `cid uuid` / `version_no int` / `created_at` / `reason varchar(16)` / `added_points bytea` / `removed_count` / `added_count`，PK(`cid`,`version_no`,`created_at`) | 版本增量表（按 `created_at` 月分区） |
| `jl_identity.zdata_trail_cid_anchor` | `cid uuid PK` / `extime_anchor` / `entime` / `plate varchar(16)` | 删除裁剪锚点 |
| `jl_identity.ods_lwzxsfsj_fee_records_01` / `..._station_enter_01` / `..._station_exit_01` | `cid uuid` | 收费三表业务键，与轨迹点 sourceKey 同源 |
| `jl_data01.opt2_trailpoints_json(bytea, text)` | — | 解码 v1/v2/v3 轨迹点（v3 输出 uuid36） |

## 导出时数据量（jl_identity）

| 表 | 行数 |
|---|---|
| `zdata_trail_fitting` | 10,000 |
| `zdata_trail_fitting_patch` | 0（补点仅由 `TrailFittingJdbcSinkLiveIT` 实库用例产生，用例结束即清理） |
| `zdata_trail_cid_anchor` | 0（同上） |
