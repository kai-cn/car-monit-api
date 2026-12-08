# EV-01 Citus Columnar 表崩溃恢复后数据丢失（528MB / 0 行）

## 环境
PG 16.15 + citus 12.1.6 + citus_columnar，`wal_level=minimal`、`fsync=off`、`synchronous_commit=off`。
表：`jl_data01.ods_rt_szdn_snapshot_flow_addcode` USING columnar。

## 现象
1. 造数过程中沙箱进程被终止（PG 日志 `could not receive data from client: Connection reset by peer`）。
2. 重启时崩溃恢复失败：
   `FATAL: could not create directory "pg_tblspc/126034": File exists`（已 DROP 的表空间符号链接残留）。
3. 清理链接后恢复成功，但日志出现 `unexpected pageaddr 1/57488000 in WAL segment 000000010000000400000042, LSN 4/42488000` —— 表明 WAL 段被提前复用（`wal_level=minimal` 下 checkpoint 后 WAL 可复用）。
4. 恢复后表 `pg_total_relation_size` 仍为 528MB，但 `SELECT count(*)` 返回 **0**（数据不可见）。

## 结论（有证据）
- `wal_level=minimal` + `fsync=off` 只能用于**一次性批量灌数后立即跑测试**，不能承受中途崩溃。
- Citus columnar 在 WAL 段复用后崩溃恢复会出现"文件存在但行不可见"的不一致状态，必须视为不可用数据并重建。
- 生产环境必须 `wal_level=replica` + `synchronous_commit=on`（或至少 `local`），并配合**分批提交**（每批 100 万行一个事务），避免单事务过大导致恢复窗口过长。

## 修复动作
- 不再使用 loop 设备 + btrfs 表空间（易受 umount/休眠影响，且已证明崩溃恢复会卡在 `File exists`）。
- 改用默认表空间 + Citus columnar（自带压缩，实测门架表约 55 B/行）。
- 造数器按批提交，禁止跨亿级单事务。
