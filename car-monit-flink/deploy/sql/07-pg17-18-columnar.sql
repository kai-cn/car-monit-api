-- ============================================================================
-- 07 PG17/18 列存生产化：把 06 建出的 _p_hist 历史分区转成列存
--
-- 前置：必须先执行 06-cold-hot-partitions.sql（本脚本只改 _p_hist，不建表）。
--
-- 为什么单独一个脚本：
--   * 06 的 ensure_cold_hot() 只做「重命名 + 建热区/兜底 + ATTACH」，
--     被重命名的那张历史表仍是 heap；文档里写的 hist=columnar 并没有落地。
--   * 转列存是 ACCESS EXCLUSIVE 全表重写，耗时长、要额外磁盘（约 1 倍原表大小），
--     不能塞进 06 那种可反复执行的幂等流程里。
--
-- 用法：
--   psql -h HOST -U USER -d DB -f deploy/sql/07-pg17-18-columnar.sql
--   psql ... -v with_unique=1 -f deploy/sql/07-pg17-18-columnar.sql   # 顺带建复合唯一约束
--
-- 幂等：已是 columnar 的分区直接跳过；唯一约束已存在也跳过。
--
-- 参数生效矩阵（实测 citus 14.2，见 docs/flink/24 §4）：
--   CREATE TABLE ... USING columnar        建表时把 GUC 固化进 columnar.options，之后 SET 无效
--   ALTER TABLE ... SET ACCESS METHOD      不写 columnar.options，写入时读当前会话 GUC
--   ALTER TABLE ... SET (columnar.xxx=..)  写入 columnar.options，此后固化
--   本脚本用第三种，保证行为可复现，不依赖造数端的会话状态。
-- ============================================================================
\set ON_ERROR_STOP on

-- 历史分区转列存；已转换则跳过。p_key 是分区键，p_pk 是业务主键。
CREATE OR REPLACE FUNCTION jl_data01.ensure_hist_columnar(
    p_table text,
    p_key   text,
    p_pk    text
) RETURNS text AS $$
DECLARE
    v_hist   text := p_table || '_p_hist';
    v_am     name;
    v_rows   bigint;
BEGIN
    IF to_regclass(format('jl_data01.%I', v_hist)) IS NULL THEN
        RETURN v_hist || ': 不存在（先跑 06），跳过';
    END IF;

    SELECT am.amname INTO v_am
      FROM pg_class c JOIN pg_am am ON am.oid = c.relam
     WHERE c.oid = format('jl_data01.%I', v_hist)::regclass;

    IF v_am = 'columnar' THEN
        RETURN v_hist || ': 已是 columnar，跳过';
    END IF;

    -- 压缩算法在建表/重写时固化，必须在 ALTER 之前设。
    PERFORM set_config('columnar.compression', 'zstd', true);
    EXECUTE format('ALTER TABLE jl_data01.%I SET ACCESS METHOD columnar', v_hist);

    -- 转换不写 columnar.options，这里显式落库，避免「同一张表在不同会话里
    -- 因为 GUC 不同而切出不同 stripe」这种不可复现行为。
    EXECUTE format(
        'ALTER TABLE jl_data01.%I SET (columnar.compression = ''zstd'','
        ' columnar.stripe_row_limit = 150000, columnar.chunk_group_row_limit = 10000)',
        v_hist);

    EXECUTE format('SELECT count(*) FROM jl_data01.%I', v_hist) INTO v_rows;
    RETURN format('%s: heap → columnar 完成（%s 行，分区键 %s，业务键 %s）',
                  v_hist, v_rows, p_key, p_pk);
END;
$$ LANGUAGE plpgsql;

-- 复合唯一约束（可选）：PG 要求分区表的唯一约束必须包含全部分区键列，
-- 因此业务键 big_id 单独做不了父表主键，只能是 (big_id, 分区键)。
-- 建它的价值：重跑装载时重复行会被数据库拦住（列存不支持 ON CONFLICT，
-- 只能靠唯一约束报错 + 跳过），同时给优化器更多信息。
CREATE OR REPLACE FUNCTION jl_data01.ensure_hist_unique(
    p_table text,
    p_key   text,
    p_pk    text
) RETURNS text AS $$
DECLARE
    v_name text := 'uq_' || p_table || '_bk';
BEGIN
    IF EXISTS (SELECT 1 FROM pg_constraint
                WHERE conname = v_name
                  AND conrelid = format('jl_data01.%I', p_table)::regclass) THEN
        RETURN p_table || ': 唯一约束已存在，跳过';
    END IF;
    -- 三个分区都要有等价唯一索引，父表才能加约束。
    EXECUTE format('CREATE UNIQUE INDEX IF NOT EXISTS %I ON jl_data01.%I ( %I, %I )',
                   'uq_' || p_table || '_hist_bk', p_table || '_p_hist', p_pk, p_key);
    EXECUTE format('CREATE UNIQUE INDEX IF NOT EXISTS %I ON jl_data01.%I ( %I, %I )',
                   'uq_' || p_table || '_hot_bk', p_table || '_p_hot', p_pk, p_key);
    EXECUTE format('CREATE UNIQUE INDEX IF NOT EXISTS %I ON jl_data01.%I ( %I, %I )',
                   'uq_' || p_table || '_max_bk', p_table || '_p_max', p_pk, p_key);
    EXECUTE format('ALTER TABLE jl_data01.%I ADD CONSTRAINT %I UNIQUE ( %I, %I )',
                   p_table, v_name, p_pk, p_key);
    RETURN p_table || ': 复合唯一约束 (' || p_pk || ', ' || p_key || ') 已建立';
END;
$$ LANGUAGE plpgsql;

-- ---------------------------------------------------------------------------
-- 8 张 ODS 流水表（分区键 / 业务键必须与 06 完全一致）
-- ---------------------------------------------------------------------------
SELECT jl_data01.ensure_hist_columnar('ods_rt_szdn_snapshot_flow_addcode',                  'snapshottime',    'big_id');
SELECT jl_data01.ensure_hist_columnar('ods_rt_szdn_snapshot_flow_provcapture_addcode',      'headcapturetime', 'big_id');
SELECT jl_data01.ensure_hist_columnar('ods_rt_szdn_snapshot_flow_stationcapture_addcode',   'snapshottime',    'big_id');
SELECT jl_data01.ensure_hist_columnar('ods_lwzxsfsj_fee_records_01',                        'transtime',       'big_id');
SELECT jl_data01.ensure_hist_columnar('ods_lwzxsfsj_fee_station_enter_01',                  'entime',          'big_id');
SELECT jl_data01.ensure_hist_columnar('ods_lwzxsfsj_fee_station_exit_01',                   'extime',          'big_id');
SELECT jl_data01.ensure_hist_columnar('ods_szdn_province_border_vehicle_weight_newstructure','checkTime',      'datauuid');
SELECT jl_data01.ensure_hist_columnar('ods_cxzt_fwqclls',                                   'crosstime',       'big_id');

\if :{?with_unique}
SELECT jl_data01.ensure_hist_unique('ods_rt_szdn_snapshot_flow_addcode',                  'snapshottime',    'big_id');
SELECT jl_data01.ensure_hist_unique('ods_rt_szdn_snapshot_flow_provcapture_addcode',      'headcapturetime', 'big_id');
SELECT jl_data01.ensure_hist_unique('ods_rt_szdn_snapshot_flow_stationcapture_addcode',   'snapshottime',    'big_id');
SELECT jl_data01.ensure_hist_unique('ods_lwzxsfsj_fee_records_01',                        'transtime',       'big_id');
SELECT jl_data01.ensure_hist_unique('ods_lwzxsfsj_fee_station_enter_01',                  'entime',          'big_id');
SELECT jl_data01.ensure_hist_unique('ods_lwzxsfsj_fee_station_exit_01',                   'extime',          'big_id');
SELECT jl_data01.ensure_hist_unique('ods_szdn_province_border_vehicle_weight_newstructure','checkTime',      'datauuid');
SELECT jl_data01.ensure_hist_unique('ods_cxzt_fwqclls',                                   'crosstime',       'big_id');
\endif

-- ---------------------------------------------------------------------------
-- 自检：存储引擎 + 列存选项 + 分区边界
-- ---------------------------------------------------------------------------
SELECT p.relname                                            AS parent,
       ch.relname                                           AS partition,
       CASE WHEN ch.relam = (SELECT oid FROM pg_am WHERE amname = 'columnar')
            THEN 'columnar' ELSE 'heap' END                 AS storage,
       pg_get_expr(ch.relpartbound, ch.oid)                 AS bound,
       pg_size_pretty(pg_total_relation_size(ch.oid))       AS size
  FROM pg_inherits i
  JOIN pg_class p  ON p.oid = i.inhparent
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

-- 历史分区必须是 columnar，否则说明转换失败（静默失败比报错更危险）。
DO $$
DECLARE v_bad int;
BEGIN
    SELECT count(*) INTO v_bad
      FROM pg_inherits i
      JOIN pg_class p  ON p.oid = i.inhparent
      JOIN pg_class ch ON ch.oid = i.inhrelid
      JOIN pg_namespace n ON n.oid = p.relnamespace
     WHERE n.nspname = 'jl_data01'
       AND ch.relname LIKE '%_p_hist'
       AND ch.relam <> (SELECT oid FROM pg_am WHERE amname = 'columnar');
    IF v_bad > 0 THEN
        RAISE EXCEPTION '仍有 % 个 _p_hist 分区不是 columnar', v_bad;
    END IF;
END $$;
