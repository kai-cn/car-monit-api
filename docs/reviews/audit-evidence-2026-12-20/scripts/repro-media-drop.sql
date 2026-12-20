-- 复现 E-10：lh_drop_partitions() 用全局 3 天保留期删掉 media(90 天) 分区
-- 前置：已在 PostgreSQL 上执行 tools/unified-platform/ddl_harness.py 建好 jl_data01
-- 用法：psql -h 127.0.0.1 -U lh_test -d lh_test -f repro-media-drop.sql

SET search_path TO jl_data01;

CREATE TABLE IF NOT EXISTS lh_media_object_p20261214
  PARTITION OF lh_media_object FOR VALUES FROM ('2026-12-14') TO ('2026-12-15');

SELECT count(*) AS before_drop FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
 WHERE n.nspname = 'jl_data01' AND c.relname = 'lh_media_object_p20261214';

-- 无下游水位：函数跳过，分区残留（媒体永远不过期）
SELECT lh_drop_partitions() AS drop_without_watermark;
SELECT count(*) AS after_drop_without_watermark FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
 WHERE n.nspname = 'jl_data01' AND c.relname = 'lh_media_object_p20261214';

-- 补水位后再调：按 3 天保留期删除（media 应保留 90 天）
INSERT INTO lh_sync_watermark(target, dataset, part_key, status) VALUES
  ('ICEBERG', 'lh_media_object', '20261214', 'CONFIRMED'),
  ('STARROCKS', 'lh_media_object', '20261214', 'CONFIRMED')
ON CONFLICT (target, dataset, part_key) DO UPDATE SET status = 'CONFIRMED';

SELECT lh_drop_partitions() AS drop_with_watermark;
SELECT count(*) AS after_drop_with_watermark FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
 WHERE n.nspname = 'jl_data01' AND c.relname = 'lh_media_object_p20261214';

SELECT (SELECT days FROM lh_retention_config WHERE layer = 'media_online')      AS media_days,
       (SELECT days FROM lh_retention_config WHERE layer = 'opengauss_online')  AS global_keep_days;
