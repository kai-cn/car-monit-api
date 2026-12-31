-- 67/68 号标识契约验收：轨迹点 pointUuid 与 8 张流水表业务键的命中矩阵
-- 输出：results/03_identity_matrix.tsv（由 psql -A -F '\t' 重定向）
\pset pager off
\timing off

DROP TABLE IF EXISTS pg_temp.tp;
CREATE TEMP TABLE tp AS
SELECT t.cid,
       t.plate,
       (p ->> 'stateType') AS state,
       (p ->> 'captureTime') AS ct,
       lower(replace(p ->> 'pointUuid', '-', '')) AS pu
FROM jl_data01.zdata_trail_fitting t
JOIN jl_data01.zdata_trail_cid_anchor a ON a.cid = t.cid,
     LATERAL jsonb_array_elements(jl_data01.opt2_trailpoints_json(t.trailpoints_bin, t.plate)::jsonb) p;

DROP TABLE IF EXISTS pg_temp.keys;
CREATE TEMP TABLE keys AS
SELECT 'ZdTrails:FeeRecord' AS state, lower(replace(cid::text, '-', '')) AS k
  FROM jl_data01.ods_lwzxsfsj_fee_records_01 WHERE cid IS NOT NULL
UNION ALL
SELECT 'ZdTrails:FeeStationEnter', lower(replace(cid::text, '-', ''))
  FROM jl_data01.ods_lwzxsfsj_fee_station_enter_01 WHERE cid IS NOT NULL
UNION ALL
SELECT 'ZdTrails:FeeStationExit', lower(replace(cid::text, '-', ''))
  FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01 WHERE cid IS NOT NULL
UNION ALL
SELECT 'ZdTrails:GantryCapture', lower(replace(datauuid::text, '-', ''))
  FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode WHERE datauuid IS NOT NULL
UNION ALL
SELECT 'ZdTrails:StationCapture', lower(replace(datauuid::text, '-', ''))
  FROM jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode WHERE datauuid IS NOT NULL
UNION ALL
SELECT 'ZdTrails:ProvCapture', lower(replace(datauuid::text, '-', ''))
  FROM jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode WHERE datauuid IS NOT NULL
UNION ALL
SELECT 'ZdTrails:BorderWeighing', lower(replace(datauuid::text, '-', ''))
  FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure WHERE datauuid IS NOT NULL
UNION ALL
SELECT 'ZdTrails:ServiceAreaCapture', lower(replace(datauuid::text, '-', ''))
  FROM jl_data01.ods_cxzt_fwqclls WHERE datauuid IS NOT NULL;

-- 1) 轨迹点总量 / 唯一性
SELECT 'points' AS metric,
       count(*) AS total,
       count(DISTINCT pu) AS distinct_pu,
       count(*) - count(DISTINCT pu) AS dup_pu
FROM tp;

-- 2) 逐状态命中矩阵（own=命中本表业务键，cross=命中其它表业务键）
SELECT s.state,
       count(*) AS points,
       count(*) FILTER (WHERE has_own) AS hit_own,
       count(*) FILTER (WHERE has_cross) AS hit_cross,
       round(100.0 * count(*) FILTER (WHERE has_own) / NULLIF(count(*), 0), 2) AS hit_pct
FROM (
  SELECT tp.state, tp.pu,
         bool_or(k.state = tp.state) AS has_own,
         bool_or(k.state IS NOT NULL AND k.state <> tp.state) AS has_cross
  FROM tp LEFT JOIN keys k ON k.k = tp.pu
  GROUP BY tp.state, tp.pu
) s
GROUP BY s.state
ORDER BY s.state;

-- 2b) guid 命中（省界抓拍设备侧辅键，契约要求 0 命中）
SELECT 'guid_hits' AS metric, count(*) AS hits
FROM tp
JOIN jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode g
  ON g.guid IS NOT NULL AND lower(replace(g.guid::text, '-', '')) = tp.pu;

-- 3) 轨迹 cid 契约：Hashing.trailCid(plateKey, anchorPointUuid32) = md5(plate | pointUuid32hex)。
--    TrailPoint 内部 pointUuid 为 32hex（无横线），JSON 解码才格式化为 uuid36；首点按 captureTime 再 pointUuid 排序。
--    代码契约（TrailAggregateFunction#publish）：首次发布定型 cid 后冻结，迟到补点即使 captureTime 更早也不改 cid，
--    因此除「最终首点精确匹配」外，同时统计「轨迹内任一锚点匹配」与「32hex 格式合规」。
WITH pts AS (
  SELECT cid, plate, pu, state, ct,
         md5(plate || '|' || pu) AS expect_cid
  FROM tp
), ranked AS (
  SELECT p.*, row_number() OVER (PARTITION BY cid ORDER BY ct::timestamptz, pu) AS rn
  FROM pts p
), agg AS (
  SELECT cid, max(expect_cid) AS dummy,
         max(CASE WHEN rn = 1 AND expect_cid = replace(cid::text, '-', '') THEN 1 ELSE 0 END) AS first_hit,
         max(CASE WHEN expect_cid = replace(cid::text, '-', '') THEN 1 ELSE 0 END) AS any_point_hit
  FROM ranked GROUP BY cid
)
SELECT 'cid_32hex_format' AS metric, count(*) AS trails,
       count(*) FILTER (WHERE replace(cid::text, '-', '') ~ '^[0-9a-f]{32}$') AS exact_match
FROM jl_data01.zdata_trail_fitting t JOIN jl_data01.zdata_trail_cid_anchor a USING (cid)
GROUP BY 1
UNION ALL
SELECT 'cid_first_point_md5(plate|pu32)', count(*), sum(first_hit)::bigint FROM agg GROUP BY 1
UNION ALL
SELECT 'cid_any_point_md5(plate|pu32)', count(*), sum(any_point_hit)::bigint FROM agg GROUP BY 1;

-- 4) 版本列基线
SELECT 'version_baseline' AS metric, version_no, count(*) AS rows
FROM jl_data01.zdata_trail_fitting
GROUP BY version_no ORDER BY version_no;
