\pset pager off
SET search_path TO jl_data01;
SELECT 'fee.cpu_start_date_bad' k, count(*)::text v FROM ods_lwzxsfsj_fee_records_01_legacy WHERE cpustartdate IS NOT NULL AND cpustartdate !~ '^(19|20)\d{2}(0[1-9]|1[0-2])(0[1-9]|[12]\d|3[01])$'
UNION ALL SELECT 'fee.cpu_end_date_bad', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE cpuenddate IS NOT NULL AND cpuenddate !~ '^(19|20)\d{2}(0[1-9]|1[0-2])(0[1-9]|[12]\d|3[01])$'
UNION ALL SELECT 'fee.obu_start_date_bad', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE obustartdate IS NOT NULL AND obustartdate !~ '^(19|20)\d{2}(0[1-9]|1[0-2])(0[1-9]|[12]\d|3[01])$'
UNION ALL SELECT 'fee.obu_end_date_bad', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE obuenddate IS NOT NULL AND obuenddate !~ '^(19|20)\d{2}(0[1-9]|1[0-2])(0[1-9]|[12]\d|3[01])$'
UNION ALL SELECT 'fee.enlanetype_bad_hex', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE enlanetype IS NOT NULL AND enlanetype !~ '^[0-9A-Fa-f]{1,2}$'
UNION ALL SELECT 'fee.vehicleclass_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE vehicleclass IS NOT NULL AND vehicleclass !~ '^-?\d+$'
UNION ALL SELECT 'fee.vehicletype_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE vehicletype IS NOT NULL AND vehicletype !~ '^-?\d+$'
UNION ALL SELECT 'fee.feecalcspecial_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE feecalcspecial IS NOT NULL AND feecalcspecial !~ '^-?\d+$'
UNION ALL SELECT 'fee.feecalcspecials_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE feecalcspecials IS NOT NULL AND feecalcspecials !~ '^-?\d+$'
UNION ALL SELECT 'fee.readciphertextverify_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE readciphertextverify IS NOT NULL AND readciphertextverify !~ '^-?\d+$'
UNION ALL SELECT 'fee.obuinfotyperead_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE obuinfotyperead IS NOT NULL AND obuinfotyperead !~ '^-?\d+$'
UNION ALL SELECT 'fee.obuinfotypewrite_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE obuinfotypewrite IS NOT NULL AND obuinfotypewrite !~ '^-?\d+$'
UNION ALL SELECT 'fee.algorithmidentifier_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE algorithmidentifier IS NOT NULL AND algorithmidentifier !~ '^-?\d+$'
UNION ALL SELECT 'fee.antennaid_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE antennaid IS NOT NULL AND antennaid !~ '^-?\d+$'
UNION ALL SELECT 'fee.computerorder_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE computerorder IS NOT NULL AND computerorder !~ '^-?\d+$'
UNION ALL SELECT 'fee.cpucardtype_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE cpucardtype IS NOT NULL AND cpucardtype !~ '^-?\d+$'
UNION ALL SELECT 'fee.feecalcresult_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE feecalcresult IS NOT NULL AND feecalcresult !~ '^-?\d+$'
UNION ALL SELECT 'fee.ratecompute_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE ratecompute IS NOT NULL AND ratecompute !~ '^-?\d+$'
UNION ALL SELECT 'fee.obusign_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE obusign IS NOT NULL AND obusign !~ '^-?\d+$'
UNION ALL SELECT 'prov.extendattribute_bad_json', count(*)::text FROM ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy WHERE extendattribute IS NOT NULL AND extendattribute !~ '^\s*[\{\[]'
UNION ALL SELECT 'prov.attached_bad_json', count(*)::text FROM ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy WHERE attached IS NOT NULL AND attached !~ '^\s*[\{\[]'
UNION ALL SELECT 'weight.weighingImages_bad_json', count(*)::text FROM ods_szdn_province_border_vehicle_weight_newstructure_legacy WHERE "weighingImagesArry" IS NOT NULL AND "weighingImagesArry" !~ '^\s*\['
UNION ALL SELECT 'exit.splitprovince_bad_json', count(*)::text FROM ods_lwzxsfsj_fee_station_exit_01_legacy WHERE splitprovince IS NOT NULL AND splitprovince !~ '^\s*\['
UNION ALL SELECT 'exit.specialtype_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_station_exit_01_legacy WHERE specialtype IS NOT NULL AND specialtype !~ '^-?\d+$'
UNION ALL SELECT 'enter.specialtype_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_station_enter_01_legacy WHERE specialtype IS NOT NULL AND specialtype !~ '^-?\d+$'
UNION ALL SELECT 'exit.actualfeeclass_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_station_exit_01_legacy WHERE actualfeeclass IS NOT NULL AND actualfeeclass !~ '^-?\d+$'
UNION ALL SELECT 'exit.paytype_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_station_exit_01_legacy WHERE paytype IS NOT NULL AND paytype !~ '^-?\d+$'
UNION ALL SELECT 'exit.feeboardplay_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_station_exit_01_legacy WHERE feeboardplay IS NOT NULL AND feeboardplay !~ '^-?\d+$'
UNION ALL SELECT 'exit.identification_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_station_exit_01_legacy WHERE identification IS NOT NULL AND identification !~ '^-?\d+$'
UNION ALL SELECT 'exit.obusign_bad_int', count(*)::text FROM ods_lwzxsfsj_fee_station_exit_01_legacy WHERE obusign IS NOT NULL AND obusign !~ '^-?\d+$'
UNION ALL SELECT 'fee.cid_format_bad', count(*)::text FROM ods_lwzxsfsj_fee_records_01_legacy WHERE cid IS NOT NULL AND cid !~ '^[0-9a-fA-F]{32}$'
ORDER BY 1;
SELECT 'prov.extendattribute_jsonb_ok' k, count(*)::text v FROM (SELECT extendattribute::jsonb FROM ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy WHERE extendattribute IS NOT NULL) x
UNION ALL SELECT 'prov.attached_jsonb_ok', count(*)::text FROM (SELECT attached::jsonb FROM ods_rt_szdn_snapshot_flow_provcapture_addcode_legacy WHERE attached IS NOT NULL) x
UNION ALL SELECT 'weight.weighing_images_jsonb_ok', count(*)::text FROM (SELECT "weighingImagesArry"::jsonb FROM ods_szdn_province_border_vehicle_weight_newstructure_legacy WHERE "weighingImagesArry" IS NOT NULL) x
UNION ALL SELECT 'exit.splitprovince_jsonb_ok', count(*)::text FROM (SELECT splitprovince::jsonb FROM ods_lwzxsfsj_fee_station_exit_01_legacy WHERE splitprovince IS NOT NULL) x;
