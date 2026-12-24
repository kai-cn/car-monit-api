
### `ods_rt_szdn_snapshot_flow_addcode`

| 原字段 | 原分类 | 非空行数 | 重设计落点 | 目标位置/类型 |
|---|---|---:|---|---|
| `snappicturepath` | 精简省略 | 900 | 主表补列 | `ods_rt_szdn_snapshot_flow_addcode.snap_picture_path` |

### `ods_rt_szdn_snapshot_flow_provcapture_addcode`

| 原字段 | 原分类 | 非空行数 | 重设计落点 | 目标位置/类型 |
|---|---|---:|---|---|
| `extendattribute` | 精简省略 | 3 | 扩展表 | `ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.extend_attribute` |
| `specialvehicle` | 疑似遗漏 | 356 | 主表补列 | `ods_rt_szdn_snapshot_flow_provcapture_addcode.special_vehicle` |
| `plateimagewidth` | 精简省略 | 356 | 扩展表 | `ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.plate_image_width` |
| `attached` | 精简省略 | 3 | 扩展表 | `ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.attached` |
| `sideimagewidth` | 精简省略 | 356 | 扩展表 | `ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.side_image_width` |
| `plateimageheight` | 精简省略 | 356 | 扩展表 | `ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.plate_image_height` |
| `headimageheight` | 精简省略 | 356 | 扩展表 | `ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.head_image_height` |
| `sidescenetypecode` | 疑似遗漏 | 356 | 主表补列 | `ods_rt_szdn_snapshot_flow_provcapture_addcode.side_scene_type` |
| `sidescenetype` | 疑似遗漏 | 356 | 主表码+码表 | `ods_rt_szdn_snapshot_flow_provcapture_addcode -> side_scene_type smallint + opt2_code_map(domain=side_scene_type)` |
| `headscenetypecode` | 疑似遗漏 | 356 | 主表补列 | `ods_rt_szdn_snapshot_flow_provcapture_addcode.head_scene_type` |
| `headscenetype` | 疑似遗漏 | 356 | 主表码+码表 | `ods_rt_szdn_snapshot_flow_provcapture_addcode -> head_scene_type smallint + opt2_code_map(domain=head_scene_type)` |
| `sideimageheight` | 精简省略 | 356 | 扩展表 | `ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.side_image_height` |
| `plateimage` | 精简省略 | 356 | 主表补列 | `ods_rt_szdn_snapshot_flow_provcapture_addcode.plate_image` |
| `sideimage` | 精简省略 | 3 | 主表补列 | `ods_rt_szdn_snapshot_flow_provcapture_addcode.side_image` |
| `headimagewidth` | 精简省略 | 356 | 扩展表 | `ods_rt_szdn_snapshot_flow_provcapture_addcode_ext.head_image_width` |
| `headimage` | 精简省略 | 356 | 主表补列 | `ods_rt_szdn_snapshot_flow_provcapture_addcode.head_image` |

### `ods_rt_szdn_snapshot_flow_stationcapture_addcode`

| 原字段 | 原分类 | 非空行数 | 重设计落点 | 目标位置/类型 |
|---|---|---:|---|---|
| `snappicturepath` | 精简省略 | 851 | 主表补列 | `ods_rt_szdn_snapshot_flow_stationcapture_addcode.snap_picture_path` |

### `ods_lwzxsfsj_fee_records_01`

| 原字段 | 原分类 | 非空行数 | 重设计落点 | 目标位置/类型 |
|---|---|---:|---|---|
| `algorithmidentifier` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.algorithm_identifier` |
| `antennaid` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.antenna_id` |
| `balanceafter` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.balance_after` |
| `balancebefore` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.balance_before` |
| `cardfeesumafter` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.card_fee_sum_after` |
| `cardfeesumbefore` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.card_fee_sum_before` |
| `computerorder` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.computer_order` |
| `consumetime` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.consume_time` |
| `cpucardid` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.cpu_card_id` |
| `cpucardtype` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.cpu_card_type` |
| `cpuenddate` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.cpu_end_date` |
| `cpuissueid` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.cpu_issue_id` |
| `cpunetid` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.cpu_net_id` |
| `cpustartdate` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.cpu_start_date` |
| `cpuversion` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.cpu_version` |
| `discountfeegroup` | 精简省略 | 743 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.discount_fee_group` |
| `enlanetype` | 疑似遗漏 | 966 | 主表补列 | `ods_lwzxsfsj_fee_records_01.entry_lane_type` |
| `feecalcresult` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.fee_calc_result` |
| `feecalcspecial` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.fee_calc_special` |
| `feecalcspecials` | 精简省略 | 743 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.fee_calc_specials` |
| `feegroup` | 精简省略 | 743 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.fee_group` |
| `feeinfo1` | 精简省略 | 743 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.fee_info1` |
| `feeinfo2` | 精简省略 | 743 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.fee_info2` |
| `feeinfo3` | 精简省略 | 743 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.fee_info3` |
| `feeprovbeginhex` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.fee_prov_begin_hex` |
| `feespare1` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.fee_spare1` |
| `feespare2` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.fee_spare2` |
| `gantryhexopposite` | 精简省略 | 1015 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.gantry_hex_opposite` |
| `keyversion` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.key_version` |
| `lastgantryhex` | 精简省略 | 495 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.last_gantry_hex` |
| `nocardtimesafter` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.nocard_times_after` |
| `nocardtimesbefore` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.nocard_times_before` |
| `obuelectrical` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_electrical` |
| `obuenddate` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_end_date` |
| `obufeesumafter` | 精简省略 | 443 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_fee_sum_after` |
| `obufeesumbefore` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_fee_sum_before` |
| `obuinfotyperead` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_info_type_read` |
| `obuinfotypewrite` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_info_type_write` |
| `obuissueid` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_issue_id` |
| `obulastgantryhex` | 精简省略 | 714 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_last_gantry_hex` |
| `obumileageafter` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_mileage_after` |
| `obumileagebefore` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_mileage_before` |
| `obupayfeesumafter` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_pay_fee_sum_after` |
| `obupayfeesumbefore` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_pay_fee_sum_before` |
| `obuprovfeesumafter` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_prov_fee_sum_after` |
| `obuprovfeesumbefore` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_prov_fee_sum_before` |
| `obuprovpayfeesumafter` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_prov_pay_fee_sum_after` |
| `obuprovpayfeesumbefore` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_prov_pay_fee_sum_before` |
| `obuprovtradesuccnumafter` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_prov_trade_succ_num_after` |
| `obuprovtradesuccnumbefore` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_prov_trade_succ_num_before` |
| `obusign` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_sign` |
| `obustartdate` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_start_date` |
| `obustate` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_state` |
| `obutotaltradesuccnumafter` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_total_trade_succ_num_after` |
| `obutotaltradesuccnumbefore` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_total_trade_succ_num_before` |
| `obuversion` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.obu_version` |
| `payfeegroup` | 精简省略 | 743 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.pay_fee_group` |
| `provminfee` | 精简省略 | 5 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.prov_min_fee` |
| `provincenumafter` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.province_num_after` |
| `provincenumbefore` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.province_num_before` |
| `ratecompute` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.rate_compute` |
| `readciphertextverify` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.read_ciphertext_verify` |
| `tac` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.tac` |
| `terminalno` | 疑似遗漏 | 1016 | 主表补列 | `ods_lwzxsfsj_fee_records_01.terminal_no` |
| `terminaltransno` | 疑似遗漏 | 731 | 主表补列 | `ods_lwzxsfsj_fee_records_01.terminal_trans_no` |
| `tollintervalid` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.toll_interval_id` |
| `tollintervalsign` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.toll_interval_sign` |
| `tradereadciphertext` | 精简省略 | 730 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.trade_read_ciphertext` |
| `tradewriteciphertext` | 精简省略 | 730 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.trade_write_ciphertext` |
| `transfee` | 疑似遗漏 | 1016 | 主表补列 | `ods_lwzxsfsj_fee_records_01.trans_fee` |
| `transno` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.trans_no` |
| `vehicleclass` | 疑似遗漏 | 1016 | 主表补列 | `ods_lwzxsfsj_fee_records_01.vehicle_class` |
| `vehiclehight` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.vehicle_height` |
| `vehiclelength` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.vehicle_length` |
| `vehicleseat` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.vehicle_seat` |
| `vehiclesign` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.vehicle_sign` |
| `vehicletype` | 疑似遗漏 | 1016 | 主表补列 | `ods_lwzxsfsj_fee_records_01.vehicle_type` |
| `vehicleusertype` | 精简省略 | 731 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.vehicle_user_type` |
| `vehiclewidth` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.vehicle_width` |
| `verifycode` | 精简省略 | 1016 | 扩展表 | `ods_lwzxsfsj_fee_records_01_ext.verify_code` |
| `cid` | 疑似遗漏 | 816 | 主表补列 | `ods_lwzxsfsj_fee_records_01.cid` |

### `ods_lwzxsfsj_fee_station_enter_01`

| 原字段 | 原分类 | 非空行数 | 重设计落点 | 目标位置/类型 |
|---|---|---:|---|---|
| `cardid` | 精简省略 | 313 | 扩展表 | `ods_lwzxsfsj_fee_station_enter_01_ext.card_id` |
| `electricalpercentage` | 精简省略 | 316 | 扩展表 | `ods_lwzxsfsj_fee_station_enter_01_ext.electrical_percentage` |
| `specialtype` | 精简省略 | 1 | 扩展表 | `ods_lwzxsfsj_fee_station_enter_01_ext.special_type` |
| `tac` | 精简省略 | 315 | 扩展表 | `ods_lwzxsfsj_fee_station_enter_01_ext.tac` |
| `vcount` | 精简省略 | 317 | 扩展表 | `ods_lwzxsfsj_fee_station_enter_01_ext.vcount` |
| `vehiclesign` | 精简省略 | 317 | 扩展表 | `ods_lwzxsfsj_fee_station_enter_01_ext.vehicle_sign` |
| `vehiclesignid` | 精简省略 | 308 | 扩展表 | `ods_lwzxsfsj_fee_station_enter_01_ext.vehicle_sign_id` |

### `ods_lwzxsfsj_fee_station_exit_01`

| 原字段 | 原分类 | 非空行数 | 重设计落点 | 目标位置/类型 |
|---|---|---:|---|---|
| `actualfeeclass` | 精简省略 | 270 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.actual_fee_class` |
| `electricalpercentage` | 精简省略 | 270 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.electrical_percentage` |
| `enaxlecount` | 疑似遗漏 | 70 | 主表补列 | `ods_lwzxsfsj_fee_station_exit_01.en_axle_count` |
| `envehicleclass` | 精简省略 | 270 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.en_vehicle_class` |
| `feeboardplay` | 精简省略 | 270 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.fee_board_play` |
| `identification` | 精简省略 | 270 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.identification` |
| `mediano` | 精简省略 | 269 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.media_no` |
| `nocardcount` | 精简省略 | 270 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.no_card_count` |
| `obuid` | 疑似遗漏 | 40 | 主表补列 | `ods_lwzxsfsj_fee_station_exit_01.obu_id` |
| `obusign` | 精简省略 | 42 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.obu_sign` |
| `obutotalamount` | 精简省略 | 270 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.obu_total_amount` |
| `obutotaldiscountamount` | 精简省略 | 270 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.obu_total_discount_amount` |
| `paycardid` | 精简省略 | 41 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.pay_card_id` |
| `paytype` | 精简省略 | 270 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.pay_type` |
| `provfee` | 精简省略 | 70 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.prov_fee` |
| `shortfee` | 精简省略 | 270 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.short_fee` |
| `shortfeemileage` | 精简省略 | 270 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.short_fee_mileage` |
| `spcrateversion` | 精简省略 | 270 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.spc_rate_version` |
| `specialtype` | 精简省略 | 2 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.special_type` |
| `splitprovince` | 精简省略 | 269 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.split_province` |
| `tac` | 精简省略 | 269 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.tac` |
| `vehiclesign` | 精简省略 | 270 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.vehicle_sign` |
| `vehiclesignid` | 精简省略 | 267 | 扩展表 | `ods_lwzxsfsj_fee_station_exit_01_ext.vehicle_sign_id` |

### `ods_szdn_province_border_vehicle_weight_newstructure`

| 原字段 | 原分类 | 非空行数 | 重设计落点 | 目标位置/类型 |
|---|---|---:|---|---|
| `weighingImagesArry` | 精简省略 | 300 | 主表补列 | `ods_szdn_province_border_vehicle_weight_newstructure.weighing_images` |
