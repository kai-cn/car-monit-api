-- ============================================================================
-- 门架导出「是否有交易流水」字段优化：可选索引
--
-- 背景：SysTestController.syncOdsSzdnGantry 需要统计每张门架在
--       jl_data01.ods_lwzxsfsj_fee_records_01 中的交易流水条数，写入
--       Redis gantry_list_data:<gantryCode> 供 backend 门架导出 isData 字段展示。
--       已改为单次 GROUP BY gantryid 扫描替代逐门架 N+1 全表扫描。
--
-- 收益：在 gantryid 上建索引后，上述 GROUP BY 可走 Index Only Scan
--       （Heap Fetches: 0），避免读取 136 列的宽表，生产千万/亿级行数下收益显著。
-- 代价：新增一个单列 B-tree 索引；该表为写多读少时按需评估是否创建。
-- 用法：psql -d traffic -f gantry_export_index.sql
-- ============================================================================
CREATE INDEX IF NOT EXISTS idx_fee_records_gantryid
    ON jl_data01.ods_lwzxsfsj_fee_records_01 (gantryid);

ANALYZE jl_data01.ods_lwzxsfsj_fee_records_01;
