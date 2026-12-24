-- ============================================================================
-- opt2 迁移落地 003：8 张 ODS/Outbox 表的 SQL 变换（按 old_key 关联 opt2_id_alloc 取雪花 big_id）
-- 输入：legacy jl_data01 原表 + dim_* + opt2_code_map + opt2_id_alloc（Python 预生成雪花 ID）
-- 输出：*_opt2 影子表；未映射/丢弃项写入 opt2_unmapped。
-- 说明：weight / trail 含 JSON→bytea 与轨迹 codec v2，由 004_transform_weight_trail.py 处理。
-- ============================================================================
SET search_path TO jl_data01;

-- ---------- 1. 门架抓拍 ----------
INSERT INTO ods_rt_szdn_snapshot_flow_addcode_opt2 (
  big_id, snapshottime, receivedtime, loadtime, lon, lat, device_ip, siteid,
  gantry_id, road_id, section_id, toll_id, org_id, laneid,
  plate_color, plate_type, plate_confidence, car_brand, car_color, car_type,
  direction, gradelevel, datasource, cameratype, plate, datauuid)
SELECT a.new_big_id,
       s.snapshottime, s.receivedtime, s.loadtime,
       CASE WHEN s.lon IS NOT NULL THEN round(s.lon * 1000000)::integer END,
       CASE WHEN s.lat IS NOT NULL THEN round(s.lat * 1000000)::integer END,
       opt2_ip2int(s.deviceip),
       s.siteid::smallint,
       g.gantry_id, r.road_id, sec.section_id, t.toll_id, o.org_id,
       s.laneid,
       s.platecolorcode,
       s.platetypecode,
       s.plateconfidence,
       cm.code,
       s.carcolorcode,
       s.cartypecode,
       s.direction,
       s.gradelevel,
       dsrc.code,
       ct.code,
       left(s.platenumber, 16),
       CASE WHEN s.datauuid ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
            THEN s.datauuid::uuid END
FROM ods_rt_szdn_snapshot_flow_addcode s
JOIN opt2_id_alloc a ON a.table_name = 'ods_rt_szdn_snapshot_flow_addcode' AND a.old_key = s.big_id
LEFT JOIN dim_gantry g ON g.gantry_code = s.gantrycode
LEFT JOIN dim_road r ON r.road_code = s.roadcode
LEFT JOIN dim_section sec ON sec.section_code = s.sectioncode
LEFT JOIN dim_toll t ON t.toll_code = s.tollcode
LEFT JOIN dim_org o ON o.org_code = s.orgcode
LEFT JOIN opt2_code_map cm ON cm.domain = 'car_brand' AND cm.raw_value = s.carbrand
LEFT JOIN opt2_code_map dsrc ON dsrc.domain = 'datasource' AND dsrc.raw_value = s.datasource
LEFT JOIN opt2_code_map ct ON ct.domain = 'cameratype' AND ct.raw_value = s.cameratype;

-- ---------- 2. 省界抓拍 ----------
INSERT INTO ods_rt_szdn_snapshot_flow_provcapture_addcode_opt2 (
  big_id, headcapturetime, sidecapturetime, tailcapturetime, uploadtime, loadtime,
  lon, lat, device_ip, siteid, gantry_id, plate_color, tail_plate_color, speed,
  car_model_code, car_class, axle_count, car_weight, car_length, car_height,
  wheel_base, wheel_count, head_lane, tail_lane, side_lane, head_direction,
  side_direction, datasource, result_type, cover, env_state, avg_authority,
  first_authority, grade_level, plate, tail_plate, guid, datauuid)
SELECT a.new_big_id,
       s.headcapturetime, s.sidecapturetime, s.tailcapturetime, s.uploadtime, s.loadtime,
       g.lon, g.lat,
       opt2_ip2int(s.deviceip),
       s.siteid,
       g.gantry_id,
       s.platecolorcode,
       s.tailplatecolorcode,
       CASE WHEN btrim(s.speed) ~ '^[0-9]+$' THEN btrim(s.speed)::smallint END,
       s.carmodelscode,
       NULL::smallint,
       s.axlecount,
       s.carweight,
       s.carlength,
       s.carhight,
       s.wheelbase,
       s.wheelcount,
       s.headlanecode,
       s.taillanecode,
       s.sidelanecode,
       s.headdrivingdirectioncode,
       s.sidedrivingdirectioncode,
       dsrc.code,
       rt.code,
       cv.code,
       ev.code,
       s.averageauthoritative,
       s.firstauthoritative,
       s.gradelevel,
       left(s.platenumber, 16),
       left(s.tailplatenumber, 16),
       CASE WHEN substr(s.guid, position('_' in s.guid) + 1) ~* '^[0-9a-f]{32}$'
            THEN (substr(h.h, 1, 8) || '-' || substr(h.h, 9, 4) || '-' || substr(h.h, 13, 4)
                  || '-' || substr(h.h, 17, 4) || '-' || substr(h.h, 21, 12))::uuid END,
       CASE WHEN s.datauuid ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
            THEN s.datauuid::uuid END
FROM ods_rt_szdn_snapshot_flow_provcapture_addcode s
JOIN opt2_id_alloc a ON a.table_name = 'ods_rt_szdn_snapshot_flow_provcapture_addcode' AND a.old_key = s.big_id::text
CROSS JOIN LATERAL (SELECT substr(s.guid, position('_' in s.guid) + 1) AS h) h
LEFT JOIN LATERAL (
  SELECT dg.gantry_id, dg.lon, dg.lat
  FROM dim_gantry dg
  WHERE dg.gantry_code = s.gantryid
     OR (dg.device_ip IS NOT NULL AND dg.device_ip = opt2_ip2int(s.deviceip))
  ORDER BY (dg.gantry_code = s.gantryid) DESC, dg.gantry_id
  LIMIT 1
) g ON true
LEFT JOIN opt2_code_map dsrc ON dsrc.domain = 'datasource' AND dsrc.raw_value = s.datasource
LEFT JOIN opt2_code_map rt ON rt.domain = 'result_type' AND rt.raw_value = s.resulttype
LEFT JOIN opt2_code_map cv ON cv.domain = 'cover' AND cv.raw_value = s.cover
LEFT JOIN opt2_code_map ev ON ev.domain = 'env_state' AND ev.raw_value = s.envstate;

-- ---------- 3. 收费站抓拍 ----------
INSERT INTO ods_rt_szdn_snapshot_flow_stationcapture_addcode_opt2 (
  big_id, snapshottime, receivedtime, loadtime, toll_id, org_id, device_ip, siteid,
  laneid, plate_color, plate_type, plate_confidence, car_brand, car_color, car_type,
  cardirection, maindirection, datasource, cameratype, gradelevel, plate, datauuid)
SELECT a.new_big_id,
       s.snapshottime, s.receivedtime, s.loadtime,
       t.toll_id,
       o.org_id,
       opt2_ip2int(s.deviceip),
       s.siteid::smallint,
       s.laneid,
       s.platecolorcode,
       s.platetypecode,
       s.plateconfidence,
       cm.code,
       s.carcolorcode,
       s.cartypecode,
       s.cardirectioncode,
       CASE WHEN btrim(s.maindirection) ~ '^[0-9]+$' THEN btrim(s.maindirection)::smallint END,
       dsrc.code,
       ct.code,
       s.gradelevel,
       left(s.platenumber, 16),
       CASE WHEN s.datauuid ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
            THEN s.datauuid::uuid END
FROM ods_rt_szdn_snapshot_flow_stationcapture_addcode s
JOIN opt2_id_alloc a ON a.table_name = 'ods_rt_szdn_snapshot_flow_stationcapture_addcode' AND a.old_key = s.big_id::text
LEFT JOIN dim_toll t ON t.toll_code = s.tollcode
LEFT JOIN dim_org o ON o.org_code = lpad(s.orgcode::text, 9, '0')
LEFT JOIN opt2_code_map cm ON cm.domain = 'car_brand' AND cm.raw_value = s.carbrand
LEFT JOIN opt2_code_map dsrc ON dsrc.domain = 'datasource' AND dsrc.raw_value = s.datasource
LEFT JOIN opt2_code_map ct ON ct.domain = 'cameratype' AND ct.raw_value = s.cameratype;

-- ---------- 4. 收费流水 ----------
INSERT INTO ods_lwzxsfsj_fee_records_01_opt2 (
  big_id, transtime, entime, receivetime, lastgantrytime, load_time,
  gantry_id, gantry_type, gantry_order_num, entry_station_id, entry_lane_id,
  plate_color, media_type, trade_type, trans_type, service_type, axle_count,
  total_weight, obu_id, fee, pay_fee, discount_fee, fee_mileage,
  path_fit_flag, match_status, deal_status, pass_state, obu_pass_state,
  trade_result, obu_trade_result, rate_fit_count, rate_version, grade_level, plate)
SELECT a.new_big_id,
       s.transtime, s.entime, s.receivetime, s.lastgantrytime, s.load_time,
       g.gantry_id,
       CASE WHEN btrim(s.gantrytype) ~ '^[0-9]+$' THEN btrim(s.gantrytype)::smallint END,
       s.gantryordernum,
       t.toll_id,
       CASE WHEN btrim(s.entolllaneid) ~ '^[0-9]+$' THEN btrim(s.entolllaneid)::smallint END,
       CASE WHEN split_part(s.vehicleplate, '_', 2) ~ '^[0-9]+$'
            THEN split_part(s.vehicleplate, '_', 2)::smallint END,
       CASE WHEN btrim(s.mediatype) ~ '^[0-9]+$' THEN btrim(s.mediatype)::smallint END,
       CASE WHEN btrim(s.tradetype) ~ '^-?[0-9]+$' THEN btrim(s.tradetype)::smallint END,
       CASE WHEN btrim(s.transtype) ~ '^[0-9]+$' THEN btrim(s.transtype)::smallint END,
       CASE WHEN btrim(s.servicetype) ~ '^[0-9]+$' THEN btrim(s.servicetype)::smallint END,
       s.axlecount::smallint,
       round(s.totalweight * 100)::integer,
       obu.obu_id,
       round(s.fee * 100)::integer,
       round(s.payfee * 100)::integer,
       round(s.discountfee * 100)::integer,
       round(s.feemileage * 100)::integer,
       CASE WHEN btrim(s.pathfitflag) ~ '^-?[0-9]+$' THEN btrim(s.pathfitflag)::smallint END,
       CASE WHEN btrim(s.matchstatus) ~ '^-?[0-9]+$' THEN btrim(s.matchstatus)::smallint END,
       CASE WHEN btrim(s.dealstatus) ~ '^-?[0-9]+$' THEN btrim(s.dealstatus)::smallint END,
       CASE WHEN btrim(s.passstate) ~ '^-?[0-9]+$' THEN btrim(s.passstate)::smallint END,
       CASE WHEN btrim(s.obupassstate) ~ '^-?[0-9]+$' THEN btrim(s.obupassstate)::smallint END,
       CASE WHEN btrim(s.traderesult) ~ '^-?[0-9]+$' THEN btrim(s.traderesult)::smallint END,
       CASE WHEN btrim(s.obutraderesult) ~ '^-?[0-9]+$' THEN btrim(s.obutraderesult)::smallint END,
       s.ratefitcount::smallint,
       rv.code,
       s.grade_level::smallint,
       left(split_part(s.vehicleplate, '_', 1), 16)
FROM ods_lwzxsfsj_fee_records_01 s
JOIN opt2_id_alloc a ON a.table_name = 'ods_lwzxsfsj_fee_records_01' AND a.old_key = s.big_id
LEFT JOIN dim_gantry g ON g.gantry_code = s.gantryid
LEFT JOIN dim_toll t ON t.toll_code = s.entollstationhex
LEFT JOIN dim_obu obu ON obu.obu_sn = s.obusn
LEFT JOIN opt2_code_map rv ON rv.domain = 'fee_rate_version' AND rv.raw_value = s.rateversion;

-- ---------- 5. 入口站流水 ----------
INSERT INTO ods_lwzxsfsj_fee_station_enter_01_opt2 (
  big_id, entime, receivetime, load_time, entry_station_id, entry_lane_id,
  vehicle_class, vehicle_type, axle_count, en_weight, trans_fee, media_type,
  lane_type, trans_type, oper_id, shift, grade_level, terminal_no, terminal_trans_no, plate)
SELECT a.new_big_id,
       s.entime, s.receivetime, s.load_time,
       t.toll_id,
       (substring(btrim(s.entolllaneid) from '([0-9]{2})$'))::smallint,
       CASE WHEN btrim(s.vehicleclass) ~ '^[0-9]+$' THEN btrim(s.vehicleclass)::smallint END,
       CASE WHEN btrim(s.vehicletype) ~ '^[0-9]+$' THEN btrim(s.vehicletype)::smallint END,
       s.enaxlecount::smallint,
       round(s.enweight)::integer,
       round(s.transfee * 100)::integer,
       CASE WHEN btrim(s.mediatype) ~ '^[0-9]+$' THEN btrim(s.mediatype)::smallint END,
       CASE WHEN btrim(s.lanetype) ~ '^[0-9]+$' THEN btrim(s.lanetype)::smallint END,
       CASE WHEN btrim(s.transtype) ~ '^[0-9]+$' THEN btrim(s.transtype)::smallint END,
       CASE WHEN btrim(s.operid) ~ '^[0-9]+$' THEN btrim(s.operid)::integer END,
       CASE WHEN btrim(s.shift) ~ '^[0-9]+$' THEN btrim(s.shift)::smallint END,
       CASE WHEN btrim(s.grade_level) ~ '^[0-9]+$' THEN btrim(s.grade_level)::smallint END,
       opt2_hex2bigint(s.terminalno),
       opt2_hex2bigint(s.terminaltransno),
       left(split_part(coalesce(s.identifyvehicleid, s.vehicleid), '_', 1), 16)
FROM ods_lwzxsfsj_fee_station_enter_01 s
JOIN opt2_id_alloc a ON a.table_name = 'ods_lwzxsfsj_fee_station_enter_01' AND a.old_key = s.big_id::text
LEFT JOIN dim_toll t ON t.toll_code = s.entollstationid;

-- ---------- 6. 出口站流水 ----------
INSERT INTO ods_lwzxsfsj_fee_station_exit_01_opt2 (
  big_id, entime, extime, receivetime, load_time, entry_station_id, entry_lane_id,
  exit_station_id, exit_lane_id, vehicle_class, vehicle_type, axle_count,
  en_weight, ex_weight, fee, pay_fee, trans_fee, discount_fee, fee_mileage, fee_rate,
  media_type, lane_type, trans_type, trans_pay_type, oper_id, shift, grade_level,
  province_count, prov_trans_count, terminal_no, terminal_trans_no, plate)
SELECT a.new_big_id,
       s.entime, s.extime, s.receivetime, s.load_time,
       te.toll_id,
       (substring(btrim(s.entolllaneid) from '([0-9]{2})$'))::smallint,
       tx.toll_id,
       (substring(btrim(s.extolllaneid) from '([0-9]{2})$'))::smallint,
       s.exvehicleclass,
       s.exvehicletype,
       s.axlecount,
       s.enweight,
       s.exweight,
       s.fee,
       s.payfee,
       s.transfee,
       s.discountfee,
       s.feemileage,
       round(s.feerate * 10000)::integer,
       CASE WHEN btrim(s.mediatype) ~ '^[0-9]+$' THEN btrim(s.mediatype)::smallint END,
       CASE WHEN btrim(s.lanetype) ~ '^[0-9]+$' THEN btrim(s.lanetype)::smallint END,
       CASE WHEN btrim(s.transtype) ~ '^[0-9]+$' THEN btrim(s.transtype)::smallint END,
       CASE WHEN btrim(s.transpaytype) ~ '^[0-9]+$' THEN btrim(s.transpaytype)::smallint END,
       CASE WHEN btrim(s.operid) ~ '^[0-9]+$' THEN btrim(s.operid)::integer END,
       CASE WHEN btrim(s.shift) ~ '^[0-9]+$' THEN btrim(s.shift)::smallint END,
       CASE WHEN btrim(s.grade_level) ~ '^[0-9]+$' THEN btrim(s.grade_level)::smallint END,
       s.provincecount,
       s.provtranscount,
       opt2_hex2bigint(s.terminalno),
       opt2_hex2bigint(s.terminaltransno),
       left(split_part(coalesce(s.exvehicleid, s.envehicleid), '_', 1), 16)
FROM ods_lwzxsfsj_fee_station_exit_01 s
JOIN opt2_id_alloc a ON a.table_name = 'ods_lwzxsfsj_fee_station_exit_01' AND a.old_key = s.big_id
LEFT JOIN dim_toll te ON te.toll_code = s.entollstationid
LEFT JOIN dim_toll tx ON tx.toll_code = s.extollstationid;

-- ---------- 7. 服务区流水（legacy 仅 big_id/datauuid 非空；datauuid 用 md5 确定性生成 UUID） ----------
INSERT INTO ods_cxzt_fwqclls_opt2 (
  big_id, crosstime, load_time, vehicle_brand, roll_vehicle_type, direction,
  plate_type, danger_mark, axle_count, device_id, ip_address, service_id,
  vehicle_type, grade_level, plate, datauuid)
SELECT a.new_big_id,
       s.crosstime,
       CASE WHEN s.load_time ~ '^\d{4}-\d{2}-\d{2}' THEN s.load_time::timestamp END,
       NULL::smallint, NULL::smallint, NULL::smallint, NULL::smallint, NULL::smallint,
       NULL::smallint, NULL::smallint, NULL::integer, NULL::smallint,
       NULL::smallint, NULL::smallint, NULL::varchar(16),
       md5('cxzt:' || s.datauuid)::uuid
FROM ods_cxzt_fwqclls s
JOIN opt2_id_alloc a ON a.table_name = 'ods_cxzt_fwqclls' AND a.old_key = s.big_id::text;

-- ---------- 8. ES 同步 Outbox ----------
INSERT INTO search_sync_outbox_opt2 (
  id, event_time, created_at, sent_at, table_name, op, schema_version, status,
  retry_count, event_id, pk, last_error, payload)
SELECT a.new_big_id,
       s.event_time, s.created_at, s.sent_at,
       tn.code, opm.code, s.schema_version::smallint, st.code,
       s.retry_count::smallint,
       CASE WHEN s.event_id ~* '^[0-9a-f]{32}$'
            THEN (substr(s.event_id, 1, 8) || '-' || substr(s.event_id, 9, 4) || '-'
                  || substr(s.event_id, 13, 4) || '-' || substr(s.event_id, 17, 4) || '-'
                  || substr(s.event_id, 21, 12))::uuid END,
       left(s.pk, 40),
       left(s.last_error, 200),
       s.payload
FROM search_sync_outbox s
JOIN opt2_id_alloc a ON a.table_name = 'search_sync_outbox' AND a.old_key = s.id::text
LEFT JOIN opt2_code_map tn ON tn.domain = 'outbox_table' AND tn.raw_value = s.table_name
LEFT JOIN opt2_code_map opm ON opm.domain = 'outbox_op' AND opm.raw_value = s.op
LEFT JOIN opt2_code_map st ON st.domain = 'outbox_status' AND st.raw_value = s.status;

-- ---------- 9. 未映射/丢弃项登记（可追溯） ----------
INSERT INTO opt2_unmapped (table_name, column_name, raw_value, row_count, resolution)
SELECT 'ods_lwzxsfsj_fee_records_01', 'gantryid', s.gantryid, count(*), 'dim_gantry 未收录→gantry_id 置 NULL'
FROM ods_lwzxsfsj_fee_records_01 s
LEFT JOIN dim_gantry g ON g.gantry_code = s.gantryid
WHERE s.gantryid IS NOT NULL AND g.gantry_id IS NULL
GROUP BY s.gantryid;

INSERT INTO opt2_unmapped (table_name, column_name, raw_value, row_count, resolution)
SELECT 'ods_rt_szdn_snapshot_flow_provcapture_addcode', 'gantryid', s.gantryid, count(*), 'gantryid 非标准码且 deviceip 未匹配→gantry_id 置 NULL'
FROM ods_rt_szdn_snapshot_flow_provcapture_addcode s
LEFT JOIN LATERAL (
  SELECT dg.gantry_id FROM dim_gantry dg
  WHERE dg.gantry_code = s.gantryid
     OR (dg.device_ip IS NOT NULL AND dg.device_ip = opt2_ip2int(s.deviceip))
  LIMIT 1
) g ON true
WHERE g.gantry_id IS NULL
GROUP BY s.gantryid;

INSERT INTO opt2_unmapped (table_name, column_name, raw_value, row_count, resolution)
SELECT 'ods_lwzxsfsj_fee_station_enter_01', 'entollstationid', s.entollstationid, count(*), 'dim_toll 未匹配→entry_station_id 置 NULL'
FROM ods_lwzxsfsj_fee_station_enter_01 s
LEFT JOIN dim_toll t ON t.toll_code = s.entollstationid
WHERE t.toll_id IS NULL GROUP BY s.entollstationid;

INSERT INTO opt2_unmapped (table_name, column_name, raw_value, row_count, resolution)
SELECT 'ods_lwzxsfsj_fee_station_exit_01', 'entollstationid', s.entollstationid, count(*), 'dim_toll 未匹配（含 -1 占位）→entry_station_id 置 NULL'
FROM ods_lwzxsfsj_fee_station_exit_01 s
LEFT JOIN dim_toll t ON t.toll_code = s.entollstationid
WHERE t.toll_id IS NULL GROUP BY s.entollstationid;
