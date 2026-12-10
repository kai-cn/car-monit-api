-- ============================================================================
-- 08 月度历史分区：把 06 的 MINVALUE 兜底历史区拆成按月列存分区
--
-- 解决的问题（EV-17，见 docs/flink/24 §4.5）：
--   06 建的历史分区是 `FOR VALUES FROM (MINVALUE) TO (hot_from)`，
--   只要它还在，任何更早的区间都 ATTACH 不进去：
--     ERROR: partition "xxx" would overlap partition "..._p_hist"
--   于是「按月滚动归档」在生产上做不了，只能整表重写。
--   同理 `_p_max`（hot_to..MAXVALUE）挡住未来月份的挂载。
--
-- 本脚本把两端兜底分区都换成 DEFAULT 分区：
--   _p_YYYYMM   列存，按月切分，可随时 DETACH / ATTACH
--   _p_hot      heap，热区（06 已建，不动）
--   _p_default  heap，DEFAULT 兜底（替代 MINVALUE 与 MAXVALUE）
-- DEFAULT 与 MINVALUE 的关键差别：ATTACH 新分区时 PG 只扫描 DEFAULT 检查冲突，
-- 冲突行为空就允许挂载；而 MINVALUE 是硬边界，永远挂不进去。
--
-- 前置：01 → 02 → 06（→ 07 可选，转列存）
-- 用法：
--   psql ... -v cold_from=2026-09-01 -f deploy/sql/08-monthly-history-partitions.sql
--   psql ... -v cold_from=2026-09-01 -v dry_run=1 -f ...      # 只打印计划，不改
--
-- 代价：每个表要把历史区重写一遍（读旧区 + 写月度分区），
--       耗时 ≈ 历史区大小 / 200 MB/s，额外磁盘 ≈ 1 倍历史区。
--       300 万行门架表约 15~30 s。必须在停机窗口内执行。
--
-- 幂等：已拆过（_p_hist 不存在）直接跳过；月度分区已存在也跳过。
-- ============================================================================
\set ON_ERROR_STOP on

\if :{?dry_run}
\else
\set dry_run 0
\endif

-- ---------------------------------------------------------------------------
-- 1. 把一个 MINVALUE/MAXVALUE 兜底分区拆成月度列存分区
--    p_bound = 'min' 拆历史端，'max' 拆未来端
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION jl_data01.split_catchall_partition(
    p_table text,
    p_key   text,
    p_bound text,               -- 'min' | 'max'
    p_from  date DEFAULT NULL,  -- 'min' 时必填：历史起点（月首）
    p_dry   boolean DEFAULT false
) RETURNS text AS $$
DECLARE
    v_parent  text := format('jl_data01.%I', p_table);
    v_catch   text := p_table || CASE WHEN p_bound = 'min' THEN '_p_hist' ELSE '_p_max' END;
    v_legacy  text := v_catch || '_legacy';
    v_default text := p_table || '_p_default';
    v_part    text;
    v_bound   text;             -- 必须 DETACH 之前读，DETACH 后 relpartbound 会清空
    v_hi      timestamp;
    v_month   timestamp;
    v_rows    bigint := 0;
    v_moved   bigint := 0;
    v_n       int := 0;
BEGIN
    IF to_regclass(format('jl_data01.%I', v_catch)) IS NULL THEN
        RETURN v_catch || ': 不存在（已拆分或未跑 06），跳过';
    END IF;

    SELECT pg_get_expr(c.relpartbound, c.oid) INTO v_bound
      FROM pg_class c WHERE c.oid = format('jl_data01.%I', v_catch)::regclass;

    IF p_bound = 'min' AND v_bound NOT LIKE '%MINVALUE%' THEN
        RETURN v_catch || ': 下界不是 MINVALUE，跳过（' || v_bound || '）';
    END IF;
    IF p_bound = 'max' AND v_bound NOT LIKE '%MAXVALUE%' THEN
        RETURN v_catch || ': 上界不是 MAXVALUE，跳过（' || v_bound || '）';
    END IF;
    IF p_bound = 'min' AND p_from IS NULL THEN
        RAISE EXCEPTION '拆历史端必须给 -v cold_from=YYYY-MM-01';
    END IF;

    IF p_bound = 'min' THEN
        v_hi := (regexp_match(v_bound, 'TO \(''([^'']+)''\)'))[1]::timestamp;
        IF date_trunc('month', v_hi) <= date_trunc('month', p_from::timestamp) THEN
            RETURN format('%s: 历史区上界 %s 不晚于 cold_from，无需拆分', v_catch, v_hi);
        END IF;
    END IF;

    IF p_dry THEN
        IF p_bound = 'min' THEN
            RETURN format('%s: [dry-run] 拆成 %s ~ %s 的月度列存分区',
                          v_catch, to_char(p_from, 'YYYY-MM'), to_char(v_hi, 'YYYY-MM'));
        END IF;
        RETURN format('%s: [dry-run] 换成 DEFAULT 兜底分区', v_catch);
    END IF;

    -- 1.1 摘下来变成普通表。此刻父表短暂没有该区间的分区，
    --     未建 DEFAULT 前的写入会报 "no partition found"，故须停机窗口执行。
    EXECUTE format('ALTER TABLE %s DETACH PARTITION jl_data01.%I', v_parent, v_catch);
    EXECUTE format('ALTER TABLE jl_data01.%I RENAME TO %I', v_catch, v_legacy);
    EXECUTE format('SELECT count(*) FROM jl_data01.%I', v_legacy) INTO v_rows;

    -- 1.2 先建 DEFAULT，保证回填时越界行有地方落
    IF to_regclass(format('jl_data01.%I', v_default)) IS NULL THEN
        EXECUTE format('CREATE TABLE jl_data01.%I PARTITION OF %s DEFAULT', v_default, v_parent);
    END IF;

    -- 1.3 历史端：按月建列存分区
    IF p_bound = 'min' THEN
        v_month := date_trunc('month', p_from::timestamp);
        WHILE v_month < date_trunc('month', v_hi) LOOP
            v_part := p_table || '_p_' || to_char(v_month, 'YYYYMM');
            IF to_regclass(format('jl_data01.%I', v_part)) IS NULL THEN
                EXECUTE format(
                    'CREATE TABLE jl_data01.%I PARTITION OF %s FOR VALUES FROM (%L) TO (%L) USING columnar',
                    v_part, v_parent, v_month, v_month + interval '1 month');
                EXECUTE format(
                    'ALTER TABLE jl_data01.%I SET (columnar.compression = ''zstd'','
                    ' columnar.stripe_row_limit = 150000, columnar.chunk_group_row_limit = 10000)',
                    v_part);
                v_n := v_n + 1;
            END IF;
            v_month := v_month + interval '1 month';
        END LOOP;
    END IF;

    -- 1.4 旧数据按行路由回父表（落到月度分区或 DEFAULT）
    EXECUTE format('INSERT INTO %s SELECT * FROM jl_data01.%I', v_parent, v_legacy);
    GET DIAGNOSTICS v_moved = ROW_COUNT;
    EXECUTE format('DROP TABLE jl_data01.%I', v_legacy);

    RETURN format('%s: 拆除完成，原 %s 行，新建 %s 个月度分区，回填 %s 行',
                  v_catch, v_rows, v_n, v_moved);
END;
$$ LANGUAGE plpgsql;

-- ---------------------------------------------------------------------------
-- 2. 滚动归档：把某个月挂成列存分区（幂等，可反复调）
--    典型用法：每月初把上上个月的数据从 DEFAULT 里摘出来，固化成列存分区
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION jl_data01.ensure_month_partition(
    p_table text,
    p_key   text,
    p_month date
) RETURNS text AS $$
DECLARE
    v_parent  text := format('jl_data01.%I', p_table);
    v_part    text := p_table || '_p_' || to_char(p_month, 'YYYYMM');
    v_default text := p_table || '_p_default';
    v_lo      timestamp := date_trunc('month', p_month::timestamp);
    v_hi      timestamp := date_trunc('month', p_month::timestamp) + interval '1 month';
    v_moved   bigint := 0;
    v_storage text;
BEGIN
    IF to_regclass(format('jl_data01.%I', v_part)) IS NOT NULL THEN
        RETURN v_part || ': 已存在，跳过';
    END IF;

    -- 2.1 建表：**已封存的月份才用列存，当月与未来月份必须 heap**
    --     列存不支持 CTID/UPDATE/DELETE，而实时链路的幂等写法是
    --     `DELETE ... WHERE big_id=? AND <时间列> >= hot_from`——只有下界、没有上界，
    --     未来月份的列存分区会被这个 DELETE 扫到，直接报
    --     `UPDATE and CTID scans not supported for ColumnarScan`，
    --     再触发毒丸熔断把整条 ODS 写入打停（EV-21，2026-12-10 实测）。
    v_storage := CASE WHEN v_lo < date_trunc('month', now()::timestamp)
                      THEN 'columnar' ELSE 'heap' END;
    EXECUTE format('CREATE TABLE jl_data01.%I (LIKE %s INCLUDING DEFAULTS) USING %s',
                   v_part, v_parent, v_storage);
    IF v_storage = 'columnar' THEN
        EXECUTE format(
            'ALTER TABLE jl_data01.%I SET (columnar.compression = ''zstd'','
            ' columnar.stripe_row_limit = 150000, columnar.chunk_group_row_limit = 10000)',
            v_part);
    END IF;

    -- 2.2 把 DEFAULT 里属于该月的行搬进去（否则 ATTACH 会因冲突失败）
    IF to_regclass(format('jl_data01.%I', v_default)) IS NOT NULL THEN
        EXECUTE format('INSERT INTO jl_data01.%I SELECT * FROM jl_data01.%I WHERE %I >= %L AND %I < %L',
                       v_part, v_default, p_key, v_lo, p_key, v_hi);
        GET DIAGNOSTICS v_moved = ROW_COUNT;
        EXECUTE format('DELETE FROM jl_data01.%I WHERE %I >= %L AND %I < %L',
                       v_default, p_key, v_lo, p_key, v_hi);
    END IF;

    -- 2.3 挂上去
    EXECUTE format('ALTER TABLE %s ATTACH PARTITION jl_data01.%I FOR VALUES FROM (%L) TO (%L)',
                   v_parent, v_part, v_lo, v_hi);
    RETURN format('%s: 已挂载（%s，从 DEFAULT 迁入 %s 行）', v_part, v_storage, v_moved);
END;
$$ LANGUAGE plpgsql;

-- ---------------------------------------------------------------------------
-- 2.4 seal_month_partition：月份封存后把 heap 分区转列存
--
-- 与 ensure_month_partition 配对：新月份先建 heap（保证实时幂等 DELETE 可用），
-- 等这个月彻底过去、不再有写入，再由月度任务调用本函数转列存。
-- 幂等：已经是 columnar 直接返回。
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION jl_data01.seal_month_partition(
    p_table text,
    p_month date
) RETURNS text AS $$
DECLARE
    v_part text := p_table || '_p_' || to_char(p_month, 'YYYYMM');
    v_am   text;
BEGIN
    IF to_regclass(format('jl_data01.%I', v_part)) IS NULL THEN
        RETURN v_part || ': 不存在，跳过';
    END IF;
    SELECT am.amname INTO v_am
    FROM pg_class c JOIN pg_am am ON am.oid = c.relam
    WHERE c.oid = format('jl_data01.%I', v_part)::regclass;
    IF v_am = 'columnar' THEN
        RETURN v_part || ': 已是 columnar，跳过';
    END IF;
    EXECUTE format('ALTER TABLE jl_data01.%I SET ACCESS METHOD columnar', v_part);
    EXECUTE format(
        'ALTER TABLE jl_data01.%I SET (columnar.compression = ''zstd'','
        ' columnar.stripe_row_limit = 150000, columnar.chunk_group_row_limit = 10000)',
        v_part);
    RETURN v_part || ': 已转 columnar';
END;
$$ LANGUAGE plpgsql;

-- ---------------------------------------------------------------------------
-- 3. 8 张 ODS 表（分区键必须与 06/07 完全一致）
-- ---------------------------------------------------------------------------
SELECT jl_data01.split_catchall_partition('ods_rt_szdn_snapshot_flow_addcode',                  'snapshottime',    'min', :'cold_from'::date, :'dry_run'::boolean);
SELECT jl_data01.split_catchall_partition('ods_rt_szdn_snapshot_flow_provcapture_addcode',      'headcapturetime', 'min', :'cold_from'::date, :'dry_run'::boolean);
SELECT jl_data01.split_catchall_partition('ods_rt_szdn_snapshot_flow_stationcapture_addcode',   'snapshottime',    'min', :'cold_from'::date, :'dry_run'::boolean);
SELECT jl_data01.split_catchall_partition('ods_lwzxsfsj_fee_records_01',                        'transtime',       'min', :'cold_from'::date, :'dry_run'::boolean);
SELECT jl_data01.split_catchall_partition('ods_lwzxsfsj_fee_station_enter_01',                  'entime',          'min', :'cold_from'::date, :'dry_run'::boolean);
SELECT jl_data01.split_catchall_partition('ods_lwzxsfsj_fee_station_exit_01',                   'extime',          'min', :'cold_from'::date, :'dry_run'::boolean);
SELECT jl_data01.split_catchall_partition('ods_szdn_province_border_vehicle_weight_newstructure','checkTime',      'min', :'cold_from'::date, :'dry_run'::boolean);
SELECT jl_data01.split_catchall_partition('ods_cxzt_fwqclls',                                   'crosstime',       'min', :'cold_from'::date, :'dry_run'::boolean);

-- 未来端：_p_max 换成 DEFAULT
SELECT jl_data01.split_catchall_partition('ods_rt_szdn_snapshot_flow_addcode',                  'snapshottime',    'max', NULL, :'dry_run'::boolean);
SELECT jl_data01.split_catchall_partition('ods_rt_szdn_snapshot_flow_provcapture_addcode',      'headcapturetime', 'max', NULL, :'dry_run'::boolean);
SELECT jl_data01.split_catchall_partition('ods_rt_szdn_snapshot_flow_stationcapture_addcode',   'snapshottime',    'max', NULL, :'dry_run'::boolean);
SELECT jl_data01.split_catchall_partition('ods_lwzxsfsj_fee_records_01',                        'transtime',       'max', NULL, :'dry_run'::boolean);
SELECT jl_data01.split_catchall_partition('ods_lwzxsfsj_fee_station_enter_01',                  'entime',          'max', NULL, :'dry_run'::boolean);
SELECT jl_data01.split_catchall_partition('ods_lwzxsfsj_fee_station_exit_01',                   'extime',          'max', NULL, :'dry_run'::boolean);
SELECT jl_data01.split_catchall_partition('ods_szdn_province_border_vehicle_weight_newstructure','checkTime',      'max', NULL, :'dry_run'::boolean);
SELECT jl_data01.split_catchall_partition('ods_cxzt_fwqclls',                                   'crosstime',       'max', NULL, :'dry_run'::boolean);

-- ---------------------------------------------------------------------------
-- 4. 自检：每个父表的分区布局
-- ---------------------------------------------------------------------------
SELECT p.relname AS 父表, c.relname AS 分区, a.amname AS 引擎,
       pg_get_expr(c.relpartbound, c.oid) AS 边界,
       c.reltuples::bigint AS 估算行数
  FROM pg_inherits i
  JOIN pg_class p ON p.oid = i.inhparent
  JOIN pg_class c ON c.oid = i.inhrelid
  JOIN pg_am a ON a.oid = c.relam
 WHERE p.relnamespace = 'jl_data01'::regnamespace
   AND p.relname IN ('ods_rt_szdn_snapshot_flow_addcode','ods_lwzxsfsj_fee_records_01')
 ORDER BY 1, 2;
