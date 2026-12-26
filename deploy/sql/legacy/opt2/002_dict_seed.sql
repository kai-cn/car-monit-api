-- ============================================================================
-- opt2 迁移落地 002：字典/维度表种子 + 枚举码表 opt2_code_map
-- 输入：legacy jl_data01 维表（ods_szdn_*/ods_yhgl_v_base_org/zdata_location_dict）与事实表码/名称对
-- 原则：维表 ∪ 事实表码/名称对 → 按 code 稳定排序分配 smallint id；未覆盖项显式补码/兜底。
-- ============================================================================
SET search_path TO jl_data01;

-- ---------- 1. dim_road ----------
WITH src AS (
  SELECT road_code, NULL::text AS road_name FROM ods_szdn_gantry
  UNION ALL SELECT road_code, road_name FROM ods_szdn_section
  UNION ALL SELECT road_code, NULL FROM ods_szdn_service
  UNION ALL SELECT roadcode, roadname FROM zdata_location_dict
  UNION ALL SELECT roadcode, roadname FROM ods_rt_szdn_snapshot_flow_addcode
), agg AS (
  SELECT road_code,
         (array_agg(road_name ORDER BY road_name) FILTER (WHERE road_name IS NOT NULL AND btrim(road_name) <> ''))[1] AS road_name
  FROM src
  WHERE road_code IS NOT NULL AND btrim(road_code) <> ''
  GROUP BY road_code
)
INSERT INTO dim_road (road_id, road_code, road_name)
SELECT row_number() OVER (ORDER BY road_code)::smallint, road_code, road_name FROM agg;

-- ---------- 2. dim_section ----------
WITH src AS (
  SELECT section_code, section_name FROM ods_szdn_section
  UNION ALL SELECT sectioncode, sectionname FROM zdata_location_dict
  UNION ALL SELECT sectioncode, sectionname FROM ods_rt_szdn_snapshot_flow_addcode
  UNION ALL SELECT section_code, NULL FROM ods_szdn_toll
  UNION ALL SELECT section_code, section_name FROM ods_szdn_service
), agg AS (
  SELECT section_code,
         (array_agg(section_name ORDER BY section_name) FILTER (WHERE section_name IS NOT NULL AND btrim(section_name) <> ''))[1] AS section_name
  FROM src
  WHERE section_code IS NOT NULL AND btrim(section_code) <> ''
  GROUP BY section_code
)
INSERT INTO dim_section (section_id, section_code, section_name)
SELECT row_number() OVER (ORDER BY section_code)::smallint, section_code, section_name FROM agg;

-- ---------- 3. dim_org ----------
WITH src AS (
  SELECT org_code, org_name FROM ods_yhgl_v_base_org
  UNION ALL SELECT orgcode, orgname FROM zdata_location_dict
  UNION ALL SELECT orgcode, orgname FROM ods_rt_szdn_snapshot_flow_addcode
  UNION ALL SELECT lpad(orgcode::text, 9, '0'), NULL FROM ods_rt_szdn_snapshot_flow_stationcapture_addcode WHERE orgcode IS NOT NULL
  UNION ALL SELECT org_code, org_name FROM ods_szdn_toll
  UNION ALL SELECT org_code, NULL FROM ods_szdn_gantry
  UNION ALL SELECT org_code, org_name FROM ods_szdn_service
  UNION ALL SELECT org_code, org_name FROM ods_szdn_section
), agg AS (
  SELECT org_code,
         (array_agg(org_name ORDER BY org_name) FILTER (WHERE org_name IS NOT NULL AND btrim(org_name) <> ''))[1] AS org_name
  FROM src
  WHERE org_code IS NOT NULL AND btrim(org_code) <> ''
  GROUP BY org_code
)
INSERT INTO dim_org (org_id, org_code, org_name)
SELECT row_number() OVER (ORDER BY org_code)::smallint, org_code, org_name FROM agg;

-- ---------- 4. dim_toll ----------
WITH src AS (
  SELECT toll_code AS code, toll_name AS name, org_code, hex_code, 'ods_szdn_toll' AS source, 1 AS prio
  FROM ods_szdn_toll
  UNION ALL
  SELECT standard_code, name, orgcode, NULL, 'location_dict', 2
  FROM zdata_location_dict WHERE type = 'toll' AND standard_code IS NOT NULL
  UNION ALL
  SELECT tollcode, tollname, orgcode, hexcode, 'addcode', 3
  FROM ods_rt_szdn_snapshot_flow_addcode WHERE tollcode IS NOT NULL
  UNION ALL
  SELECT tollcode, tollname, lpad(orgcode::text, 9, '0'), NULL, 'station', 4
  FROM ods_rt_szdn_snapshot_flow_stationcapture_addcode WHERE tollcode IS NOT NULL
  UNION ALL
  SELECT entollstationid, entollstationname, NULL, NULL, 'exit_entry', 5
  FROM ods_lwzxsfsj_fee_station_exit_01
  UNION ALL
  SELECT extollstationid, extollstationname, NULL, NULL, 'exit_exit', 5
  FROM ods_lwzxsfsj_fee_station_exit_01
  UNION ALL
  SELECT entollstationid, entollstationname, NULL, NULL, 'trail_entry', 6
  FROM zdata_trail_fitting
  UNION ALL
  SELECT extollstationid, extollstationname, NULL, NULL, 'trail_exit', 6
  FROM zdata_trail_fitting
  UNION ALL
  SELECT entollstationid, NULL, NULL, NULL, 'enter', 7
  FROM ods_lwzxsfsj_fee_station_enter_01
  UNION ALL
  SELECT entollstationhex, NULL, NULL, NULL, 'fee_entollstationhex', 8
  FROM ods_lwzxsfsj_fee_records_01
), cleaned AS (
  SELECT * FROM src
  WHERE code IS NOT NULL AND btrim(code) <> '' AND code NOT IN ('-1', '0')
), agg AS (
  SELECT code,
         (array_agg(name ORDER BY prio, name) FILTER (WHERE name IS NOT NULL AND btrim(name) <> ''))[1] AS name,
         (array_agg(org_code ORDER BY prio, org_code) FILTER (WHERE org_code IS NOT NULL AND btrim(org_code) <> ''))[1] AS org_code,
         (array_agg(hex_code ORDER BY prio, hex_code) FILTER (WHERE hex_code IS NOT NULL AND btrim(hex_code) <> ''))[1] AS hex_code,
         (array_agg(source ORDER BY prio))[1] AS source
  FROM cleaned
  GROUP BY code
)
INSERT INTO dim_toll (toll_id, toll_code, toll_name, org_id, hex_code, source)
SELECT row_number() OVER (ORDER BY a.code)::smallint, a.code, a.name, o.org_id, a.hex_code, a.source
FROM agg a LEFT JOIN dim_org o ON o.org_code = a.org_code;

-- ---------- 5. dim_gantry ----------
WITH src AS (
  SELECT gantry_code AS code, gantry_name AS name, road_code, section_code, toll_code, org_code,
         hex_code, pile_no, lon, lat, NULL::text AS ip, 'ods_szdn_gantry' AS source, 1 AS prio
  FROM ods_szdn_gantry
  UNION ALL
  SELECT gantry_code, gantry_name, NULL, NULL, NULL, org_code, NULL, NULL, NULL, NULL, ip, 'ods_szdn_gantry_ip', 2
  FROM ods_szdn_gantry_ip
  UNION ALL
  SELECT standard_code, name, roadcode, sectioncode, tollcode, orgcode, NULL, pile_no, longitude::text, latitude::text,
         CASE WHEN raw_code LIKE 'gantryip:%' THEN substr(raw_code, 10) END, 'location_dict', 3
  FROM zdata_location_dict WHERE type = 'gantry' AND standard_code IS NOT NULL
  UNION ALL
  SELECT gantrycode, gantryname, roadcode, sectioncode, tollcode, orgcode, hexcode, pileno, lon::text, lat::text,
         deviceip, 'addcode', 4
  FROM ods_rt_szdn_snapshot_flow_addcode WHERE gantrycode IS NOT NULL
  UNION ALL
  SELECT gantryid, NULL, NULL, NULL, NULL, NULL, gantryhex, NULL, NULL, NULL, NULL, 'fee_gantryid', 5
  FROM ods_lwzxsfsj_fee_records_01 WHERE gantryid IS NOT NULL
), cleaned AS (
  SELECT * FROM src WHERE code IS NOT NULL AND btrim(code) <> ''
), agg AS (
  SELECT code,
         (array_agg(name ORDER BY prio, name) FILTER (WHERE name IS NOT NULL AND btrim(name) <> ''))[1] AS name,
         (array_agg(road_code ORDER BY prio, road_code) FILTER (WHERE road_code IS NOT NULL AND btrim(road_code) <> ''))[1] AS road_code,
         (array_agg(section_code ORDER BY prio, section_code) FILTER (WHERE section_code IS NOT NULL AND btrim(section_code) <> ''))[1] AS section_code,
         (array_agg(toll_code ORDER BY prio, toll_code) FILTER (WHERE toll_code IS NOT NULL AND btrim(toll_code) <> ''))[1] AS toll_code,
         (array_agg(org_code ORDER BY prio, org_code) FILTER (WHERE org_code IS NOT NULL AND btrim(org_code) <> ''))[1] AS org_code,
         (array_agg(hex_code ORDER BY prio, hex_code) FILTER (WHERE hex_code IS NOT NULL AND btrim(hex_code) <> ''))[1] AS hex_code,
         (array_agg(pile_no ORDER BY prio, pile_no) FILTER (WHERE pile_no IS NOT NULL AND btrim(pile_no) <> ''))[1] AS pile_no,
         (array_agg(CASE WHEN lon ~ '^-?[0-9]+(\.[0-9]+)?$' THEN round(lon::numeric * 1000000)::int END ORDER BY prio)
            FILTER (WHERE lon ~ '^-?[0-9]+(\.[0-9]+)?$'))[1] AS lon_i,
         (array_agg(CASE WHEN lat ~ '^-?[0-9]+(\.[0-9]+)?$' THEN round(lat::numeric * 1000000)::int END ORDER BY prio)
            FILTER (WHERE lat ~ '^-?[0-9]+(\.[0-9]+)?$'))[1] AS lat_i,
         (array_agg(opt2_ip2int(ip) ORDER BY prio) FILTER (WHERE opt2_ip2int(ip) IS NOT NULL))[1] AS device_ip,
         (array_agg(source ORDER BY prio))[1] AS source
  FROM cleaned
  GROUP BY code
)
INSERT INTO dim_gantry (gantry_id, gantry_code, gantry_name, road_id, section_id, toll_id, org_id,
                        hex_code, pile_no, lon, lat, device_ip)
SELECT row_number() OVER (ORDER BY a.code)::smallint, a.code, a.name, r.road_id, s.section_id, t.toll_id, o.org_id,
       a.hex_code, a.pile_no, a.lon_i, a.lat_i, a.device_ip
FROM agg a
LEFT JOIN dim_road r ON r.road_code = a.road_code
LEFT JOIN dim_section s ON s.section_code = a.section_code
LEFT JOIN dim_toll t ON t.toll_code = a.toll_code
LEFT JOIN dim_org o ON o.org_code = a.org_code;

-- ---------- 6. dim_service_area ----------
WITH src AS (
  SELECT service_code AS code, service_name AS name, NULL::text AS ip, 1 AS prio
  FROM ods_szdn_service WHERE service_code IS NOT NULL
  UNION ALL
  SELECT standard_code, name,
         CASE WHEN raw_code LIKE 'serviceip:%' THEN substr(raw_code, 11) END, 2
  FROM zdata_location_dict WHERE type = 'service' AND standard_code IS NOT NULL
), agg AS (
  SELECT code,
         (array_agg(name ORDER BY prio, name) FILTER (WHERE name IS NOT NULL AND btrim(name) <> ''))[1] AS name,
         (array_agg(opt2_ip2int(ip) ORDER BY prio) FILTER (WHERE opt2_ip2int(ip) IS NOT NULL))[1] AS ip_i
  FROM src WHERE code IS NOT NULL AND btrim(code) <> ''
  GROUP BY code
)
INSERT INTO dim_service_area (service_id, service_code, service_name, ip_address)
SELECT row_number() OVER (ORDER BY code)::smallint, code, name, ip_i FROM agg;

-- ---------- 7. dim_obu ----------
INSERT INTO dim_obu (obu_id, obu_sn, obu_mac, plate)
SELECT row_number() OVER (ORDER BY obusn)::integer,
       obusn,
       CASE WHEN min(obumac) ~ '^[0-9A-Fa-f]{8}$' THEN decode(min(obumac), 'hex') END,
       min(split_part(vehicleplate, '_', 1))
FROM ods_lwzxsfsj_fee_records_01
WHERE obusn IS NOT NULL AND btrim(obusn) <> ''
GROUP BY obusn;

-- ---------- 8. dim_location ----------
-- 8.1 zdata_location_dict 原样沿用 id 作为 location_id
INSERT INTO dim_location (location_id, location_type, location_code, name, road_id, section_id, toll_id, org_id,
                          pile_no, lon, lat, device_ip)
SELECT d.id,
       CASE d.type WHEN 'gantry' THEN 1 WHEN 'toll' THEN 2 WHEN 'service' THEN 3 ELSE 9 END,
       coalesce(NULLIF(btrim(d.standard_code), ''), d.raw_code),
       d.name,
       r.road_id, s.section_id, t.toll_id, o.org_id,
       left(d.pile_no, 32),
       CASE WHEN d.longitude IS NOT NULL THEN round(d.longitude * 1000000)::int END,
       CASE WHEN d.latitude IS NOT NULL THEN round(d.latitude * 1000000)::int END,
       opt2_ip2int(CASE
         WHEN d.raw_code LIKE 'gantryip:%' THEN substr(d.raw_code, 10)
         WHEN d.raw_code LIKE 'stationip:%' THEN substr(d.raw_code, 11)
         WHEN d.raw_code LIKE 'serviceip:%' THEN substr(d.raw_code, 11)
       END)
FROM zdata_location_dict d
LEFT JOIN dim_road r ON r.road_code = d.roadcode
LEFT JOIN dim_section s ON s.section_code = d.sectioncode
LEFT JOIN dim_toll t ON t.toll_code = d.tollcode
LEFT JOIN dim_org o ON o.org_code = d.orgcode;

-- 8.2 补 dim_gantry 中未收录到 dim_location 的门架码
INSERT INTO dim_location (location_id, location_type, location_code, name, road_id, section_id, toll_id, org_id,
                          pile_no, lon, lat, device_ip)
SELECT (SELECT max(location_id) FROM dim_location) + row_number() OVER (ORDER BY g.gantry_code),
       1, g.gantry_code, g.gantry_name, g.road_id, g.section_id, g.toll_id, g.org_id,
       g.pile_no, g.lon, g.lat, g.device_ip
FROM dim_gantry g
WHERE NOT EXISTS (
  SELECT 1 FROM dim_location l WHERE l.location_code = g.gantry_code
);

-- 8.3 补轨迹点里未收录的位置（locationId / locationCode 兜底）
WITH pts AS (
  SELECT jsonb_array_elements_text(to_jsonb(trailpoints))::jsonb AS p FROM zdata_trail_fitting
), refs AS (
  SELECT DISTINCT
         coalesce(p->>'locationId', p->>'locationCode') AS ref,
         p->>'locationCode' AS code
  FROM pts
  WHERE coalesce(p->>'locationId', p->>'locationCode') IS NOT NULL
), missing AS (
  SELECT r.* FROM refs r
  WHERE NOT EXISTS (
    SELECT 1 FROM dim_location l
    WHERE l.location_code = r.ref OR l.location_code = r.code OR l.name = r.ref
  )
)
INSERT INTO dim_location (location_id, location_type, location_code, name, device_ip)
SELECT (SELECT max(location_id) FROM dim_location) + row_number() OVER (ORDER BY ref),
       9, ref, ref,
       opt2_ip2int(CASE WHEN code LIKE 'devip:%' THEN substr(code, 7) END)
FROM missing;

-- 8.4 补省界称重 location 文本（如 宜春管理中心金山省界）
INSERT INTO dim_location (location_id, location_type, location_code, name)
SELECT (SELECT max(location_id) FROM dim_location) + row_number() OVER (ORDER BY loc),
       9, 'bwlocation:' || loc, loc
FROM (SELECT DISTINCT location AS loc FROM ods_szdn_province_border_vehicle_weight_newstructure
      WHERE location IS NOT NULL AND btrim(location) <> '') w
WHERE NOT EXISTS (SELECT 1 FROM dim_location l WHERE l.name = w.loc OR l.location_code = 'bwlocation:' || w.loc);

-- ---------- 9. opt2_code_map：枚举码表（known + 动态补齐） ----------
INSERT INTO opt2_code_map (domain, raw_value, code, note) VALUES
  ('datasource', 'ZdTrails:GantryCapture', 1, '门架抓拍'),
  ('datasource', 'ZdTrails:ProvCapture', 2, '省界抓拍'),
  ('datasource', 'ZdTrails:StationCapture', 3, '收费站抓拍'),
  ('datasource', 'ZdTrails:BorderWeighing', 4, '省界称重'),
  ('cameratype', 'GantryHuawei', 1, NULL),
  ('cameratype', 'GantryXinluwei', 2, NULL),
  ('cameratype', 'GantryHaikang', 3, NULL),
  ('cameratype', 'StationCapture', 4, NULL),
  ('car_brand', '未知', 0, '未知/空'),
  ('result_type', '视频流', 1, NULL),
  ('cover', '正常', 1, NULL),
  ('env_state', '其他', 1, NULL),
  ('vehicle_color', 'Z', 0, '称重原始码 Z=未知'),
  ('vehicle_type', 'X99', 0, '称重原始码 X99=其他'),
  ('data_type', 'weigh', 1, NULL),
  ('outbox_table', 'carmonitdb.car_warning_info', 1, NULL),
  ('outbox_table', 'zdata_trail_fitting', 2, NULL),
  ('outbox_op', 'I', 1, NULL),
  ('outbox_op', 'U', 2, NULL),
  ('outbox_op', 'D', 3, NULL),
  ('outbox_status', 'PENDING', 0, '待发送（部分索引 WHERE status=0）'),
  ('outbox_status', 'SENT', 1, '已发送'),
  ('outbox_status', 'FAILED', 2, '失败');

-- 动态补齐：未在 known 表中的取值按 raw_value 排序从 max(code)+1 递增
WITH v AS (
  SELECT DISTINCT x.raw FROM (
    SELECT datasource AS raw FROM ods_rt_szdn_snapshot_flow_addcode
    UNION ALL SELECT datasource FROM ods_rt_szdn_snapshot_flow_provcapture_addcode
    UNION ALL SELECT datasource FROM ods_rt_szdn_snapshot_flow_stationcapture_addcode
    UNION ALL SELECT "dataSource" FROM ods_szdn_province_border_vehicle_weight_newstructure
  ) x WHERE x.raw IS NOT NULL AND btrim(x.raw) <> ''
)
INSERT INTO opt2_code_map (domain, raw_value, code, note)
SELECT 'datasource', raw,
       (coalesce((SELECT max(code) FROM opt2_code_map WHERE domain = 'datasource'), 0)
        + row_number() OVER (ORDER BY raw))::smallint, 'auto'
FROM v WHERE NOT EXISTS (SELECT 1 FROM opt2_code_map m WHERE m.domain = 'datasource' AND m.raw_value = v.raw);

WITH v AS (
  SELECT DISTINCT x.raw FROM (
    SELECT cameratype AS raw FROM ods_rt_szdn_snapshot_flow_addcode
    UNION ALL SELECT cameratype FROM ods_rt_szdn_snapshot_flow_stationcapture_addcode
  ) x WHERE x.raw IS NOT NULL AND btrim(x.raw) <> ''
)
INSERT INTO opt2_code_map (domain, raw_value, code, note)
SELECT 'cameratype', raw,
       (coalesce((SELECT max(code) FROM opt2_code_map WHERE domain = 'cameratype'), 0)
        + row_number() OVER (ORDER BY raw))::smallint, 'auto'
FROM v WHERE NOT EXISTS (SELECT 1 FROM opt2_code_map m WHERE m.domain = 'cameratype' AND m.raw_value = v.raw);

WITH v AS (
  SELECT DISTINCT x.raw FROM (
    SELECT carbrand AS raw FROM ods_rt_szdn_snapshot_flow_addcode
    UNION ALL SELECT carbrand FROM ods_rt_szdn_snapshot_flow_stationcapture_addcode
  ) x WHERE x.raw IS NOT NULL AND btrim(x.raw) <> ''
)
INSERT INTO opt2_code_map (domain, raw_value, code, note)
SELECT 'car_brand', raw,
       (coalesce((SELECT max(code) FROM opt2_code_map WHERE domain = 'car_brand'), 0)
        + row_number() OVER (ORDER BY raw))::smallint, 'auto'
FROM v WHERE NOT EXISTS (SELECT 1 FROM opt2_code_map m WHERE m.domain = 'car_brand' AND m.raw_value = v.raw);

WITH v AS (
  SELECT DISTINCT rateversion AS raw FROM ods_lwzxsfsj_fee_records_01
  WHERE rateversion IS NOT NULL AND btrim(rateversion) <> ''
)
INSERT INTO opt2_code_map (domain, raw_value, code, note)
SELECT 'fee_rate_version', raw,
       (coalesce((SELECT max(code) FROM opt2_code_map WHERE domain = 'fee_rate_version'), 0)
        + row_number() OVER (ORDER BY raw))::smallint, '含竖线文本无损映射'
FROM v WHERE NOT EXISTS (SELECT 1 FROM opt2_code_map m WHERE m.domain = 'fee_rate_version' AND m.raw_value = v.raw);

-- 动态补齐完成（未在 known 表中的取值已按 raw_value 排序从 max(code)+1 递增）

-- 拍摄场景码表（重设计补列：保留 legacy 码值，文本→码映射用于反查/展示）
INSERT INTO opt2_code_map (domain, raw_value, code, note)
SELECT DISTINCT 'side_scene_type', sidescenetype, sidescenetypecode, '车侧拍摄场景（legacy 码值）'
FROM ods_rt_szdn_snapshot_flow_provcapture_addcode
WHERE sidescenetype IS NOT NULL AND sidescenetypecode IS NOT NULL
ON CONFLICT (domain, raw_value) DO NOTHING;

INSERT INTO opt2_code_map (domain, raw_value, code, note)
SELECT DISTINCT 'head_scene_type', headscenetype, headscenetypecode, '车头拍摄场景（legacy 码值）'
FROM ods_rt_szdn_snapshot_flow_provcapture_addcode
WHERE headscenetype IS NOT NULL AND headscenetypecode IS NOT NULL
ON CONFLICT (domain, raw_value) DO NOTHING;

-- 归档表码表域（ods_raw_event_archive 的 source_table / kafka_topic smallint 码）
INSERT INTO opt2_code_map (domain, raw_value, code, note) VALUES
  ('archive_source_table', 'ods_rt_szdn_snapshot_flow_addcode', 1, '门架抓拍'),
  ('archive_source_table', 'ods_rt_szdn_snapshot_flow_provcapture_addcode', 2, '省界抓拍'),
  ('archive_source_table', 'ods_rt_szdn_snapshot_flow_stationcapture_addcode', 3, '收费站抓拍'),
  ('archive_source_table', 'ods_lwzxsfsj_fee_records_01', 4, '收费流水'),
  ('archive_source_table', 'ods_lwzxsfsj_fee_station_enter_01', 5, '入口站流水'),
  ('archive_source_table', 'ods_lwzxsfsj_fee_station_exit_01', 6, '出口站流水'),
  ('archive_source_table', 'ods_szdn_province_border_vehicle_weight_newstructure', 7, '省界称重'),
  ('archive_source_table', 'ods_cxzt_fwqclls', 8, '服务区流水'),
  ('archive_kafka_topic', 'device-raw-data', 1, '默认原始数据 topic')
ON CONFLICT DO NOTHING;
