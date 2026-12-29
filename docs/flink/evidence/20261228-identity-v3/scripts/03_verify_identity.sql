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
FROM jl_identity.zdata_trail_fitting t,
     LATERAL jsonb_array_elements(jl_identity.opt2_trailpoints_json(t.trailpoints_bin, t.plate)::jsonb) p;

DROP TABLE IF EXISTS pg_temp.keys;
CREATE TEMP TABLE keys AS
SELECT 'ZdTrails:FeeRecord' AS state, lower(replace(cid::text, '-', '')) AS k
  FROM jl_identity.ods_lwzxsfsj_fee_records_01 WHERE cid IS NOT NULL
UNION ALL
SELECT 'ZdTrails:FeeStationEnter', lower(replace(cid::text, '-', ''))
  FROM jl_identity.ods_lwzxsfsj_fee_station_enter_01 WHERE cid IS NOT NULL
UNION ALL
SELECT 'ZdTrails:FeeStationExit', lower(replace(cid::text, '-', ''))
  FROM jl_identity.ods_lwzxsfsj_fee_station_exit_01 WHERE cid IS NOT NULL
UNION ALL
SELECT 'ZdTrails:GantryCapture', lower(replace(datauuid::text, '-', ''))
  FROM jl_identity.ods_rt_szdn_snapshot_flow_addcode WHERE datauuid IS NOT NULL
UNION ALL
SELECT 'ZdTrails:StationCapture', lower(replace(datauuid::text, '-', ''))
  FROM jl_identity.ods_rt_szdn_snapshot_flow_stationcapture_addcode WHERE datauuid IS NOT NULL
UNION ALL
SELECT 'ZdTrails:ProvCapture', lower(replace(datauuid::text, '-', ''))
  FROM jl_identity.ods_rt_szdn_snapshot_flow_provcapture_addcode WHERE datauuid IS NOT NULL
UNION ALL
SELECT 'ZdTrails:BorderWeighing', lower(replace(datauuid::text, '-', ''))
  FROM jl_identity.ods_szdn_province_border_vehicle_weight_newstructure WHERE datauuid IS NOT NULL
UNION ALL
SELECT 'ZdTrails:ServiceAreaCapture', lower(replace(datauuid::text, '-', ''))
  FROM jl_identity.ods_cxzt_fwqclls WHERE datauuid IS NOT NULL;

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
JOIN jl_identity.ods_rt_szdn_snapshot_flow_provcapture_addcode g
  ON g.guid IS NOT NULL AND lower(replace(g.guid::text, '-', '')) = tp.pu;

-- 3) 轨迹 cid 是否等于 md5(plateKey|最早点 sourceKey)：按契约（收费三表 32hex、抓拍五表 uuid36）还原原文
-- 首点口径必须与 codec 排序完全一致：captureTime → 状态优先级（出入口优先）→ sourceKey，
-- 否则同一时刻多源点（如入口同时有 FeeStationEnter + StationCapture）会取到不同首点导致误判
WITH firsts AS (
  SELECT DISTINCT ON (cid) cid, pu, state
  FROM tp
  ORDER BY cid, ct,
           CASE state
             WHEN 'ZdTrails:FeeStationEnter' THEN 0
             WHEN 'ZdTrails:FeeStationExit' THEN 1
             WHEN 'ZdTrails:FeeRecord' THEN 2
             WHEN 'ZdTrails:BorderWeighing' THEN 3
             WHEN 'ZdTrails:ProvCapture' THEN 4
             WHEN 'ZdTrails:StationCapture' THEN 5
             WHEN 'ZdTrails:GantryCapture' THEN 6
             WHEN 'ZdTrails:ServiceAreaCapture' THEN 7
             ELSE 50 END,
           pu
)
SELECT 'cid_formula' AS metric,
       count(*) AS trails,
       count(*) FILTER (WHERE replace(cid::text, '-', '') = md5(plate || '|' ||
           CASE WHEN state IN ('ZdTrails:FeeRecord', 'ZdTrails:FeeStationEnter', 'ZdTrails:FeeStationExit')
                THEN pu
                ELSE substring(pu from 1 for 8) || '-' || substring(pu from 9 for 4) || '-'
                     || substring(pu from 13 for 4) || '-' || substring(pu from 17 for 4) || '-'
                     || substring(pu from 21 for 12)
           END)) AS exact_match
FROM (
  SELECT f.cid, f.pu, f.state, t.plate
  FROM firsts f JOIN jl_identity.zdata_trail_fitting t ON t.cid = f.cid
) s;

-- 4) 版本列基线
SELECT 'version_baseline' AS metric, version_no, count(*) AS rows
FROM jl_identity.zdata_trail_fitting
GROUP BY version_no ORDER BY version_no;
