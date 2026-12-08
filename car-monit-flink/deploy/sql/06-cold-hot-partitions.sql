-- ============================================================================
-- 06 冷热分区改造：columnar 历史分区 + heap 热分区（支持幂等 upsert）
--
-- 背景：3 年 80 亿行必须列存压缩（实测 zstd 60 B/行 vs heap 584 B/行），
--       但 columnar 不支持唯一索引 / DELETE / UPDATE，导致 ON CONFLICT 与
--       「先删后插」都用不了。折中方案：
--         _p_hist : columnar，append-only，承载 99% 历史数据
--         _p_hot  : heap + 主键，承载实时写入与幂等
--         _p_max  : heap + 主键，兜底越界时间
--       历史表用 ATTACH PARTITION 挂载，零拷贝（22 GB 表 < 1 s）。
--
-- 用法：
--   psql -h HOST -U USER -d DB \
--        -v hot_from='2026-12-09' -v hot_to='2026-12-31' \
--        -f deploy/sql/06-cold-hot-partitions.sql
--
-- 幂等：已经是分区表的表会被跳过（可重复执行）。
-- 注意：hot_from 必须 >= 历史数据的最晚时间，否则 ATTACH 会因边界冲突失败。
-- ============================================================================
\set ON_ERROR_STOP on

CREATE OR REPLACE FUNCTION jl_data01.ensure_cold_hot(
    p_table    text,
    p_key      text,
    p_pk       text,
    p_pkname   text,
    p_hot_from date,
    p_hot_to   date
) RETURNS text AS $$
DECLARE
    v_is_part boolean;
BEGIN
    SELECT EXISTS (
        SELECT 1 FROM pg_partitioned_table pt
          JOIN pg_class c ON c.oid = pt.partrelid
          JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'jl_data01' AND c.relname = p_table
    ) INTO v_is_part;

    IF v_is_part THEN
        RETURN p_table || ': 已是分区表，跳过';
    END IF;

    IF to_regclass(format('jl_data01.%I', p_table)) IS NULL THEN
        RETURN p_table || ': 表不存在，跳过';
    END IF;

    -- 1) 原表改名为历史表，并加上界约束（ATTACH 时据此跳过全表校验）
    EXECUTE format('ALTER TABLE jl_data01.%I RENAME TO %I_hist', p_table, p_table);
    EXECUTE format('ALTER TABLE jl_data01.%I_hist ADD CONSTRAINT ck_%I CHECK (%I < %L)',
                   p_table, p_table, p_key, p_hot_from);

    -- 2) 建父表（LIKE 复制列定义，再声明分区键）
    EXECUTE format('CREATE TABLE jl_data01.%I (LIKE jl_data01.%I_hist) PARTITION BY RANGE (%I)',
                   p_table, p_table, p_key);

    -- 3) 热分区 + 主键（幂等 upsert 的落点）
    EXECUTE format('CREATE TABLE jl_data01.%I_p_hot PARTITION OF jl_data01.%I FOR VALUES FROM (%L) TO (%L)',
                   p_table, p_table, p_hot_from, p_hot_to);
    EXECUTE format('ALTER TABLE jl_data01.%I_p_hot ADD CONSTRAINT %I PRIMARY KEY (%I)',
                   p_table, p_pkname, p_pk);

    -- 4) 兜底分区（越界时间不报错；带主键同样支持 upsert）
    EXECUTE format('CREATE TABLE jl_data01.%I_p_max PARTITION OF jl_data01.%I FOR VALUES FROM (%L) TO (MAXVALUE)',
                   p_table, p_table, p_hot_to);
    EXECUTE format('ALTER TABLE jl_data01.%I_p_max ADD CONSTRAINT %I_pk PRIMARY KEY (%I)',
                   p_table, p_pkname, p_pk);

    -- 5) 历史表挂载为分区（零拷贝）
    EXECUTE format('ALTER TABLE jl_data01.%I ATTACH PARTITION jl_data01.%I_hist FOR VALUES FROM (MINVALUE) TO (%L)',
                   p_table, p_table, p_hot_from);
    EXECUTE format('ALTER TABLE jl_data01.%I_hist RENAME TO %I_p_hist', p_table, p_table);

    RETURN p_table || ': 改造完成（hist=columnar / hot=heap+pk / max=heap+pk）';
END;
$$ LANGUAGE plpgsql;

-- ---------------------------------------------------------------------------
-- 8 张 ODS 流水表（列名必须与 DDL 完全一致；带大写字母的要用双引号）
-- ---------------------------------------------------------------------------
SELECT jl_data01.ensure_cold_hot('ods_rt_szdn_snapshot_flow_addcode',
        'snapshottime', 'big_id', 'pk_gantry_big_id', :'hot_from'::date, :'hot_to'::date);
SELECT jl_data01.ensure_cold_hot('ods_rt_szdn_snapshot_flow_provcapture_addcode',
        'headcapturetime', 'big_id', 'pk_prov_big_id', :'hot_from'::date, :'hot_to'::date);
SELECT jl_data01.ensure_cold_hot('ods_rt_szdn_snapshot_flow_stationcapture_addcode',
        'snapshottime', 'big_id', 'pk_station_big_id', :'hot_from'::date, :'hot_to'::date);
SELECT jl_data01.ensure_cold_hot('ods_lwzxsfsj_fee_records_01',
        'transtime', 'big_id', 'pk_fee_records_big_id', :'hot_from'::date, :'hot_to'::date);
SELECT jl_data01.ensure_cold_hot('ods_lwzxsfsj_fee_station_enter_01',
        'entime', 'big_id', 'pk_fee_station_enter_big_id', :'hot_from'::date, :'hot_to'::date);
SELECT jl_data01.ensure_cold_hot('ods_lwzxsfsj_fee_station_exit_01',
        'extime', 'big_id', 'pk_fee_station_exit_big_id', :'hot_from'::date, :'hot_to'::date);
SELECT jl_data01.ensure_cold_hot('ods_szdn_province_border_vehicle_weight_newstructure',
        'checkTime', 'datauuid', 'pk_border_datauuid', :'hot_from'::date, :'hot_to'::date);
SELECT jl_data01.ensure_cold_hot('ods_cxzt_fwqclls',
        'crosstime', 'big_id', 'pk_service_area_big_id', :'hot_from'::date, :'hot_to'::date);

-- ---------------------------------------------------------------------------
-- 校验：每张表的分区布局与存储引擎
-- ---------------------------------------------------------------------------
SELECT p.relname AS parent,
       ch.relname AS partition,
       CASE WHEN ch.relam = (SELECT oid FROM pg_am WHERE amname = 'columnar')
            THEN 'columnar' ELSE 'heap' END AS storage,
       pg_get_expr(ch.relpartbound, ch.oid) AS bound,
       pg_size_pretty(pg_total_relation_size(ch.oid)) AS size
  FROM pg_inherits i
  JOIN pg_class p ON p.oid = i.inhparent
  JOIN pg_class ch ON ch.oid = i.inhrelid
  JOIN pg_namespace n ON n.oid = p.relnamespace
 WHERE n.nspname = 'jl_data01'
   AND p.relkind = 'p'
   AND p.relname IN ('ods_rt_szdn_snapshot_flow_addcode',
                     'ods_rt_szdn_snapshot_flow_provcapture_addcode',
                     'ods_rt_szdn_snapshot_flow_stationcapture_addcode',
                     'ods_lwzxsfsj_fee_records_01',
                     'ods_lwzxsfsj_fee_station_enter_01',
                     'ods_lwzxsfsj_fee_station_exit_01',
                     'ods_szdn_province_border_vehicle_weight_newstructure',
                     'ods_cxzt_fwqclls')
 ORDER BY p.relname, ch.relname;
