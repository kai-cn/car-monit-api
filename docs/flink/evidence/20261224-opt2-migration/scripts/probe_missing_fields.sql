\pset pager off
SET search_path TO jl_data01;
SELECT 'addcode.deviceid_vs_ip_pairs' k, count(*)::text v FROM (SELECT DISTINCT deviceid, deviceip FROM ods_rt_szdn_snapshot_flow_addcode_legacy) x
UNION ALL SELECT 'addcode.deviceid_distinct', count(DISTINCT deviceid)::text FROM ods_rt_szdn_snapshot_flow_addcode_legacy
UNION ALL SELECT 'fee.cid_nn', count(cid)::text FROM ods_lwzxsfsj_fee_records_01_legacy
UNION ALL SELECT 'fee.cid_distinct', count(DISTINCT cid)::text FROM ods_lwzxsfsj_fee_records_01_legacy
UNION ALL SELECT 'fee.vehicletype_nn', count(vehicletype)::text FROM ods_lwzxsfsj_fee_records_01_legacy
UNION ALL SELECT 'fee.vehicleclass_nn', count(vehicleclass)::text FROM ods_lwzxsfsj_fee_records_01_legacy
UNION ALL SELECT 'fee.transfee_nn', count(transfee)::text FROM ods_lwzxsfsj_fee_records_01_legacy
UNION ALL SELECT 'fee.terminalno_nn', count(terminalno)::text FROM ods_lwzxsfsj_fee_records_01_legacy
UNION ALL SELECT 'fee.terminaltransno_nn', count(terminaltransno)::text FROM ods_lwzxsfsj_fee_records_01_legacy
UNION ALL SELECT 'fee.enlanetype_nn', count(enlanetype)::text FROM ods_lwzxsfsj_fee_records_01_legacy
UNION ALL SELECT 'prov.specialvehicle_distinct', count(DISTINCT specialvehicle)::text FROM ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy
UNION ALL SELECT 'prov.scenetype_nn', count(sidescenetypecode)::text FROM ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy
UNION ALL SELECT 'station.deviceid_distinct', count(DISTINCT deviceid)::text FROM ods_rt_szdn_snapshot_flow_stationcapture_addcode_legacy
UNION ALL SELECT 'exit.splitprovince_nn', count(splitprovince)::text FROM ods_lwzxsfsj_fee_station_exit_01_legacy
UNION ALL SELECT 'exit.splitprovince_distinct', count(DISTINCT splitprovince)::text FROM ods_lwzxsfsj_fee_station_exit_01_legacy
UNION ALL SELECT 'exit.splitprovince_sample_len', length(min(splitprovince))::text FROM ods_lwzxsfsj_fee_station_exit_01_legacy
UNION ALL SELECT 'exit.obuid_match_dim_obu', count(*)::text FROM (SELECT DISTINCT obuid FROM ods_lwzxsfsj_fee_station_exit_01_legacy WHERE obuid IS NOT NULL) x JOIN dim_obu d ON d.obu_sn = x.obuid
UNION ALL SELECT 'exit.enaxlecount_nn', count(enaxlecount)::text FROM ods_lwzxsfsj_fee_station_exit_01_legacy
UNION ALL SELECT 'cxzt.axles_nn', count(axles)::text FROM ods_cxzt_fwqclls_legacy
ORDER BY 1;
SELECT 'prov.specialvehicle' k, specialvehicle::text v, count(*) FROM ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy GROUP BY 2;
SELECT 'exit.splitprovince_samples' k, splitprovince FROM ods_lwzxsfsj_fee_station_exit_01_legacy WHERE splitprovince IS NOT NULL LIMIT 3;
