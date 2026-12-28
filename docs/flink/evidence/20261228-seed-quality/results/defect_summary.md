# 造数缺陷清单（修复前 vs 修复后）

修复前共 60 个「legacy 有值、seed 全空」列；修复后全部恢复非空。

| 表 | 列 | legacy 非空率 | 修复前 | 修复后 | 根因 |
|---|---|---|---|---|---|
| ods_rt_szdn_snapshot_flow_provcapture_addcode | special_vehicle | 100.0% | 0.0% | 100.0% | EventFactory.addProvCapture 未产出 envstate/specialvehicle/head|sidescenetypecode/plateimage/sideimage，且 envstate 传 "白天" 不在 opt2_code_map(env_state) 中 |
| ods_rt_szdn_snapshot_flow_provcapture_addcode | side_scene_type | 100.0% | 0.0% | 100.0% | EventFactory.addProvCapture 未产出 envstate/specialvehicle/head|sidescenetypecode/plateimage/sideimage，且 envstate 传 "白天" 不在 opt2_code_map(env_state) 中 |
| ods_rt_szdn_snapshot_flow_provcapture_addcode | head_scene_type | 100.0% | 0.0% | 100.0% | EventFactory.addProvCapture 未产出 envstate/specialvehicle/head|sidescenetypecode/plateimage/sideimage，且 envstate 传 "白天" 不在 opt2_code_map(env_state) 中 |
| ods_rt_szdn_snapshot_flow_provcapture_addcode | plate_image | 100.0% | 0.0% | 100.0% | EventFactory.addProvCapture 未产出 envstate/specialvehicle/head|sidescenetypecode/plateimage/sideimage，且 envstate 传 "白天" 不在 opt2_code_map(env_state) 中 |
| ods_rt_szdn_snapshot_flow_provcapture_addcode | side_image | 0.8% | 0.0% | 0.8% | EventFactory.addProvCapture 未产出 envstate/specialvehicle/head|sidescenetypecode/plateimage/sideimage，且 envstate 传 "白天" 不在 opt2_code_map(env_state) 中 |
| ods_lwzxsfsj_fee_records_01 | load_time | 100.0% | 0.0% | 100.0% | EventFactory.addFeeRecord 缺 enlanetype/gradelevel/transfee/cid/loadtime；entolllaneid 带前缀 G 非数值；terminalno="T12345" 非 hex；rateversion="2025.1" 不在 fee_rate_version 码表；obusn 不在 dim_obu |
| ods_lwzxsfsj_fee_records_01 | entry_lane_id | 96.2% | 0.0% | 100.0% | EventFactory.addFeeRecord 缺 enlanetype/gradelevel/transfee/cid/loadtime；entolllaneid 带前缀 G 非数值；terminalno="T12345" 非 hex；rateversion="2025.1" 不在 fee_rate_version 码表；obusn 不在 dim_obu |
| ods_lwzxsfsj_fee_records_01 | grade_level | 100.0% | 0.0% | 100.0% | EventFactory.addFeeRecord 缺 enlanetype/gradelevel/transfee/cid/loadtime；entolllaneid 带前缀 G 非数值；terminalno="T12345" 非 hex；rateversion="2025.1" 不在 fee_rate_version 码表；obusn 不在 dim_obu |
| ods_lwzxsfsj_fee_records_01 | trans_fee | 100.0% | 0.0% | 100.0% | EventFactory.addFeeRecord 缺 enlanetype/gradelevel/transfee/cid/loadtime；entolllaneid 带前缀 G 非数值；terminalno="T12345" 非 hex；rateversion="2025.1" 不在 fee_rate_version 码表；obusn 不在 dim_obu |
| ods_lwzxsfsj_fee_records_01 | terminal_no | 100.0% | 0.0% | 100.0% | EventFactory.addFeeRecord 缺 enlanetype/gradelevel/transfee/cid/loadtime；entolllaneid 带前缀 G 非数值；terminalno="T12345" 非 hex；rateversion="2025.1" 不在 fee_rate_version 码表；obusn 不在 dim_obu |
| ods_lwzxsfsj_fee_records_01 | terminal_trans_no | 72.0% | 0.0% | 100.0% | EventFactory.addFeeRecord 缺 enlanetype/gradelevel/transfee/cid/loadtime；entolllaneid 带前缀 G 非数值；terminalno="T12345" 非 hex；rateversion="2025.1" 不在 fee_rate_version 码表；obusn 不在 dim_obu |
| ods_lwzxsfsj_fee_records_01 | entry_lane_type | 95.1% | 0.0% | 100.0% | EventFactory.addFeeRecord 缺 enlanetype/gradelevel/transfee/cid/loadtime；entolllaneid 带前缀 G 非数值；terminalno="T12345" 非 hex；rateversion="2025.1" 不在 fee_rate_version 码表；obusn 不在 dim_obu |
| ods_lwzxsfsj_fee_records_01 | cid | 80.3% | 0.0% | 100.0% | EventFactory.addFeeRecord 缺 enlanetype/gradelevel/transfee/cid/loadtime；entolllaneid 带前缀 G 非数值；terminalno="T12345" 非 hex；rateversion="2025.1" 不在 fee_rate_version 码表；obusn 不在 dim_obu |
| ods_lwzxsfsj_fee_station_enter_01 | lane_type | 100.0% | 0.0% | 100.0% | lanetype 传中文 "入口"、operid 传 "OP1234" 均无法数值化；terminalno 非 hex |
| ods_lwzxsfsj_fee_station_enter_01 | oper_id | 100.0% | 0.0% | 100.0% | lanetype 传中文 "入口"、operid 传 "OP1234" 均无法数值化；terminalno 非 hex |
| ods_lwzxsfsj_fee_station_enter_01 | terminal_no | 100.0% | 0.0% | 100.0% | lanetype 传中文 "入口"、operid 传 "OP1234" 均无法数值化；terminalno 非 hex |
| ods_lwzxsfsj_fee_station_enter_01_ext | card_id | 98.7% | 0.0% | 100.0% | BulkDataGenerator.write 用 row.ext.putAll 覆盖了 Opt2ExtFiller 已填的列（buildExt 对每列都 put，缺字段为 null） |
| ods_lwzxsfsj_fee_station_enter_01_ext | electrical_percentage | 99.7% | 0.0% | 100.0% | BulkDataGenerator.write 用 row.ext.putAll 覆盖了 Opt2ExtFiller 已填的列（buildExt 对每列都 put，缺字段为 null） |
| ods_lwzxsfsj_fee_station_enter_01_ext | special_type | 0.3% | 0.0% | 100.0% | BulkDataGenerator.write 用 row.ext.putAll 覆盖了 Opt2ExtFiller 已填的列（buildExt 对每列都 put，缺字段为 null） |
| ods_lwzxsfsj_fee_station_enter_01_ext | vcount | 100.0% | 0.0% | 100.0% | BulkDataGenerator.write 用 row.ext.putAll 覆盖了 Opt2ExtFiller 已填的列（buildExt 对每列都 put，缺字段为 null） |
| ods_lwzxsfsj_fee_station_enter_01_ext | vehicle_sign | 100.0% | 0.0% | 100.0% | BulkDataGenerator.write 用 row.ext.putAll 覆盖了 Opt2ExtFiller 已填的列（buildExt 对每列都 put，缺字段为 null） |
| ods_lwzxsfsj_fee_station_enter_01_ext | vehicle_sign_id | 97.2% | 0.0% | 100.0% | BulkDataGenerator.write 用 row.ext.putAll 覆盖了 Opt2ExtFiller 已填的列（buildExt 对每列都 put，缺字段为 null） |
| ods_lwzxsfsj_fee_station_exit_01 | lane_type | 100.0% | 0.0% | 100.0% | 同 enter：lanetype/operid/terminalno 取值格式不可数值化 |
| ods_lwzxsfsj_fee_station_exit_01 | oper_id | 100.0% | 0.0% | 100.0% | 同 enter：lanetype/operid/terminalno 取值格式不可数值化 |
| ods_lwzxsfsj_fee_station_exit_01 | terminal_no | 100.0% | 0.0% | 100.0% | 同 enter：lanetype/operid/terminalno 取值格式不可数值化 |
| ods_lwzxsfsj_fee_station_exit_01_ext | actual_fee_class | 100.0% | 0.0% | 100.0% | 同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn |
| ods_lwzxsfsj_fee_station_exit_01_ext | electrical_percentage | 100.0% | 0.0% | 100.0% | 同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn |
| ods_lwzxsfsj_fee_station_exit_01_ext | fee_board_play | 100.0% | 0.0% | 100.0% | 同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn |
| ods_lwzxsfsj_fee_station_exit_01_ext | identification | 100.0% | 0.0% | 100.0% | 同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn |
| ods_lwzxsfsj_fee_station_exit_01_ext | media_no | 99.6% | 0.0% | 100.0% | 同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn |
| ods_lwzxsfsj_fee_station_exit_01_ext | no_card_count | 100.0% | 0.0% | 100.0% | 同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn |
| ods_lwzxsfsj_fee_station_exit_01_ext | obu_sign | 15.6% | 0.0% | 100.0% | 同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn |
| ods_lwzxsfsj_fee_station_exit_01_ext | obu_total_amount | 100.0% | 0.0% | 100.0% | 同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn |
| ods_lwzxsfsj_fee_station_exit_01_ext | obu_total_discount_amount | 100.0% | 0.0% | 100.0% | 同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn |
| ods_lwzxsfsj_fee_station_exit_01_ext | pay_card_id | 15.2% | 0.0% | 100.0% | 同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn |
| ods_lwzxsfsj_fee_station_exit_01_ext | pay_type | 100.0% | 0.0% | 100.0% | 同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn |
| ods_lwzxsfsj_fee_station_exit_01_ext | prov_fee | 25.9% | 0.0% | 100.0% | 同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn |
| ods_lwzxsfsj_fee_station_exit_01_ext | short_fee | 100.0% | 0.0% | 100.0% | 同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn |
| ods_lwzxsfsj_fee_station_exit_01_ext | short_fee_mileage | 100.0% | 0.0% | 100.0% | 同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn |
| ods_lwzxsfsj_fee_station_exit_01_ext | spc_rate_version | 100.0% | 0.0% | 100.0% | 同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn |
| ods_lwzxsfsj_fee_station_exit_01_ext | special_type | 0.7% | 0.0% | 100.0% | 同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn |
| ods_lwzxsfsj_fee_station_exit_01_ext | vehicle_sign | 100.0% | 0.0% | 100.0% | 同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn |
| ods_lwzxsfsj_fee_station_exit_01_ext | vehicle_sign_id | 98.9% | 0.0% | 100.0% | 同 enter_ext：row.ext.putAll 覆盖 filler；且缺 obusn |
| ods_szdn_province_border_vehicle_weight_newstructure | check_time | 100.0% | 0.0% | 100.0% | DbRoadNetworkLoader.isBorder 判 boundary_gantry_type=="2"（字典只有 0/1）→ 省界门架 0 条；sparseEvent 按 TripPoint.kind 分派，BORDER_WEIGHING 拿到 kind=GANTRY 的点走到 addProvCapture，把省界抓拍报文写进称重表；location 用门架名回查 dim_location 失败 |
| ods_szdn_province_border_vehicle_weight_newstructure | location_id | 100.0% | 0.0% | 100.0% | DbRoadNetworkLoader.isBorder 判 boundary_gantry_type=="2"（字典只有 0/1）→ 省界门架 0 条；sparseEvent 按 TripPoint.kind 分派，BORDER_WEIGHING 拿到 kind=GANTRY 的点走到 addProvCapture，把省界抓拍报文写进称重表；location 用门架名回查 dim_location 失败 |
| ods_szdn_province_border_vehicle_weight_newstructure | lane_no | 100.0% | 0.0% | 100.0% | DbRoadNetworkLoader.isBorder 判 boundary_gantry_type=="2"（字典只有 0/1）→ 省界门架 0 条；sparseEvent 按 TripPoint.kind 分派，BORDER_WEIGHING 拿到 kind=GANTRY 的点走到 addProvCapture，把省界抓拍报文写进称重表；location 用门架名回查 dim_location 失败 |
| ods_szdn_province_border_vehicle_weight_newstructure | plate_type | 100.0% | 0.0% | 100.0% | DbRoadNetworkLoader.isBorder 判 boundary_gantry_type=="2"（字典只有 0/1）→ 省界门架 0 条；sparseEvent 按 TripPoint.kind 分派，BORDER_WEIGHING 拿到 kind=GANTRY 的点走到 addProvCapture，把省界抓拍报文写进称重表；location 用门架名回查 dim_location 失败 |
| ods_szdn_province_border_vehicle_weight_newstructure | vehicle_color | 100.0% | 0.0% | 100.0% | DbRoadNetworkLoader.isBorder 判 boundary_gantry_type=="2"（字典只有 0/1）→ 省界门架 0 条；sparseEvent 按 TripPoint.kind 分派，BORDER_WEIGHING 拿到 kind=GANTRY 的点走到 addProvCapture，把省界抓拍报文写进称重表；location 用门架名回查 dim_location 失败 |
| ods_szdn_province_border_vehicle_weight_newstructure | vehicle_type | 100.0% | 0.0% | 100.0% | DbRoadNetworkLoader.isBorder 判 boundary_gantry_type=="2"（字典只有 0/1）→ 省界门架 0 条；sparseEvent 按 TripPoint.kind 分派，BORDER_WEIGHING 拿到 kind=GANTRY 的点走到 addProvCapture，把省界抓拍报文写进称重表；location 用门架名回查 dim_location 失败 |
| ods_szdn_province_border_vehicle_weight_newstructure | vehicle_speed | 100.0% | 0.0% | 100.0% | DbRoadNetworkLoader.isBorder 判 boundary_gantry_type=="2"（字典只有 0/1）→ 省界门架 0 条；sparseEvent 按 TripPoint.kind 分派，BORDER_WEIGHING 拿到 kind=GANTRY 的点走到 addProvCapture，把省界抓拍报文写进称重表；location 用门架名回查 dim_location 失败 |
| ods_szdn_province_border_vehicle_weight_newstructure | is_overweight | 100.0% | 0.0% | 100.0% | DbRoadNetworkLoader.isBorder 判 boundary_gantry_type=="2"（字典只有 0/1）→ 省界门架 0 条；sparseEvent 按 TripPoint.kind 分派，BORDER_WEIGHING 拿到 kind=GANTRY 的点走到 addProvCapture，把省界抓拍报文写进称重表；location 用门架名回查 dim_location 失败 |
| ods_szdn_province_border_vehicle_weight_newstructure | axle_num | 100.0% | 0.0% | 100.0% | DbRoadNetworkLoader.isBorder 判 boundary_gantry_type=="2"（字典只有 0/1）→ 省界门架 0 条；sparseEvent 按 TripPoint.kind 分派，BORDER_WEIGHING 拿到 kind=GANTRY 的点走到 addProvCapture，把省界抓拍报文写进称重表；location 用门架名回查 dim_location 失败 |
| ods_szdn_province_border_vehicle_weight_newstructure | over_weight | 100.0% | 0.0% | 100.0% | DbRoadNetworkLoader.isBorder 判 boundary_gantry_type=="2"（字典只有 0/1）→ 省界门架 0 条；sparseEvent 按 TripPoint.kind 分派，BORDER_WEIGHING 拿到 kind=GANTRY 的点走到 addProvCapture，把省界抓拍报文写进称重表；location 用门架名回查 dim_location 失败 |
| ods_szdn_province_border_vehicle_weight_newstructure | vehicle_weight | 100.0% | 0.0% | 100.0% | DbRoadNetworkLoader.isBorder 判 boundary_gantry_type=="2"（字典只有 0/1）→ 省界门架 0 条；sparseEvent 按 TripPoint.kind 分派，BORDER_WEIGHING 拿到 kind=GANTRY 的点走到 addProvCapture，把省界抓拍报文写进称重表；location 用门架名回查 dim_location 失败 |
| ods_szdn_province_border_vehicle_weight_newstructure | limit_weight | 100.0% | 0.0% | 100.0% | DbRoadNetworkLoader.isBorder 判 boundary_gantry_type=="2"（字典只有 0/1）→ 省界门架 0 条；sparseEvent 按 TripPoint.kind 分派，BORDER_WEIGHING 拿到 kind=GANTRY 的点走到 addProvCapture，把省界抓拍报文写进称重表；location 用门架名回查 dim_location 失败 |
| ods_szdn_province_border_vehicle_weight_newstructure | axle_model | 100.0% | 0.0% | 100.0% | DbRoadNetworkLoader.isBorder 判 boundary_gantry_type=="2"（字典只有 0/1）→ 省界门架 0 条；sparseEvent 按 TripPoint.kind 分派，BORDER_WEIGHING 拿到 kind=GANTRY 的点走到 addProvCapture，把省界抓拍报文写进称重表；location 用门架名回查 dim_location 失败 |
| ods_szdn_province_border_vehicle_weight_newstructure | load_rate | 100.0% | 0.0% | 100.0% | DbRoadNetworkLoader.isBorder 判 boundary_gantry_type=="2"（字典只有 0/1）→ 省界门架 0 条；sparseEvent 按 TripPoint.kind 分派，BORDER_WEIGHING 拿到 kind=GANTRY 的点走到 addProvCapture，把省界抓拍报文写进称重表；location 用门架名回查 dim_location 失败 |
| ods_szdn_province_border_vehicle_weight_newstructure | data_type | 100.0% | 0.0% | 100.0% | DbRoadNetworkLoader.isBorder 判 boundary_gantry_type=="2"（字典只有 0/1）→ 省界门架 0 条；sparseEvent 按 TripPoint.kind 分派，BORDER_WEIGHING 拿到 kind=GANTRY 的点走到 addProvCapture，把省界抓拍报文写进称重表；location 用门架名回查 dim_location 失败 |
| ods_szdn_province_border_vehicle_weight_newstructure | axle_weights_bin | 100.0% | 0.0% | 100.0% | DbRoadNetworkLoader.isBorder 判 boundary_gantry_type=="2"（字典只有 0/1）→ 省界门架 0 条；sparseEvent 按 TripPoint.kind 分派，BORDER_WEIGHING 拿到 kind=GANTRY 的点走到 addProvCapture，把省界抓拍报文写进称重表；location 用门架名回查 dim_location 失败 |
| ods_szdn_province_border_vehicle_weight_newstructure | weighing_images | 100.0% | 0.0% | 100.0% | DbRoadNetworkLoader.isBorder 判 boundary_gantry_type=="2"（字典只有 0/1）→ 省界门架 0 条；sparseEvent 按 TripPoint.kind 分派，BORDER_WEIGHING 拿到 kind=GANTRY 的点走到 addProvCapture，把省界抓拍报文写进称重表；location 用门架名回查 dim_location 失败 |