-- 造数质量：车速分布（相邻点大圆距离/时间差）、点数/时间单调性、版本基线、表计数
\pset pager off
\timing off
DROP TABLE IF EXISTS pg_temp.tp;
CREATE TEMP TABLE tp AS
SELECT t.cid, t.plate, t.version_no,
       (p->>'stateType') AS state,
       (p->>'captureTime')::timestamptz AS ct,
       (p->>'lon')::double precision AS lon,
       (p->>'lat')::double precision AS lat,
       lower(replace(p->>'pointUuid','-','')) AS pu
FROM jl_data01.zdata_trail_fitting t
JOIN jl_data01.zdata_trail_cid_anchor a ON a.cid = t.cid,
     LATERAL jsonb_array_elements(jl_data01.opt2_trailpoints_json(t.trailpoints_bin, t.plate)::jsonb) p;

SELECT 'points_total' AS metric, count(*) AS v, count(DISTINCT cid) AS trails FROM tp;
SELECT 'point_count_mismatch' AS metric, count(*) AS trails FROM (
  SELECT cid, count(*) c FROM tp GROUP BY cid) s JOIN jl_data01.zdata_trail_fitting t USING (cid)
WHERE s.c <> t.point_count;

CREATE TEMP TABLE seq AS
SELECT cid, ct, lon, lat,
       lag(ct) OVER (PARTITION BY cid ORDER BY ct, pu) AS prev_ct,
       lag(lon) OVER (PARTITION BY cid ORDER BY ct, pu) AS prev_lon,
       lag(lat) OVER (PARTITION BY cid ORDER BY ct, pu) AS prev_lat
FROM tp WHERE lon IS NOT NULL AND lat IS NOT NULL;
CREATE TEMP TABLE spd AS
SELECT cid,
       (6371.0 * 2 * asin(sqrt(power(sin(radians(lat - prev_lat)/2),2)
         + cos(radians(prev_lat))*cos(radians(lat))*power(sin(radians(lon - prev_lon)/2),2))))
         / NULLIF(extract(epoch FROM (ct - prev_ct))/3600.0, 0) AS kmh,
       extract(epoch FROM (ct - prev_ct)) AS dt_s
FROM seq WHERE prev_ct IS NOT NULL;
SELECT 'speed_segments' AS metric, count(*) AS n,
       round(avg(kmh)::numeric,1) AS avg_kmh,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY kmh)::numeric,1) AS p50,
       round(percentile_cont(0.95) WITHIN GROUP (ORDER BY kmh)::numeric,1) AS p95,
       round(percentile_cont(0.99) WITHIN GROUP (ORDER BY kmh)::numeric,1) AS p99,
       round(max(kmh)::numeric,1) AS max_kmh,
       count(*) FILTER (WHERE kmh > 200) AS over200,
       count(*) FILTER (WHERE kmh > 150) AS over150,
       count(*) FILTER (WHERE kmh BETWEEN 0 AND 150) AS in_0_150
FROM spd WHERE dt_s > 0 AND kmh IS NOT NULL;
SELECT 'time_non_monotonic' AS metric, count(*) AS n FROM (
  SELECT cid, ct, lag(ct) OVER (PARTITION BY cid ORDER BY ct, pu) pct FROM tp) s WHERE pct IS NOT NULL AND ct < pct;

SELECT 'version' AS metric, t.version_no, count(*) AS rows FROM jl_data01.zdata_trail_fitting t JOIN jl_data01.zdata_trail_cid_anchor a USING (cid) GROUP BY version_no ORDER BY version_no;
SELECT 'patch_rows' AS metric, count(*) FROM jl_data01.zdata_trail_fitting_patch;
SELECT 'anchor_rows' AS metric, count(*) FROM jl_data01.zdata_trail_cid_anchor;
SELECT 'dup_cid' AS metric, count(*) FROM (SELECT cid FROM jl_data01.zdata_trail_fitting GROUP BY cid HAVING count(*) > 1) s;

SELECT 'table_counts' AS metric,
  (SELECT count(*) FROM jl_data01.zdata_trail_fitting) trail,
  (SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode) snap,
  (SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01) fee,
  (SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_enter_01) enter,
  (SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01) exit,
  (SELECT count(*) FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure) weight;
