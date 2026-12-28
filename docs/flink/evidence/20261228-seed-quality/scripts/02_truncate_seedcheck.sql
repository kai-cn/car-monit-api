-- 造数前清空 jl_seedcheck 的 13 张目标表（不动 jl_data01 的 2 亿正式数据）
TRUNCATE TABLE
  jl_seedcheck.ods_rt_szdn_snapshot_flow_addcode,
  jl_seedcheck.ods_rt_szdn_snapshot_flow_provcapture_addcode,
  jl_seedcheck.ods_rt_szdn_snapshot_flow_provcapture_addcode_ext,
  jl_seedcheck.ods_rt_szdn_snapshot_flow_stationcapture_addcode,
  jl_seedcheck.ods_cxzt_fwqclls,
  jl_seedcheck.ods_szdn_province_border_vehicle_weight_newstructure,
  jl_seedcheck.ods_lwzxsfsj_fee_records_01,
  jl_seedcheck.ods_lwzxsfsj_fee_records_01_ext,
  jl_seedcheck.ods_lwzxsfsj_fee_station_enter_01,
  jl_seedcheck.ods_lwzxsfsj_fee_station_enter_01_ext,
  jl_seedcheck.ods_lwzxsfsj_fee_station_exit_01,
  jl_seedcheck.ods_lwzxsfsj_fee_station_exit_01_ext,
  jl_seedcheck.zdata_trail_fitting;
