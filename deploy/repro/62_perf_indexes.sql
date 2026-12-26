-- 千万级 opt2 实测补充索引（幂等）
-- 背景：opt2 迁移后门架表仅有 BRIN(snapshottime)，10M 行按时间倒序/计数会退化为
--       Seq Scan + Sort（实测 18~34s）；补齐 btree 与 gantry/section 复合索引后，
--       时间倒序首页 12ms，单门架 90 天 6,447 行可走 Bitmap Index Scan。
-- 另：沙箱 PG18 在并行 Index Only Scan 下出现 10M buffer hit 级退化（48s vs 单线程 3s），
--     故 00_start_containers.sh 默认关闭 max_parallel_workers_per_gather。
CREATE INDEX IF NOT EXISTS ix_opt2_flow_gantry_time_btree
    ON jl_data01.ods_rt_szdn_snapshot_flow_addcode (snapshottime);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_gantry_gantry_time
    ON jl_data01.ods_rt_szdn_snapshot_flow_addcode (gantry_id, snapshottime);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_gantry_section_time
    ON jl_data01.ods_rt_szdn_snapshot_flow_addcode (section_id, snapshottime);
CREATE INDEX IF NOT EXISTS ix_opt2_flow_fee_gantry_time
    ON jl_data01.ods_lwzxsfsj_fee_records_01 (gantry_id, transtime);
ANALYZE jl_data01.ods_rt_szdn_snapshot_flow_addcode;
ANALYZE jl_data01.ods_lwzxsfsj_fee_records_01;
