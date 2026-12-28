# 造数质量对照（seedcheck vs legacy 原表）

## ods_rt_szdn_snapshot_flow_addcode（seed 2000 行 / legacy 936 行）

| opt2 列 | 类型 | legacy 原列 | seed 非空率 | legacy 非空率 | 结论 |
|---|---|---|---|---|---|
| big_id | bigint | (派生) | 100.0% | 派生 | — |
| snapshottime | timestamp without time zone | snapshottime | 100.0% | 96.2% | 一致 |
| receivedtime | timestamp without time zone | receivedtime | 100.0% | 96.2% | 一致 |
| loadtime | timestamp without time zone | loadtime | 100.0% | 96.2% | 一致 |
| lon | integer | lon | 100.0% | 96.2% | 一致 |
| lat | integer | lat | 100.0% | 96.2% | 一致 |
| device_ip | integer | deviceip | 59.8% | 96.2% | 一致 |
| siteid | smallint | siteid | 100.0% | 96.2% | 一致 |
| gantry_id | smallint | (派生) | 100.0% | 派生 | — |
| road_id | smallint | (派生) | 100.0% | 派生 | — |
| section_id | smallint | (派生) | 100.0% | 派生 | — |
| toll_id | smallint | (派生) | 100.0% | 派生 | — |
| org_id | smallint | (派生) | 100.0% | 派生 | — |
| laneid | smallint | laneid | 100.0% | 96.2% | 一致 |
| plate_color | smallint | platecolorcode | 100.0% | 96.2% | 一致 |
| plate_type | smallint | platetypecode | 100.0% | 96.2% | 一致 |
| plate_confidence | smallint | plateconfidence | 100.0% | 96.2% | 一致 |
| car_brand | smallint | (派生) | 100.0% | 派生 | — |
| car_color | smallint | carcolorcode | 100.0% | 96.2% | 一致 |
| car_type | smallint | cartypecode | 100.0% | 96.2% | 一致 |
| direction | smallint | direction | 100.0% | 96.2% | 一致 |
| gradelevel | smallint | gradelevel | 100.0% | 96.2% | 一致 |
| datasource | smallint | (派生) | 100.0% | 派生 | — |
| cameratype | smallint | (派生) | 100.0% | 派生 | — |
| plate | character varying | platenumber | 100.0% | 96.2% | 一致 |
| datauuid | uuid | datauuid | 100.0% | 96.2% | 一致 |
| snap_picture_path | character varying | snappicturepath | 100.0% | 96.2% | 一致 |

## ods_rt_szdn_snapshot_flow_provcapture_addcode（seed 500 行 / legacy 356 行）

| opt2 列 | 类型 | legacy 原列 | seed 非空率 | legacy 非空率 | 结论 |
|---|---|---|---|---|---|
| big_id | bigint | (派生) | 100.0% | 派生 | — |
| headcapturetime | timestamp without time zone | headcapturetime | 100.0% | 100.0% | 一致 |
| sidecapturetime | timestamp without time zone | sidecapturetime | 100.0% | 100.0% | 一致 |
| tailcapturetime | timestamp without time zone | tailcapturetime | 100.0% | 100.0% | 一致 |
| uploadtime | timestamp without time zone | uploadtime | 100.0% | 100.0% | 一致 |
| loadtime | timestamp without time zone | loadtime | 100.0% | 100.0% | 一致 |
| lon | integer | (派生) | 100.0% | 派生 | — |
| lat | integer | (派生) | 100.0% | 派生 | — |
| device_ip | integer | deviceip | 59.4% | 100.0% | 一致 |
| siteid | smallint | siteid | 100.0% | 100.0% | 一致 |
| gantry_id | smallint | (派生) | 100.0% | 派生 | — |
| plate_color | smallint | platecolorcode | 100.0% | 100.0% | 一致 |
| tail_plate_color | smallint | tailplatecolorcode | 100.0% | 100.0% | 一致 |
| speed | smallint | speed | 100.0% | 0.8% | 一致 |
| car_model_code | smallint | carmodelscode | 100.0% | 100.0% | 一致 |
| car_class | smallint | (派生) | 0.0% | 派生 | — |
| axle_count | smallint | axlecount | 100.0% | 100.0% | 一致 |
| car_weight | smallint | carweight | 100.0% | 0.0% | seed 有值 legacy 全空（seed 更全） |
| car_length | smallint | carlength | 100.0% | 100.0% | 一致 |
| car_height | smallint | carhight | 100.0% | 99.2% | 一致 |
| wheel_base | smallint | wheelbase | 100.0% | 0.8% | 一致 |
| wheel_count | smallint | wheelcount | 100.0% | 0.8% | 一致 |
| head_lane | smallint | headlanecode | 100.0% | 0.8% | 一致 |
| tail_lane | smallint | taillanecode | 100.0% | 0.0% | seed 有值 legacy 全空（seed 更全） |
| side_lane | smallint | sidelanecode | 100.0% | 0.8% | 一致 |
| head_direction | smallint | headdrivingdirectioncode | 100.0% | 100.0% | 一致 |
| side_direction | smallint | sidedrivingdirectioncode | 100.0% | 100.0% | 一致 |
| datasource | smallint | (派生) | 100.0% | 派生 | — |
| result_type | smallint | (派生) | 100.0% | 派生 | — |
| cover | smallint | (派生) | 100.0% | 派生 | — |
| env_state | smallint | (派生) | 0.0% | 派生 | — |
| avg_authority | smallint | averageauthoritative | 100.0% | 100.0% | 一致 |
| first_authority | smallint | firstauthoritative | 100.0% | 100.0% | 一致 |
| grade_level | smallint | gradelevel | 100.0% | 100.0% | 一致 |
| plate | character varying | platenumber | 100.0% | 100.0% | 一致 |
| tail_plate | character varying | tailplatenumber | 100.0% | 0.0% | seed 有值 legacy 全空（seed 更全） |
| guid | uuid | guid | 100.0% | 100.0% | 一致 |
| datauuid | uuid | datauuid | 100.0% | 100.0% | 一致 |
| special_vehicle | smallint | specialvehicle | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| side_scene_type | smallint | sidescenetypecode | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| head_scene_type | smallint | headscenetypecode | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| head_image | character varying | headimage | 100.0% | 100.0% | 一致 |
| plate_image | character varying | plateimage | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| side_image | character varying | sideimage | 0.0% | 0.8% | **缺陷：legacy 有值 seed 全空** |

## ods_rt_szdn_snapshot_flow_provcapture_addcode_ext（seed 500 行 / legacy 356 行）

| opt2 列 | 类型 | legacy 原列 | seed 非空率 | legacy 非空率 | 结论 |
|---|---|---|---|---|---|
| big_id | bigint | (派生) | 100.0% | 派生 | — |
| extend_attribute | jsonb | extendattribute | 100.0% | 0.8% | 一致 |
| attached | jsonb | attached | 100.0% | 0.8% | 一致 |
| plate_image_width | smallint | plateimagewidth | 100.0% | 100.0% | 一致 |
| plate_image_height | smallint | plateimageheight | 100.0% | 100.0% | 一致 |
| head_image_width | smallint | headimagewidth | 100.0% | 100.0% | 一致 |
| head_image_height | smallint | headimageheight | 100.0% | 100.0% | 一致 |
| side_image_width | smallint | sideimagewidth | 100.0% | 100.0% | 一致 |
| side_image_height | smallint | sideimageheight | 100.0% | 100.0% | 一致 |

## ods_rt_szdn_snapshot_flow_stationcapture_addcode（seed 500 行 / legacy 851 行）

| opt2 列 | 类型 | legacy 原列 | seed 非空率 | legacy 非空率 | 结论 |
|---|---|---|---|---|---|
| big_id | bigint | (派生) | 100.0% | 派生 | — |
| snapshottime | timestamp without time zone | snapshottime | 100.0% | 100.0% | 一致 |
| receivedtime | timestamp without time zone | receivedtime | 100.0% | 100.0% | 一致 |
| loadtime | timestamp without time zone | loadtime | 100.0% | 100.0% | 一致 |
| toll_id | smallint | (派生) | 100.0% | 派生 | — |
| org_id | integer | (派生) | 100.0% | 派生 | — |
| device_ip | integer | deviceip | 96.2% | 100.0% | 一致 |
| siteid | smallint | siteid | 100.0% | 100.0% | 一致 |
| laneid | smallint | laneid | 100.0% | 100.0% | 一致 |
| plate_color | smallint | platecolorcode | 100.0% | 100.0% | 一致 |
| plate_type | smallint | platetypecode | 100.0% | 100.0% | 一致 |
| plate_confidence | smallint | plateconfidence | 100.0% | 100.0% | 一致 |
| car_brand | smallint | (派生) | 100.0% | 派生 | — |
| car_color | smallint | carcolorcode | 100.0% | 100.0% | 一致 |
| car_type | smallint | cartypecode | 100.0% | 100.0% | 一致 |
| cardirection | smallint | cardirectioncode | 100.0% | 100.0% | 一致 |
| maindirection | smallint | maindirection | 100.0% | 100.0% | 一致 |
| datasource | smallint | (派生) | 100.0% | 派生 | — |
| cameratype | smallint | (派生) | 100.0% | 派生 | — |
| gradelevel | smallint | gradelevel | 100.0% | 100.0% | 一致 |
| plate | character varying | platenumber | 100.0% | 100.0% | 一致 |
| datauuid | uuid | datauuid | 100.0% | 100.0% | 一致 |
| snap_picture_path | character varying | snappicturepath | 100.0% | 100.0% | 一致 |

## ods_lwzxsfsj_fee_records_01（seed 2000 行 / legacy 1016 行）

| opt2 列 | 类型 | legacy 原列 | seed 非空率 | legacy 非空率 | 结论 |
|---|---|---|---|---|---|
| big_id | bigint | (派生) | 100.0% | 派生 | — |
| transtime | timestamp without time zone | transtime | 100.0% | 100.0% | 一致 |
| entime | timestamp without time zone | entime | 100.0% | 97.9% | 一致 |
| receivetime | timestamp without time zone | receivetime | 100.0% | 100.0% | 一致 |
| lastgantrytime | timestamp without time zone | lastgantrytime | 100.0% | 78.9% | 一致 |
| load_time | timestamp without time zone | load_time | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| gantry_id | smallint | (派生) | 100.0% | 派生 | — |
| gantry_type | smallint | gantrytype | 100.0% | 100.0% | 一致 |
| gantry_order_num | integer | gantryordernum | 100.0% | 100.0% | 一致 |
| entry_station_id | smallint | (派生) | 100.0% | 派生 | — |
| entry_lane_id | smallint | entolllaneid | 0.0% | 96.2% | **缺陷：legacy 有值 seed 全空** |
| plate_color | smallint | vehicleplate | 100.0% | 100.0% | 一致 |
| media_type | smallint | mediatype | 100.0% | 100.0% | 一致 |
| trade_type | smallint | tradetype | 100.0% | 100.0% | 一致 |
| trans_type | smallint | transtype | 100.0% | 100.0% | 一致 |
| service_type | smallint | servicetype | 100.0% | 100.0% | 一致 |
| axle_count | smallint | axlecount | 100.0% | 100.0% | 一致 |
| total_weight | integer | totalweight | 100.0% | 100.0% | 一致 |
| obu_id | integer | (派生) | 0.0% | 派生 | — |
| fee | integer | fee | 100.0% | 100.0% | 一致 |
| pay_fee | integer | payfee | 100.0% | 100.0% | 一致 |
| discount_fee | integer | discountfee | 100.0% | 100.0% | 一致 |
| fee_mileage | integer | feemileage | 100.0% | 100.0% | 一致 |
| path_fit_flag | smallint | pathfitflag | 100.0% | 100.0% | 一致 |
| match_status | smallint | matchstatus | 100.0% | 100.0% | 一致 |
| deal_status | smallint | dealstatus | 100.0% | 100.0% | 一致 |
| pass_state | smallint | passstate | 100.0% | 100.0% | 一致 |
| obu_pass_state | smallint | obupassstate | 100.0% | 72.0% | 一致 |
| trade_result | smallint | traderesult | 100.0% | 100.0% | 一致 |
| obu_trade_result | smallint | obutraderesult | 100.0% | 72.0% | 一致 |
| rate_fit_count | smallint | ratefitcount | 100.0% | 100.0% | 一致 |
| rate_version | smallint | (派生) | 0.0% | 派生 | — |
| grade_level | smallint | grade_level | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| plate | character varying | vehicleplate | 100.0% | 100.0% | 一致 |
| vehicle_class | smallint | vehicleclass | 100.0% | 100.0% | 一致 |
| vehicle_type | smallint | vehicletype | 100.0% | 100.0% | 一致 |
| trans_fee | integer | transfee | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| terminal_no | bigint | terminalno | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| terminal_trans_no | bigint | terminaltransno | 0.0% | 72.0% | **缺陷：legacy 有值 seed 全空** |
| entry_lane_type | smallint | enlanetype | 0.0% | 95.1% | **缺陷：legacy 有值 seed 全空** |
| cid | character varying | cid | 0.0% | 80.3% | **缺陷：legacy 有值 seed 全空** |

## ods_lwzxsfsj_fee_records_01_ext（seed 2000 行 / legacy 1016 行）

| opt2 列 | 类型 | legacy 原列 | seed 非空率 | legacy 非空率 | 结论 |
|---|---|---|---|---|---|
| big_id | bigint | (派生) | 100.0% | 派生 | — |
| algorithm_identifier | smallint | algorithmidentifier | 100.0% | 100.0% | 一致 |
| antenna_id | smallint | antennaid | 100.0% | 100.0% | 一致 |
| balance_after | bigint | balanceafter | 100.0% | 72.0% | 一致 |
| balance_before | bigint | balancebefore | 100.0% | 72.0% | 一致 |
| card_fee_sum_after | bigint | cardfeesumafter | 100.0% | 72.0% | 一致 |
| card_fee_sum_before | bigint | cardfeesumbefore | 100.0% | 72.0% | 一致 |
| computer_order | smallint | computerorder | 100.0% | 100.0% | 一致 |
| consume_time | integer | consumetime | 100.0% | 100.0% | 一致 |
| cpu_card_id | character varying | cpucardid | 100.0% | 72.0% | 一致 |
| cpu_card_type | smallint | cpucardtype | 100.0% | 72.0% | 一致 |
| cpu_end_date | character varying | cpuenddate | 100.0% | 72.0% | 一致 |
| cpu_issue_id | character varying | cpuissueid | 100.0% | 72.0% | 一致 |
| cpu_net_id | character varying | cpunetid | 100.0% | 72.0% | 一致 |
| cpu_start_date | character varying | cpustartdate | 100.0% | 72.0% | 一致 |
| cpu_version | character varying | cpuversion | 100.0% | 72.0% | 一致 |
| discount_fee_group | character varying | discountfeegroup | 100.0% | 73.1% | 一致 |
| fee_calc_result | smallint | feecalcresult | 100.0% | 100.0% | 一致 |
| fee_calc_special | smallint | feecalcspecial | 100.0% | 100.0% | 一致 |
| fee_calc_specials | smallint | feecalcspecials | 100.0% | 73.1% | 一致 |
| fee_group | character varying | feegroup | 100.0% | 73.1% | 一致 |
| fee_info1 | character varying | feeinfo1 | 100.0% | 73.1% | 一致 |
| fee_info2 | character varying | feeinfo2 | 100.0% | 73.1% | 一致 |
| fee_info3 | character varying | feeinfo3 | 100.0% | 73.1% | 一致 |
| fee_prov_begin_hex | character varying | feeprovbeginhex | 100.0% | 100.0% | 一致 |
| fee_spare1 | character varying | feespare1 | 100.0% | 100.0% | 一致 |
| fee_spare2 | character varying | feespare2 | 100.0% | 100.0% | 一致 |
| gantry_hex_opposite | character varying | gantryhexopposite | 100.0% | 99.9% | 一致 |
| key_version | character varying | keyversion | 100.0% | 100.0% | 一致 |
| last_gantry_hex | character varying | lastgantryhex | 100.0% | 48.7% | 一致 |
| nocard_times_after | smallint | nocardtimesafter | 100.0% | 72.0% | 一致 |
| nocard_times_before | smallint | nocardtimesbefore | 100.0% | 72.0% | 一致 |
| obu_electrical | smallint | obuelectrical | 100.0% | 100.0% | 一致 |
| obu_end_date | character varying | obuenddate | 100.0% | 100.0% | 一致 |
| obu_fee_sum_after | integer | obufeesumafter | 100.0% | 43.6% | 一致 |
| obu_fee_sum_before | integer | obufeesumbefore | 100.0% | 72.0% | 一致 |
| obu_info_type_read | smallint | obuinfotyperead | 100.0% | 72.0% | 一致 |
| obu_info_type_write | smallint | obuinfotypewrite | 100.0% | 100.0% | 一致 |
| obu_issue_id | character varying | obuissueid | 100.0% | 100.0% | 一致 |
| obu_last_gantry_hex | character varying | obulastgantryhex | 100.0% | 70.3% | 一致 |
| obu_mileage_after | integer | obumileageafter | 100.0% | 100.0% | 一致 |
| obu_mileage_before | integer | obumileagebefore | 100.0% | 100.0% | 一致 |
| obu_pay_fee_sum_after | integer | obupayfeesumafter | 100.0% | 72.0% | 一致 |
| obu_pay_fee_sum_before | integer | obupayfeesumbefore | 100.0% | 72.0% | 一致 |
| obu_prov_fee_sum_after | integer | obuprovfeesumafter | 100.0% | 72.0% | 一致 |
| obu_prov_fee_sum_before | integer | obuprovfeesumbefore | 100.0% | 72.0% | 一致 |
| obu_prov_pay_fee_sum_after | integer | obuprovpayfeesumafter | 100.0% | 72.0% | 一致 |
| obu_prov_pay_fee_sum_before | integer | obuprovpayfeesumbefore | 100.0% | 72.0% | 一致 |
| obu_prov_trade_succ_num_after | integer | obuprovtradesuccnumafter | 100.0% | 100.0% | 一致 |
| obu_prov_trade_succ_num_before | integer | obuprovtradesuccnumbefore | 100.0% | 100.0% | 一致 |
| obu_sign | smallint | obusign | 100.0% | 72.0% | 一致 |
| obu_start_date | character varying | obustartdate | 100.0% | 100.0% | 一致 |
| obu_state | character varying | obustate | 100.0% | 100.0% | 一致 |
| obu_total_trade_succ_num_after | integer | obutotaltradesuccnumafter | 100.0% | 72.0% | 一致 |
| obu_total_trade_succ_num_before | integer | obutotaltradesuccnumbefore | 100.0% | 72.0% | 一致 |
| obu_version | character varying | obuversion | 100.0% | 100.0% | 一致 |
| pay_fee_group | character varying | payfeegroup | 100.0% | 73.1% | 一致 |
| prov_min_fee | integer | provminfee | 100.0% | 0.5% | 一致 |
| province_num_after | smallint | provincenumafter | 100.0% | 100.0% | 一致 |
| province_num_before | smallint | provincenumbefore | 100.0% | 100.0% | 一致 |
| rate_compute | smallint | ratecompute | 100.0% | 100.0% | 一致 |
| read_ciphertext_verify | smallint | readciphertextverify | 100.0% | 72.0% | 一致 |
| tac | character varying | tac | 100.0% | 72.0% | 一致 |
| toll_interval_id | text | tollintervalid | 100.0% | 100.0% | 一致 |
| toll_interval_sign | character varying | tollintervalsign | 100.0% | 100.0% | 一致 |
| trade_read_ciphertext | character varying | tradereadciphertext | 100.0% | 71.9% | 一致 |
| trade_write_ciphertext | character varying | tradewriteciphertext | 100.0% | 71.9% | 一致 |
| trans_no | character varying | transno | 100.0% | 72.0% | 一致 |
| vehicle_height | integer | vehiclehight | 100.0% | 100.0% | 一致 |
| vehicle_length | integer | vehiclelength | 100.0% | 100.0% | 一致 |
| vehicle_seat | character varying | vehicleseat | 100.0% | 72.0% | 一致 |
| vehicle_sign | character varying | vehiclesign | 100.0% | 100.0% | 一致 |
| vehicle_user_type | smallint | vehicleusertype | 100.0% | 72.0% | 一致 |
| vehicle_width | integer | vehiclewidth | 100.0% | 100.0% | 一致 |
| verify_code | character varying | verifycode | 100.0% | 100.0% | 一致 |

## ods_lwzxsfsj_fee_station_enter_01（seed 500 行 / legacy 317 行）

| opt2 列 | 类型 | legacy 原列 | seed 非空率 | legacy 非空率 | 结论 |
|---|---|---|---|---|---|
| big_id | bigint | (派生) | 100.0% | 派生 | — |
| entime | timestamp without time zone | entime | 100.0% | 100.0% | 一致 |
| receivetime | timestamp without time zone | receivetime | 100.0% | 100.0% | 一致 |
| load_time | timestamp without time zone | load_time | 100.0% | 100.0% | 一致 |
| entry_station_id | smallint | (派生) | 100.0% | 派生 | — |
| entry_lane_id | smallint | entolllaneid | 100.0% | 100.0% | 一致 |
| vehicle_class | smallint | vehicleclass | 100.0% | 100.0% | 一致 |
| vehicle_type | smallint | vehicletype | 100.0% | 100.0% | 一致 |
| axle_count | smallint | enaxlecount | 100.0% | 100.0% | 一致 |
| en_weight | integer | enweight | 100.0% | 100.0% | 一致 |
| trans_fee | integer | transfee | 100.0% | 100.0% | 一致 |
| media_type | smallint | mediatype | 100.0% | 100.0% | 一致 |
| lane_type | smallint | lanetype | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| trans_type | smallint | transtype | 100.0% | 100.0% | 一致 |
| oper_id | integer | operid | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| shift | smallint | shift | 100.0% | 100.0% | 一致 |
| grade_level | smallint | grade_level | 100.0% | 100.0% | 一致 |
| terminal_no | bigint | terminalno | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| terminal_trans_no | bigint | terminaltransno | 100.0% | 100.0% | 一致 |
| plate | character varying | identifyvehicleid | 100.0% | 97.2% | 一致 |

## ods_lwzxsfsj_fee_station_enter_01_ext（seed 500 行 / legacy 317 行）

| opt2 列 | 类型 | legacy 原列 | seed 非空率 | legacy 非空率 | 结论 |
|---|---|---|---|---|---|
| big_id | bigint | (派生) | 100.0% | 派生 | — |
| card_id | character varying | cardid | 0.0% | 98.7% | **缺陷：legacy 有值 seed 全空** |
| electrical_percentage | smallint | electricalpercentage | 0.0% | 99.7% | **缺陷：legacy 有值 seed 全空** |
| special_type | smallint | specialtype | 0.0% | 0.3% | **缺陷：legacy 有值 seed 全空** |
| tac | character varying | tac | 100.0% | 99.4% | 一致 |
| vcount | smallint | vcount | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| vehicle_sign | character varying | vehiclesign | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| vehicle_sign_id | character varying | vehiclesignid | 0.0% | 97.2% | **缺陷：legacy 有值 seed 全空** |

## ods_lwzxsfsj_fee_station_exit_01（seed 500 行 / legacy 270 行）

| opt2 列 | 类型 | legacy 原列 | seed 非空率 | legacy 非空率 | 结论 |
|---|---|---|---|---|---|
| big_id | bigint | (派生) | 100.0% | 派生 | — |
| entime | timestamp without time zone | entime | 100.0% | 100.0% | 一致 |
| extime | timestamp without time zone | extime | 100.0% | 100.0% | 一致 |
| receivetime | timestamp without time zone | receivetime | 100.0% | 100.0% | 一致 |
| load_time | timestamp without time zone | load_time | 100.0% | 100.0% | 一致 |
| entry_station_id | smallint | (派生) | 100.0% | 派生 | — |
| entry_lane_id | smallint | entolllaneid | 100.0% | 100.0% | 一致 |
| exit_station_id | smallint | (派生) | 100.0% | 派生 | — |
| exit_lane_id | smallint | extolllaneid | 100.0% | 100.0% | 一致 |
| vehicle_class | smallint | exvehicleclass | 100.0% | 100.0% | 一致 |
| vehicle_type | smallint | exvehicletype | 100.0% | 100.0% | 一致 |
| axle_count | smallint | axlecount | 100.0% | 100.0% | 一致 |
| en_weight | integer | enweight | 100.0% | 25.9% | 一致 |
| ex_weight | integer | exweight | 100.0% | 100.0% | 一致 |
| fee | integer | fee | 100.0% | 100.0% | 一致 |
| pay_fee | integer | payfee | 100.0% | 100.0% | 一致 |
| trans_fee | integer | transfee | 100.0% | 100.0% | 一致 |
| discount_fee | integer | discountfee | 100.0% | 100.0% | 一致 |
| fee_mileage | integer | feemileage | 100.0% | 100.0% | 一致 |
| fee_rate | integer | feerate | 100.0% | 100.0% | 一致 |
| media_type | smallint | mediatype | 100.0% | 100.0% | 一致 |
| lane_type | smallint | lanetype | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| trans_type | smallint | transtype | 100.0% | 100.0% | 一致 |
| trans_pay_type | smallint | transpaytype | 100.0% | 100.0% | 一致 |
| oper_id | integer | operid | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| shift | smallint | shift | 100.0% | 100.0% | 一致 |
| grade_level | smallint | grade_level | 100.0% | 100.0% | 一致 |
| province_count | smallint | provincecount | 100.0% | 100.0% | 一致 |
| prov_trans_count | smallint | provtranscount | 100.0% | 100.0% | 一致 |
| terminal_no | bigint | terminalno | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| terminal_trans_no | bigint | terminaltransno | 100.0% | 100.0% | 一致 |
| plate | character varying | exvehicleid | 100.0% | 100.0% | 一致 |
| en_axle_count | smallint | enaxlecount | 100.0% | 25.9% | 一致 |
| obu_id | integer | (派生) | 0.0% | 派生 | — |

## ods_lwzxsfsj_fee_station_exit_01_ext（seed 500 行 / legacy 270 行）

| opt2 列 | 类型 | legacy 原列 | seed 非空率 | legacy 非空率 | 结论 |
|---|---|---|---|---|---|
| big_id | bigint | (派生) | 100.0% | 派生 | — |
| actual_fee_class | smallint | actualfeeclass | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| electrical_percentage | smallint | electricalpercentage | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| en_vehicle_class | smallint | envehicleclass | 100.0% | 100.0% | 一致 |
| fee_board_play | smallint | feeboardplay | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| identification | smallint | identification | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| media_no | character varying | mediano | 0.0% | 99.6% | **缺陷：legacy 有值 seed 全空** |
| no_card_count | smallint | nocardcount | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| obu_sign | smallint | obusign | 0.0% | 15.6% | **缺陷：legacy 有值 seed 全空** |
| obu_total_amount | integer | obutotalamount | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| obu_total_discount_amount | integer | obutotaldiscountamount | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| pay_card_id | character varying | paycardid | 0.0% | 15.2% | **缺陷：legacy 有值 seed 全空** |
| pay_type | smallint | paytype | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| prov_fee | integer | provfee | 0.0% | 25.9% | **缺陷：legacy 有值 seed 全空** |
| short_fee | integer | shortfee | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| short_fee_mileage | integer | shortfeemileage | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| spc_rate_version | character varying | spcrateversion | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| special_type | smallint | specialtype | 0.0% | 0.7% | **缺陷：legacy 有值 seed 全空** |
| split_province | jsonb | splitprovince | 100.0% | 99.6% | 一致 |
| tac | character varying | tac | 100.0% | 99.6% | 一致 |
| vehicle_sign | character varying | vehiclesign | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| vehicle_sign_id | character varying | vehiclesignid | 0.0% | 98.9% | **缺陷：legacy 有值 seed 全空** |

## ods_cxzt_fwqclls（seed 100 行 / legacy 3 行）

| opt2 列 | 类型 | legacy 原列 | seed 非空率 | legacy 非空率 | 结论 |
|---|---|---|---|---|---|
| big_id | bigint | (派生) | 100.0% | 派生 | — |
| crosstime | timestamp without time zone | crosstime | 100.0% | 0.0% | seed 有值 legacy 全空（seed 更全） |
| load_time | timestamp without time zone | load_time | 100.0% | 0.0% | seed 有值 legacy 全空（seed 更全） |
| vehicle_brand | smallint | (派生) | 0.0% | 派生 | — |
| roll_vehicle_type | smallint | (派生) | 0.0% | 派生 | — |
| direction | smallint | (派生) | 0.0% | 派生 | — |
| plate_type | smallint | (派生) | 0.0% | 派生 | — |
| danger_mark | smallint | (派生) | 0.0% | 派生 | — |
| axle_count | smallint | (派生) | 0.0% | 派生 | — |
| device_id | smallint | (派生) | 0.0% | 派生 | — |
| ip_address | integer | (派生) | 0.0% | 派生 | — |
| service_id | smallint | (派生) | 0.0% | 派生 | — |
| vehicle_type | smallint | (派生) | 0.0% | 派生 | — |
| grade_level | smallint | (派生) | 100.0% | 派生 | — |
| plate | character varying | (派生) | 100.0% | 派生 | — |
| datauuid | uuid | datauuid | 100.0% | 100.0% | 一致 |

## ods_szdn_province_border_vehicle_weight_newstructure（seed 300 行 / legacy 300 行）

| opt2 列 | 类型 | legacy 原列 | seed 非空率 | legacy 非空率 | 结论 |
|---|---|---|---|---|---|
| datauuid | uuid | datauuid | 100.0% | 100.0% | 一致 |
| check_time | timestamp without time zone | checkTime | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| load_time | timestamp without time zone | load_time | 100.0% | 100.0% | 一致 |
| site_id | smallint | siteId | 100.0% | 100.0% | 一致 |
| location_id | integer | location | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| lane_no | smallint | driveNo | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| plate_color | smallint | plateColorCode | 100.0% | 100.0% | 一致 |
| plate_type | smallint | plateTypeCode | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| vehicle_color | smallint | vehicleColorCode | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| vehicle_type | smallint | vehicleTypeCode | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| vehicle_speed | smallint | vehicleSpeed | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| is_overweight | boolean | isOverweight | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| axle_num | smallint | axleNum | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| over_weight | integer | overWeight | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| vehicle_weight | integer | vehicleWeight | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| limit_weight | integer | limitWeight | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| axle_model | smallint | axleModel | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| load_rate | smallint | loadRate | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| grade_level | smallint | grade_level | 100.0% | 100.0% | 一致 |
| data_source | smallint | dataSource | 100.0% | 100.0% | 一致 |
| data_type | smallint | dataType | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| plate | character varying | plateNo | 100.0% | 100.0% | 一致 |
| axle_weights_bin | bytea | axleArray | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |
| weighing_images | jsonb | weighingImagesArry | 0.0% | 100.0% | **缺陷：legacy 有值 seed 全空** |

## zdata_trail_fitting（seed 500 行 / legacy 682 行）

| opt2 列 | 类型 | legacy 原列 | seed 非空率 | legacy 非空率 | 结论 |
|---|---|---|---|---|---|
| cid | bytea | cid | 100.0% | 100.0% | 一致 |
| extime | timestamp without time zone | extime | 100.0% | 100.0% | 一致 |
| entime | timestamp without time zone | entime | 100.0% | 100.0% | 一致 |
| en_axle_count | smallint | enaxlecount | 100.0% | 100.0% | 一致 |
| en_vehicle_class | smallint | envehicleclass | 100.0% | 100.0% | 一致 |
| ex_vehicle_class | smallint | exvehicleclass | 100.0% | 100.0% | 一致 |
| en_vehicle_type | smallint | envehicletype | 100.0% | 100.0% | 一致 |
| ex_vehicle_type | smallint | exvehicletype | 100.0% | 100.0% | 一致 |
| en_weight | integer | enweight | 100.0% | 100.0% | 一致 |
| ex_weight | integer | exweight | 100.0% | 100.0% | 一致 |
| trail_type | smallint | trailtype | 100.0% | 100.0% | 一致 |
