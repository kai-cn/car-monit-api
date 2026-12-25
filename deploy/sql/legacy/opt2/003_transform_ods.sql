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
  direction, gradelevel, datasource, cameratype, plate, datauuid, snap_picture_path)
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
            THEN s.datauuid::uuid END,
       left(s.snappicturepath, 512)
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
  first_authority, grade_level, plate, tail_plate, guid, datauuid,
  special_vehicle, side_scene_type, head_scene_type, head_image, plate_image, side_image)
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
            THEN s.datauuid::uuid END,
       s.specialvehicle,
       s.sidescenetypecode,
       s.headscenetypecode,
       left(s.headimage, 256),
       left(s.plateimage, 256),
       left(s.sideimage, 256)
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
  cardirection, maindirection, datasource, cameratype, gradelevel, plate, datauuid, snap_picture_path)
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
            THEN s.datauuid::uuid END,
       left(s.snappicturepath, 512)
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
  trade_result, obu_trade_result, rate_fit_count, rate_version, grade_level, plate,
  vehicle_class, vehicle_type, trans_fee, terminal_no, terminal_trans_no, entry_lane_type, cid)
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
       round(s.totalweight)::integer,
       obu.obu_id,
       round(s.fee)::integer, -- 金额单位：分（原值整数保留，不乘100）
       round(s.payfee)::integer,
       round(s.discountfee)::integer,
       round(s.feemileage)::integer,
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
       left(split_part(s.vehicleplate, '_', 1), 16),
       opt2_smallint(s.vehicleclass),
       opt2_smallint(s.vehicletype),
       round(s.transfee)::integer,
       opt2_hex2bigint(s.terminalno),
       opt2_hex2bigint(s.terminaltransno),
       CASE WHEN btrim(s.enlanetype) ~ '^[0-9A-Fa-f]{1,2}$'
            THEN ('x' || lpad(upper(btrim(s.enlanetype)), 2, '0'))::bit(8)::integer::smallint END,
       left(btrim(s.cid), 36)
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
       round(s.transfee)::integer,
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
  province_count, prov_trans_count, terminal_no, terminal_trans_no, plate,
  en_axle_count, obu_id)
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
       round(s.fee)::integer,          -- 金额单位：分（原值整数化，不 ×100/÷100）
       round(s.payfee)::integer,       -- 金额单位：分
       round(s.transfee)::integer,     -- 金额单位：分
       round(s.discountfee)::integer,  -- 金额单位：分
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
       left(split_part(coalesce(s.exvehicleid, s.envehicleid), '_', 1), 16),
       s.enaxlecount,
       obu.obu_id
FROM ods_lwzxsfsj_fee_station_exit_01 s
JOIN opt2_id_alloc a ON a.table_name = 'ods_lwzxsfsj_fee_station_exit_01' AND a.old_key = s.big_id
LEFT JOIN dim_toll te ON te.toll_code = s.entollstationid
LEFT JOIN dim_toll tx ON tx.toll_code = s.extollstationid
LEFT JOIN dim_obu obu ON obu.obu_sn = s.obuid;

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

INSERT INTO opt2_unmapped (table_name, column_name, raw_value, row_count, resolution)
SELECT 'ods_lwzxsfsj_fee_station_exit_01', 'obuid', s.obuid, count(*), 'dim_obu 未匹配→obu_id 置 NULL'
FROM ods_lwzxsfsj_fee_station_exit_01 s
LEFT JOIN dim_obu obu ON obu.obu_sn = s.obuid
WHERE s.obuid IS NOT NULL AND obu.obu_id IS NULL
GROUP BY s.obuid;

-- ---------- 10. 扩展明细表（1:1 关联主表 big_id；全空行不写） ----------

-- 10.1 省界抓拍扩展
INSERT INTO ods_rt_szdn_snapshot_flow_provcapture_addcode_ext_opt2 (
  big_id, extend_attribute, attached, plate_image_width, plate_image_height,
  head_image_width, head_image_height, side_image_width, side_image_height)
SELECT a.new_big_id,
       CASE WHEN s.extendattribute IS NOT NULL THEN s.extendattribute::jsonb END,
       CASE WHEN s.attached IS NOT NULL THEN s.attached::jsonb END,
       s.plateimagewidth, s.plateimageheight, s.headimagewidth, s.headimageheight,
       s.sideimagewidth, s.sideimageheight
FROM ods_rt_szdn_snapshot_flow_provcapture_addcode s
JOIN opt2_id_alloc a ON a.table_name = 'ods_rt_szdn_snapshot_flow_provcapture_addcode' AND a.old_key = s.big_id::text
WHERE s.extendattribute IS NOT NULL OR s.attached IS NOT NULL
   OR s.plateimagewidth IS NOT NULL OR s.plateimageheight IS NOT NULL
   OR s.headimagewidth IS NOT NULL OR s.headimageheight IS NOT NULL
   OR s.sideimagewidth IS NOT NULL OR s.sideimageheight IS NOT NULL;

-- 10.2 收费流水扩展（74 列）
INSERT INTO ods_lwzxsfsj_fee_records_01_ext_opt2 (
  big_id, algorithm_identifier, antenna_id, balance_after, balance_before,
  card_fee_sum_after, card_fee_sum_before, computer_order, consume_time,
  cpu_card_id, cpu_card_type, cpu_end_date, cpu_issue_id, cpu_net_id,
  cpu_start_date, cpu_version, discount_fee_group, fee_calc_result,
  fee_calc_special, fee_calc_specials, fee_group, fee_info1, fee_info2, fee_info3,
  fee_prov_begin_hex, fee_spare1, fee_spare2, gantry_hex_opposite, key_version,
  last_gantry_hex, nocard_times_after, nocard_times_before, obu_electrical,
  obu_end_date, obu_fee_sum_after, obu_fee_sum_before, obu_info_type_read,
  obu_info_type_write, obu_issue_id, obu_last_gantry_hex, obu_mileage_after,
  obu_mileage_before, obu_pay_fee_sum_after, obu_pay_fee_sum_before,
  obu_prov_fee_sum_after, obu_prov_fee_sum_before, obu_prov_pay_fee_sum_after,
  obu_prov_pay_fee_sum_before, obu_prov_trade_succ_num_after,
  obu_prov_trade_succ_num_before, obu_sign, obu_start_date, obu_state,
  obu_total_trade_succ_num_after, obu_total_trade_succ_num_before, obu_version,
  pay_fee_group, prov_min_fee, province_num_after, province_num_before,
  rate_compute, read_ciphertext_verify, tac, toll_interval_id,
  toll_interval_sign, trade_read_ciphertext, trade_write_ciphertext, trans_no,
  vehicle_height, vehicle_length, vehicle_seat, vehicle_sign, vehicle_user_type,
  vehicle_width, verify_code)
SELECT a.new_big_id,
       opt2_smallint(s.algorithmidentifier),
       opt2_smallint(s.antennaid),
       round(s.balanceafter)::bigint, round(s.balancebefore)::bigint,
       round(s.cardfeesumafter)::bigint, round(s.cardfeesumbefore)::bigint,
       opt2_smallint(s.computerorder),
       s.consumetime,
       left(s.cpucardid, 16), opt2_smallint(s.cpucardtype), left(s.cpuenddate, 12),
       left(s.cpuissueid, 16), left(s.cpunetid, 4), left(s.cpustartdate, 12),
       left(s.cpuversion, 2), left(s.discountfeegroup, 128),
       opt2_smallint(s.feecalcresult), opt2_smallint(s.feecalcspecial),
       opt2_smallint(s.feecalcspecials), left(s.feegroup, 160),
       left(s.feeinfo1, 384), left(s.feeinfo2, 192), left(s.feeinfo3, 160),
       left(s.feeprovbeginhex, 8), left(s.feespare1, 8), left(s.feespare2, 8),
       left(s.gantryhexopposite, 16), left(s.keyversion, 2), left(s.lastgantryhex, 8),
       opt2_smallint(s.nocardtimesafter::text), opt2_smallint(s.nocardtimesbefore::text),
       opt2_smallint(s.obuelectrical::text), left(s.obuenddate, 8),
       round(s.obufeesumafter)::integer, round(s.obufeesumbefore)::integer, opt2_smallint(s.obuinfotyperead),
       opt2_smallint(s.obuinfotypewrite), left(s.obuissueid, 16),
       left(s.obulastgantryhex, 8), round(s.obumileageafter)::integer, round(s.obumileagebefore)::integer,
       round(s.obupayfeesumafter)::integer, round(s.obupayfeesumbefore)::integer, round(s.obuprovfeesumafter)::integer,
       round(s.obuprovfeesumbefore)::integer, round(s.obuprovpayfeesumafter)::integer, round(s.obuprovpayfeesumbefore)::integer,
       s.obuprovtradesuccnumafter, s.obuprovtradesuccnumbefore,
       opt2_smallint(s.obusign), left(s.obustartdate, 8), left(s.obustate, 4),
       s.obutotaltradesuccnumafter, s.obutotaltradesuccnumbefore,
       left(s.obuversion, 2), left(s.payfeegroup, 160), round(s.provminfee)::integer,
       opt2_smallint(s.provincenumafter::text), opt2_smallint(s.provincenumbefore::text),
       opt2_smallint(s.ratecompute), opt2_smallint(s.readciphertextverify),
       left(s.tac, 8), s.tollintervalid, left(s.tollintervalsign, 64),
       left(s.tradereadciphertext, 16), left(s.tradewriteciphertext, 16),
       left(s.transno, 8), round(s.vehiclehight)::integer, round(s.vehiclelength)::integer, left(s.vehicleseat, 8),
       left(s.vehiclesign, 4), opt2_smallint(s.vehicleusertype), round(s.vehiclewidth)::integer,
       left(s.verifycode, 24)
FROM ods_lwzxsfsj_fee_records_01 s
JOIN opt2_id_alloc a ON a.table_name = 'ods_lwzxsfsj_fee_records_01' AND a.old_key = s.big_id
WHERE s.algorithmidentifier IS NOT NULL OR s.antennaid IS NOT NULL OR s.balanceafter IS NOT NULL
   OR s.balancebefore IS NOT NULL OR s.cardfeesumafter IS NOT NULL OR s.cardfeesumbefore IS NOT NULL
   OR s.computerorder IS NOT NULL OR s.consumetime IS NOT NULL OR s.cpucardid IS NOT NULL
   OR s.cpucardtype IS NOT NULL OR s.cpuenddate IS NOT NULL OR s.cpuissueid IS NOT NULL
   OR s.cpunetid IS NOT NULL OR s.cpustartdate IS NOT NULL OR s.cpuversion IS NOT NULL
   OR s.discountfeegroup IS NOT NULL OR s.feecalcresult IS NOT NULL OR s.feecalcspecial IS NOT NULL
   OR s.feecalcspecials IS NOT NULL OR s.feegroup IS NOT NULL OR s.feeinfo1 IS NOT NULL
   OR s.feeinfo2 IS NOT NULL OR s.feeinfo3 IS NOT NULL OR s.feeprovbeginhex IS NOT NULL
   OR s.feespare1 IS NOT NULL OR s.feespare2 IS NOT NULL OR s.gantryhexopposite IS NOT NULL
   OR s.keyversion IS NOT NULL OR s.lastgantryhex IS NOT NULL OR s.nocardtimesafter IS NOT NULL
   OR s.nocardtimesbefore IS NOT NULL OR s.obuelectrical IS NOT NULL OR s.obuenddate IS NOT NULL
   OR s.obufeesumafter IS NOT NULL OR s.obufeesumbefore IS NOT NULL OR s.obuinfotyperead IS NOT NULL
   OR s.obuinfotypewrite IS NOT NULL OR s.obuissueid IS NOT NULL OR s.obulastgantryhex IS NOT NULL
   OR s.obumileageafter IS NOT NULL OR s.obumileagebefore IS NOT NULL OR s.obupayfeesumafter IS NOT NULL
   OR s.obupayfeesumbefore IS NOT NULL OR s.obuprovfeesumafter IS NOT NULL OR s.obuprovfeesumbefore IS NOT NULL
   OR s.obuprovpayfeesumafter IS NOT NULL OR s.obuprovpayfeesumbefore IS NOT NULL
   OR s.obuprovtradesuccnumafter IS NOT NULL OR s.obuprovtradesuccnumbefore IS NOT NULL
   OR s.obusign IS NOT NULL OR s.obustartdate IS NOT NULL OR s.obustate IS NOT NULL
   OR s.obutotaltradesuccnumafter IS NOT NULL OR s.obutotaltradesuccnumbefore IS NOT NULL
   OR s.obuversion IS NOT NULL OR s.payfeegroup IS NOT NULL OR s.provminfee IS NOT NULL
   OR s.provincenumafter IS NOT NULL OR s.provincenumbefore IS NOT NULL OR s.ratecompute IS NOT NULL
   OR s.readciphertextverify IS NOT NULL OR s.tac IS NOT NULL OR s.tollintervalid IS NOT NULL
   OR s.tollintervalsign IS NOT NULL OR s.tradereadciphertext IS NOT NULL
   OR s.tradewriteciphertext IS NOT NULL OR s.transno IS NOT NULL OR s.vehiclehight IS NOT NULL
   OR s.vehiclelength IS NOT NULL OR s.vehicleseat IS NOT NULL OR s.vehiclesign IS NOT NULL
   OR s.vehicleusertype IS NOT NULL OR s.vehiclewidth IS NOT NULL OR s.verifycode IS NOT NULL;

-- 10.3 入口站流水扩展
INSERT INTO ods_lwzxsfsj_fee_station_enter_01_ext_opt2 (
  big_id, card_id, electrical_percentage, special_type, tac, vcount, vehicle_sign, vehicle_sign_id)
SELECT a.new_big_id,
       left(s.cardid, 20), opt2_smallint(s.electricalpercentage::text), opt2_smallint(s.specialtype),
       left(s.tac, 8), opt2_smallint(s.vcount::text), left(s.vehiclesign, 4), left(s.vehiclesignid, 37)
FROM ods_lwzxsfsj_fee_station_enter_01 s
JOIN opt2_id_alloc a ON a.table_name = 'ods_lwzxsfsj_fee_station_enter_01' AND a.old_key = s.big_id::text
WHERE s.cardid IS NOT NULL OR s.electricalpercentage IS NOT NULL OR s.specialtype IS NOT NULL
   OR s.tac IS NOT NULL OR s.vcount IS NOT NULL OR s.vehiclesign IS NOT NULL OR s.vehiclesignid IS NOT NULL;

-- 10.4 出口站流水扩展（21 列）
INSERT INTO ods_lwzxsfsj_fee_station_exit_01_ext_opt2 (
  big_id, actual_fee_class, electrical_percentage, en_vehicle_class, fee_board_play,
  identification, media_no, no_card_count, obu_sign, obu_total_amount,
  obu_total_discount_amount, pay_card_id, pay_type, prov_fee, short_fee,
  short_fee_mileage, spc_rate_version, special_type, split_province, tac,
  vehicle_sign, vehicle_sign_id)
SELECT a.new_big_id,
       opt2_smallint(s.actualfeeclass), s.electricalpercentage, s.envehicleclass,
       opt2_smallint(s.feeboardplay), opt2_smallint(s.identification), left(s.mediano, 16),
       s.nocardcount, opt2_smallint(s.obusign), s.obutotalamount, s.obutotaldiscountamount,
       left(s.paycardid, 16), opt2_smallint(s.paytype), s.provfee, s.shortfee,
       s.shortfeemileage, left(s.spcrateversion, 11), opt2_smallint(s.specialtype),
       CASE WHEN s.splitprovince IS NOT NULL THEN s.splitprovince::jsonb END,
       left(s.tac, 8), left(s.vehiclesign, 4), left(s.vehiclesignid, 37)
FROM ods_lwzxsfsj_fee_station_exit_01 s
JOIN opt2_id_alloc a ON a.table_name = 'ods_lwzxsfsj_fee_station_exit_01' AND a.old_key = s.big_id
WHERE s.actualfeeclass IS NOT NULL OR s.electricalpercentage IS NOT NULL OR s.envehicleclass IS NOT NULL
   OR s.feeboardplay IS NOT NULL OR s.identification IS NOT NULL OR s.mediano IS NOT NULL
   OR s.nocardcount IS NOT NULL OR s.obusign IS NOT NULL OR s.obutotalamount IS NOT NULL
   OR s.obutotaldiscountamount IS NOT NULL OR s.paycardid IS NOT NULL OR s.paytype IS NOT NULL
   OR s.provfee IS NOT NULL OR s.shortfee IS NOT NULL OR s.shortfeemileage IS NOT NULL
   OR s.spcrateversion IS NOT NULL OR s.specialtype IS NOT NULL OR s.splitprovince IS NOT NULL
   OR s.tac IS NOT NULL OR s.vehiclesign IS NOT NULL OR s.vehiclesignid IS NOT NULL;
