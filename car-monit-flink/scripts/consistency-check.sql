-- ============================================================================
-- 链路一致性对账（只读，可随时执行）
--
-- 对账口径：
--   Kafka 唯一事件  →  ods_raw_event_archive（按 event_id 幂等）
--                   →  8 张 ODS 流水表热分区（按主键 DELETE+INSERT 幂等）
--                   →  zdata_trail_fitting（按 cid 幂等，一行 = 一个闭合行程）
--
-- 用法：
--   psql -h HOST -U USER -d DB -v since='2026-12-09' \
--        -f scripts/test/consistency-check.sql
--
-- since 取「热分区起点」：历史分区是 columnar，只可能 append，不参与幂等对账。
-- ============================================================================
\set ON_ERROR_STOP on

\echo '== 1. 各环节行数 =='
WITH a AS (
    SELECT count(*) AS rows, count(DISTINCT event_id) AS uniq
      FROM jl_data01.ods_raw_event_archive
     WHERE capture_time >= :'since'
), o AS (
    SELECT 'gantry' src, count(*) rows, count(DISTINCT big_id) uniq FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode_p_hot
    UNION ALL SELECT 'prov', count(*), count(DISTINCT big_id) FROM jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_p_hot
    UNION ALL SELECT 'station', count(*), count(DISTINCT big_id) FROM jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_p_hot
    UNION ALL SELECT 'fee', count(*), count(DISTINCT big_id) FROM jl_data01.ods_lwzxsfsj_fee_records_01_p_hot
    UNION ALL SELECT 'enter', count(*), count(DISTINCT big_id) FROM jl_data01.ods_lwzxsfsj_fee_station_enter_01_p_hot
    UNION ALL SELECT 'exit', count(*), count(DISTINCT big_id) FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01_p_hot
    UNION ALL SELECT 'weight', count(*), count(DISTINCT datauuid) FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_p_hot
    UNION ALL SELECT 'service_area', count(*), count(DISTINCT big_id) FROM jl_data01.ods_cxzt_fwqclls_p_hot
)
SELECT 'archive' AS stage, rows, uniq FROM a
UNION ALL
SELECT 'ods:' || src, rows, uniq FROM o
UNION ALL
SELECT 'trail', count(*), count(DISTINCT cid)
  FROM jl_data01.zdata_trail_fitting WHERE extime >= :'since'
ORDER BY 1;

\echo '== 2. 幂等性（重复必须为 0） =='
SELECT 'archive_dup_event_id' AS chk,
       count(*) - count(DISTINCT event_id) AS dup
  FROM jl_data01.ods_raw_event_archive
 WHERE capture_time >= :'since'
UNION ALL
SELECT 'trail_dup_cid', count(*) - count(DISTINCT cid)
  FROM jl_data01.zdata_trail_fitting WHERE extime >= :'since';

\echo '== 3. 轨迹点结构（抽样 300 条，齐全率应为 100%） =='
WITH s AS (
    SELECT trailpoints FROM jl_data01.zdata_trail_fitting
     WHERE extime >= :'since' AND array_length(trailpoints, 1) >= 2
     LIMIT 300
), x AS (
    SELECT trailpoints[1]::jsonb AS p1 FROM s
)
SELECT count(*) AS samples,
       count(*) FILTER (WHERE p1 ? 'captureTime')  AS has_capture_time,
       count(*) FILTER (WHERE p1 ? 'stateType')    AS has_state_type,
       count(*) FILTER (WHERE p1 ? 'pointUuid')    AS has_point_uuid,
       count(*) FILTER (WHERE p1 ? 'locationCode') AS has_location_code,
       count(*) FILTER (WHERE p1 ? 'platenumber')  AS has_plate
  FROM x;

\echo '== 4. 轨迹点时间单调性（严格倒序应为 0；同秒并列点属正常业务） =='
WITH s AS (
    SELECT cid, trailpoints FROM jl_data01.zdata_trail_fitting
     WHERE extime >= :'since' AND array_length(trailpoints, 1) >= 2
     LIMIT 500
), p AS (
    SELECT cid, ord, (pt::jsonb ->> 'captureTime')::timestamptz AS ct
      FROM s, unnest(trailpoints) WITH ORDINALITY u(pt, ord)
), j AS (
    SELECT ct, lag(ct) OVER (PARTITION BY cid ORDER BY ord) AS prev
      FROM p
)
SELECT count(*) AS pairs,
       count(*) FILTER (WHERE prev IS NOT NULL AND ct < prev) AS time_reversed,
       count(*) FILTER (WHERE prev IS NOT NULL AND ct = prev) AS same_instant
  FROM j;

\echo '== 5. 分区落位（新数据必须落在 heap 分区） =='
SELECT c.relname AS partition,
       CASE WHEN c.relam = (SELECT oid FROM pg_am WHERE amname = 'columnar')
            THEN 'columnar' ELSE 'heap' END AS storage,
       pg_size_pretty(pg_total_relation_size(c.oid)) AS size
  FROM pg_inherits i
  JOIN pg_class p ON p.oid = i.inhparent
  JOIN pg_class c ON c.oid = i.inhrelid
 WHERE p.relname = 'zdata_trail_fitting'
 ORDER BY c.relname DESC
 LIMIT 6;
