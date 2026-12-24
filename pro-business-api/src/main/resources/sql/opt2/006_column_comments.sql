-- ============================================================================
-- opt2 迁移落地 006：全量字段注释（11 张 opt2 表 + 8 张 dim_* + 6 张 opt2_* 元数据表）
-- 说明：在切名后的最终表名（无 _opt2 后缀）上执行；COMMENT 跟随表 OID，回滚/再切名不丢失。
--       分区表 zdata_trail_fitting 的列注释会通过 DO 块同步到全部分区（PG 不自动继承列注释）。
-- ============================================================================
SET search_path TO jl_data01;

-- ---------- 1. 表注释 ----------
COMMENT ON TABLE ods_rt_szdn_snapshot_flow_addcode IS '门架抓拍（opt2 紧凑字段设计 + 雪花 big_id 物理主键；DDL 见 sql/opt2/001_shadow_ddl.sql）';
COMMENT ON TABLE ods_rt_szdn_snapshot_flow_provcapture_addcode IS '省界抓拍（opt2 紧凑字段设计 + 雪花 big_id 物理主键）';
COMMENT ON TABLE ods_rt_szdn_snapshot_flow_stationcapture_addcode IS '收费站抓拍（opt2 紧凑字段设计 + 雪花 big_id 物理主键）';
COMMENT ON TABLE ods_lwzxsfsj_fee_records_01 IS '收费流水（opt2 紧凑字段设计 + 雪花 big_id 物理主键）';
COMMENT ON TABLE ods_lwzxsfsj_fee_station_enter_01 IS '入口站流水（opt2 紧凑字段设计 + 雪花 big_id 物理主键）';
COMMENT ON TABLE ods_lwzxsfsj_fee_station_exit_01 IS '出口站流水（opt2 紧凑字段设计 + 雪花 big_id 物理主键）';
COMMENT ON TABLE ods_szdn_province_border_vehicle_weight_newstructure IS '省界称重（opt2 紧凑字段设计 + 雪花 big_id 物理主键 + 轴重二进制）';
COMMENT ON TABLE ods_cxzt_fwqclls IS '服务区流水（opt2 紧凑字段设计 + 雪花 big_id 物理主键）';
COMMENT ON TABLE zdata_trail_fitting IS '车辆出入口拟合轨迹表（按 extime 日分区；opt2 紧凑字段 + 轨迹点 codec v2 + 雪花 big_id）';
COMMENT ON TABLE search_sync_outbox IS 'ES 同步 Outbox（opt2：PK(id) + UNIQUE(event_id) + 仅 PENDING 部分索引；payload 保持 legacy ES 文档 JSON）';
COMMENT ON TABLE ods_raw_event_archive IS 'Kafka 原始事件全量归档（opt2：payload zlib 压缩 + 删冗余 plate_key + 雪花 big_id 物理主键）';

COMMENT ON TABLE dim_road IS '路段维度（opt2 字典）';
COMMENT ON TABLE dim_section IS '片区/路段段维度（opt2 字典）';
COMMENT ON TABLE dim_org IS '管理机构维度（opt2 字典）';
COMMENT ON TABLE dim_toll IS '收费站维度（opt2 字典）';
COMMENT ON TABLE dim_gantry IS '门架维度（opt2 字典）';
COMMENT ON TABLE dim_service_area IS '服务区维度（opt2 字典）';
COMMENT ON TABLE dim_obu IS 'OBU 维度（opt2 字典）';
COMMENT ON TABLE dim_location IS '位置字典（轨迹点 location_id 的还原源；opt2 字典）';

COMMENT ON TABLE opt2_migration_progress IS 'opt2 迁移进度与主键校验和（按表记录 legacy/opt2 行数）';
COMMENT ON TABLE opt2_id_map IS 'opt2 雪花主键映射：legacy 旧键 -> 新雪花 big_id（含分配原因）';
COMMENT ON TABLE opt2_id_alloc IS 'opt2 迁移期雪花 ID 分配表（含排序用事件时间）';
COMMENT ON TABLE opt2_code_map IS 'opt2 枚举码表：domain + legacy 原始值 -> smallint 码';
COMMENT ON TABLE opt2_unmapped IS 'opt2 未映射/脏数据登记（可追溯）';
COMMENT ON TABLE opt2_validation_results IS 'opt2 迁移校验结果（validate_opt2.py 写入）';

-- ---------- 2. 门架抓拍 ----------
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.big_id IS '物理主键：64 位雪花 ID（1|41|10|12，epoch=2024-01-01T00:00:00Z）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.snapshottime IS '抓拍时间';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.receivedtime IS '接收时间';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.loadtime IS '加载时间';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.lon IS '经度（1e-6 度）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.lat IS '纬度（1e-6 度）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.device_ip IS '设备 IP（IPv4 转有符号 int4，补码存储，v & 0xFFFFFFFF 还原）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.siteid IS '站点 ID';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.gantry_id IS '门架 ID（dim_gantry.gantry_id）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.road_id IS '路段 ID（dim_road.road_id）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.section_id IS '片区/路段段 ID（dim_section.section_id）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.toll_id IS '收费站 ID（dim_toll.toll_id）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.org_id IS '管理机构 ID（dim_org.org_id）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.laneid IS '车道编号';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.plate_color IS '车牌颜色编码（沿用 legacy platecolorcode，0=未知）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.plate_type IS '车牌类型编码（沿用 legacy platetypecode）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.plate_confidence IS '车牌置信度';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.car_brand IS '车辆品牌码（opt2_code_map.domain=car_brand，0=未知）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.car_color IS '车辆颜色编码（沿用 legacy carcolorcode）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.car_type IS '车辆类型编码（沿用 legacy cartypecode）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.direction IS '方向（0=上行，1=下行）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.gradelevel IS '分类分级';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.datasource IS '数据来源码（opt2_code_map.domain=datasource，1=ZdTrails:GantryCapture）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.cameratype IS '设备类型码（opt2_code_map.domain=cameratype）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.plate IS '车牌号';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_addcode.datauuid IS '业务唯一标识 UUID（legacy datauuid；36 行空值行 NULL）';

-- ---------- 3. 省界抓拍 ----------
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.big_id IS '物理主键：64 位雪花 ID（1|41|10|12，epoch=2024-01-01T00:00:00Z）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.headcapturetime IS '车头图采集时间';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.sidecapturetime IS '车身图采集时间';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.tailcapturetime IS '车尾图采集时间';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.uploadtime IS '上传时间';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.loadtime IS '加载时间';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.lon IS '经度（1e-6 度；由门架/设备 IP 推导，无法推导为 NULL）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.lat IS '纬度（1e-6 度；由门架/设备 IP 推导，无法推导为 NULL）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.device_ip IS '设备 IP（IPv4 转有符号 int4，补码存储）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.siteid IS '站点 ID';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.gantry_id IS '门架 ID（dim_gantry.gantry_id；gantryid 优先，其次 deviceip 匹配）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.plate_color IS '车牌颜色编码';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.tail_plate_color IS '车尾车牌颜色编码';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.speed IS '车速（km/h）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.car_model_code IS '车型编码';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.car_class IS '车辆分类';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.axle_count IS '车轴数';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.car_weight IS '车重';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.car_length IS '车长';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.car_height IS '车高';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.wheel_base IS '轴距';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.wheel_count IS '车轮数量';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.head_lane IS '车头车道号';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.tail_lane IS '车尾车道号';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.side_lane IS '车身车道号';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.head_direction IS '车头行驶方向编码';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.side_direction IS '车侧行驶方向编码';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.datasource IS '数据来源码（opt2_code_map.domain=datasource，2=ZdTrails:ProvCapture）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.result_type IS '结果类型码（opt2_code_map.domain=result_type）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.cover IS '遮挡信息码（opt2_code_map.domain=cover）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.env_state IS '环境状态码（opt2_code_map.domain=env_state）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.avg_authority IS '平均可信度';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.first_authority IS '首字可信度';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.grade_level IS '分类分级';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.plate IS '车牌号';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.tail_plate IS '车尾车牌号';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.guid IS '全局唯一标识 UUID（legacy 时间戳_32hex 转 UUID；实测存在重复，未建唯一约束）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_provcapture_addcode.datauuid IS '业务唯一标识 UUID（唯一）';

-- ---------- 4. 收费站抓拍 ----------
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.big_id IS '物理主键：64 位雪花 ID（1|41|10|12，epoch=2024-01-01T00:00:00Z）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.snapshottime IS '抓拍时间';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.receivedtime IS '接收时间';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.loadtime IS '加载时间';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.toll_id IS '收费站 ID（dim_toll.toll_id）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.org_id IS '管理机构 ID（dim_org.org_id；legacy orgcode 左补 0 至 9 位匹配）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.device_ip IS '设备 IP（IPv4 转有符号 int4，补码存储）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.siteid IS '站点 ID';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.laneid IS '车道编号';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.plate_color IS '车牌颜色编码';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.plate_type IS '车牌类型编码';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.plate_confidence IS '车牌置信度';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.car_brand IS '车辆品牌码（opt2_code_map.domain=car_brand，0=未知）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.car_color IS '车辆颜色编码';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.car_type IS '车辆类型编码';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.cardirection IS '行驶方向编码';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.maindirection IS '出入口方向（1=入口，2=出口）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.datasource IS '数据来源码（opt2_code_map.domain=datasource，3=ZdTrails:StationCapture）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.cameratype IS '设备类型码（opt2_code_map.domain=cameratype）';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.gradelevel IS '分类分级';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.plate IS '车牌号';
COMMENT ON COLUMN ods_rt_szdn_snapshot_flow_stationcapture_addcode.datauuid IS '业务唯一标识 UUID（唯一）';

-- ---------- 5. 收费流水 ----------
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.big_id IS '物理主键：64 位雪花 ID（1|41|10|12，epoch=2024-01-01T00:00:00Z）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.transtime IS '计费交易时间';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.entime IS '进站时间';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.receivetime IS '接收时间';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.lastgantrytime IS '通过上一个门架的时间';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.load_time IS '加载时间';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.gantry_id IS '门架 ID（dim_gantry.gantry_id；legacy gantryid 匹配）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.gantry_type IS '门架类型（1/2/3）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.gantry_order_num IS '门架顺序号';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.entry_station_id IS '入口收费站 ID（dim_toll.toll_id；legacy entollstationhex 补码映射）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.entry_lane_id IS '入口车道号（legacy entolllaneid，如 01..72）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.plate_color IS '车牌颜色码（legacy vehicleplate 的 _颜色 后缀）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.media_type IS '通行介质类型（1=ETC，2=CPC，9=其他/未知）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.trade_type IS '交易类型（-1/0/1）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.trans_type IS '交易类型标识（legacy transtype，如 09）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.service_type IS '交易的服务类型';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.axle_count IS '车轴数（255 表示未知）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.total_weight IS '车货总重（0.01kg，legacy totalweight×100）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.obu_id IS 'OBU ID（dim_obu.obu_id，按 legacy obusn 映射）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.fee IS '费用（分，legacy fee×100）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.pay_fee IS '应收金额（分，legacy payfee×100）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.discount_fee IS '优惠金额（分，legacy discountfee×100）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.fee_mileage IS '收费里程（0.01，legacy feemileage×100）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.path_fit_flag IS '本次计费拟合结果标识';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.match_status IS '匹配状态';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.deal_status IS '处理状态';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.pass_state IS '通行状态';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.obu_pass_state IS '标签入口状态';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.trade_result IS '卡片复合交易结果';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.obu_trade_result IS '标签写入结果';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.rate_fit_count IS '计费模块拟合点总数';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.rate_version IS '计费模块和计费参数版本号码（opt2_code_map.domain=fee_rate_version，无损映射 legacy 含竖线文本）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.grade_level IS '分类分级';
COMMENT ON COLUMN ods_lwzxsfsj_fee_records_01.plate IS '车牌号（legacy vehicleplate 去 _颜色 后缀）';

-- ---------- 6. 入口站流水 ----------
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.big_id IS '物理主键：64 位雪花 ID（1|41|10|12，epoch=2024-01-01T00:00:00Z）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.entime IS '入站时间';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.receivetime IS '接收时间';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.load_time IS '加载时间';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.entry_station_id IS '入口收费站 ID（dim_toll.toll_id；legacy entollstationid 14 位站码）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.entry_lane_id IS '入口车道号（legacy entolllaneid 末两位）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.vehicle_class IS '车种';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.vehicle_type IS '车辆类型';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.axle_count IS '入站车轴数';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.en_weight IS '入口称重（kg，legacy enweight 四舍五入）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.trans_fee IS '交易金额（分，legacy transfee×100）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.media_type IS '通行介质类型（1=ETC，2=CPC，9=其他/未知）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.lane_type IS '车道类型';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.trans_type IS '交易类型（06/09）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.oper_id IS '操作员 ID';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.shift IS '工班号';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.grade_level IS '分类分级';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.terminal_no IS '终端机编号（legacy hex 串按 bit(48) 转 bigint）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.terminal_trans_no IS 'PSAM 卡脱机交易序列号（legacy hex 串按 bit(48) 转 bigint）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_enter_01.plate IS '车牌号（legacy identifyvehicleid 去 _颜色 后缀）';

-- ---------- 7. 出口站流水 ----------
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.big_id IS '物理主键：64 位雪花 ID（1|41|10|12，epoch=2024-01-01T00:00:00Z）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.entime IS '进站时间';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.extime IS '出站时间（时间查询索引列）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.receivetime IS '接收时间';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.load_time IS '加载时间';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.entry_station_id IS '入口收费站 ID（dim_toll.toll_id；legacy -1/0 占位为 NULL）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.entry_lane_id IS '入口车道号（legacy entolllaneid 末两位）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.exit_station_id IS '出口收费站 ID（dim_toll.toll_id）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.exit_lane_id IS '出口车道号（legacy extolllaneid 末两位）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.vehicle_class IS '出口车种（legacy exvehicleclass）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.vehicle_type IS '出口车型（legacy exvehicletype）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.axle_count IS '车轴数';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.en_weight IS '入口称重（kg）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.ex_weight IS '出口称重（kg）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.fee IS '费用（legacy int4 原样保留，单位待业务确认）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.pay_fee IS '应收金额（legacy int4 原样保留，单位待业务确认）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.trans_fee IS '卡面扣费金额（legacy int4 原样保留，单位待业务确认）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.discount_fee IS '优惠金额（legacy int4 原样保留，单位待业务确认）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.fee_mileage IS '收费里程（legacy int4 原样保留，单位待业务确认）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.fee_rate IS '交易金额占比（legacy feerate×10000）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.media_type IS '通行介质类型（9/1/2）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.lane_type IS '车道类型';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.trans_type IS '交易类型标识（06/09）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.trans_pay_type IS '交易支付类型';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.oper_id IS '操作员 ID';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.shift IS '工班号';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.grade_level IS '分类分级';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.province_count IS '通行省份个数';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.prov_trans_count IS '本省交易成功次数';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.terminal_no IS '终端机编号（legacy hex 串按 bit(48) 转 bigint）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.terminal_trans_no IS 'PSAM 卡脱机交易序列号（legacy hex 串按 bit(48) 转 bigint）';
COMMENT ON COLUMN ods_lwzxsfsj_fee_station_exit_01.plate IS '车牌号（legacy exvehicleid 去 _颜色 后缀）';

-- ---------- 8. 省界称重 ----------
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.big_id IS '物理主键：64 位雪花 ID（1|41|10|12，epoch=2024-01-01T00:00:00Z）';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.datauuid IS '业务唯一标识 UUID（legacy datauuid，唯一）';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.check_time IS '检测时间';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.load_time IS '加载时间';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.site_id IS '站点 ID';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.location_id IS '检测地点 ID（dim_location.location_id；legacy location 文本映射）';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.lane_no IS '车道号（legacy driveNo）';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.plate_color IS '车牌颜色代码';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.plate_type IS '车牌类型代码';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.vehicle_color IS '车辆颜色码（opt2_code_map.domain=vehicle_color，Z→0）';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.vehicle_type IS '车辆类型码（opt2_code_map.domain=vehicle_type，X99→0）';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.vehicle_speed IS '车辆速度（km/h）';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.is_overweight IS '是否超载';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.axle_num IS '轴数';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.over_weight IS '超重量（kg）';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.vehicle_weight IS '重量（kg）';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.limit_weight IS '车辆限重（kg）';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.axle_model IS '轴型';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.load_rate IS '超载率（0.01%，legacy loadRate×10000）';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.grade_level IS '分类分级';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.data_source IS '数据来源码（opt2_code_map.domain=datasource，1=ZdTrails:BorderWeighing）';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.data_type IS '数据类型码（opt2_code_map.domain=data_type，1=weigh）';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.plate IS '车牌号（非法/脏值置 NULL，见 opt2_unmapped）';
COMMENT ON COLUMN ods_szdn_province_border_vehicle_weight_newstructure.axle_weights_bin IS '轴重二进制：byte0=轴数 n，后接 n×2 字节大端 uint16（kg，来自 legacy axleArray.axleInfo）';

-- ---------- 9. 服务区流水 ----------
COMMENT ON COLUMN ods_cxzt_fwqclls.big_id IS '物理主键：64 位雪花 ID（1|41|10|12，epoch=2024-01-01T00:00:00Z）';
COMMENT ON COLUMN ods_cxzt_fwqclls.crosstime IS '通过时间（时间查询列；基准数据全空）';
COMMENT ON COLUMN ods_cxzt_fwqclls.load_time IS '加载时间';
COMMENT ON COLUMN ods_cxzt_fwqclls.vehicle_brand IS '车辆品牌码';
COMMENT ON COLUMN ods_cxzt_fwqclls.roll_vehicle_type IS '车类型码';
COMMENT ON COLUMN ods_cxzt_fwqclls.direction IS '方向码';
COMMENT ON COLUMN ods_cxzt_fwqclls.plate_type IS '车牌类型码';
COMMENT ON COLUMN ods_cxzt_fwqclls.danger_mark IS '是否危化品车';
COMMENT ON COLUMN ods_cxzt_fwqclls.axle_count IS '车轴数';
COMMENT ON COLUMN ods_cxzt_fwqclls.device_id IS '设备 ID';
COMMENT ON COLUMN ods_cxzt_fwqclls.ip_address IS '设备 IP（IPv4 转有符号 int4，补码存储）';
COMMENT ON COLUMN ods_cxzt_fwqclls.service_id IS '服务区 ID（dim_service_area.service_id）';
COMMENT ON COLUMN ods_cxzt_fwqclls.vehicle_type IS '车辆类型码';
COMMENT ON COLUMN ods_cxzt_fwqclls.grade_level IS '分类分级';
COMMENT ON COLUMN ods_cxzt_fwqclls.plate IS '车牌号';
COMMENT ON COLUMN ods_cxzt_fwqclls.datauuid IS '业务唯一标识 UUID（legacy 非 UUID，按 md5(cxzt:原值) 确定性生成）';

-- ---------- 10. 轨迹聚合表 ----------
COMMENT ON COLUMN zdata_trail_fitting.big_id IS '物理主键之一：64 位雪花 ID（1|41|10|12，epoch=2024-01-01T00:00:00Z）';
COMMENT ON COLUMN zdata_trail_fitting.extime IS '出口时间（分区键，按日分区）';
COMMENT ON COLUMN zdata_trail_fitting.entime IS '入口时间';
COMMENT ON COLUMN zdata_trail_fitting.en_station_id IS '入口收费站 ID（dim_toll.toll_id）';
COMMENT ON COLUMN zdata_trail_fitting.ex_station_id IS '出口收费站 ID（dim_toll.toll_id）';
COMMENT ON COLUMN zdata_trail_fitting.en_lane_id IS '入口车道号（legacy entolllaneid 末两位）';
COMMENT ON COLUMN zdata_trail_fitting.ex_lane_id IS '出口车道号（legacy extolllaneid 末两位）';
COMMENT ON COLUMN zdata_trail_fitting.en_axle_count IS '入口车轴数';
COMMENT ON COLUMN zdata_trail_fitting.en_vehicle_class IS '入口车型分类（收费车型）';
COMMENT ON COLUMN zdata_trail_fitting.ex_vehicle_class IS '出口车型分类（收费车型）';
COMMENT ON COLUMN zdata_trail_fitting.en_vehicle_type IS '入口车辆类型代码';
COMMENT ON COLUMN zdata_trail_fitting.ex_vehicle_type IS '出口车辆类型代码';
COMMENT ON COLUMN zdata_trail_fitting.en_weight IS '入口称重（kg）';
COMMENT ON COLUMN zdata_trail_fitting.ex_weight IS '出口称重（kg）';
COMMENT ON COLUMN zdata_trail_fitting.trail_type IS '轨迹类型（0/1）';
COMMENT ON COLUMN zdata_trail_fitting.point_count IS '轨迹点数（trailpoints_bin 解码后的点数）';
COMMENT ON COLUMN zdata_trail_fitting.plate IS '车牌号（出口车牌优先，去 _颜色 后缀）';
COMMENT ON COLUMN zdata_trail_fitting.trailpoints_bin IS '轨迹点 codec v2 二进制：byte0=0x02, byte1=N；每点 dt_ms(zigzag varint)+16B point_uuid+loc_id(uvarint)+lon_i/lat_i(delta zigzag varint)+speed(1B,255=null)+flags(1B: bit0-1 state, bit2-3 direction, bit4-5 flags[bit0=state 扩展位,bit1=坐标缺失])';
COMMENT ON COLUMN zdata_trail_fitting.cid IS '轨迹唯一标识原始 16 字节（legacy cid hex/带连字符 UUID 解码；UNIQUE(cid, extime)）';

-- ---------- 11. ES 同步 Outbox ----------
COMMENT ON COLUMN search_sync_outbox.id IS '物理主键：64 位雪花 ID（迁移期由 legacy id 重新分配，映射见 opt2_id_map）';
COMMENT ON COLUMN search_sync_outbox.event_time IS '事件时间';
COMMENT ON COLUMN search_sync_outbox.created_at IS '创建时间';
COMMENT ON COLUMN search_sync_outbox.sent_at IS '发送时间';
COMMENT ON COLUMN search_sync_outbox.table_name IS '来源表名码（opt2_code_map.domain=outbox_table，1=carmonitdb.car_warning_info）';
COMMENT ON COLUMN search_sync_outbox.op IS '操作类型码（opt2_code_map.domain=outbox_op，1=I/2=U/3=D）';
COMMENT ON COLUMN search_sync_outbox.schema_version IS 'schema 版本号';
COMMENT ON COLUMN search_sync_outbox.status IS '状态码（opt2_code_map.domain=outbox_status，0=PENDING/1=SENT/2=FAILED；部分索引 WHERE status=0）';
COMMENT ON COLUMN search_sync_outbox.retry_count IS '重试次数';
COMMENT ON COLUMN search_sync_outbox.event_id IS '业务事件唯一标识 UUID（legacy 32 位 hex 拼 8-4-4-4-12；唯一）';
COMMENT ON COLUMN search_sync_outbox.pk IS '来源表主键值';
COMMENT ON COLUMN search_sync_outbox.last_error IS '最近一次错误信息';
COMMENT ON COLUMN search_sync_outbox.payload IS 'ES 文档 JSON（保持 legacy 原文；v4 短字段改名延期）';

-- ---------- 12. 原始事件归档 ----------
COMMENT ON COLUMN ods_raw_event_archive.big_id IS '物理主键：64 位雪花 ID（1|41|10|12，epoch=2024-01-01T00:00:00Z）';
COMMENT ON COLUMN ods_raw_event_archive.capture_time IS '事件采集时间';
COMMENT ON COLUMN ods_raw_event_archive.ingest_time IS '入库时间';
COMMENT ON COLUMN ods_raw_event_archive.created_at IS '创建时间';
COMMENT ON COLUMN ods_raw_event_archive.kafka_offset IS 'Kafka 偏移量';
COMMENT ON COLUMN ods_raw_event_archive.location_code IS '位置字典码（dim_location.location_id）';
COMMENT ON COLUMN ods_raw_event_archive.state_type IS '事件来源类型码（0..5，对应轨迹点 state 索引）';
COMMENT ON COLUMN ods_raw_event_archive.source_table IS '来源表码';
COMMENT ON COLUMN ods_raw_event_archive.payload_codec IS 'payload 编码（0=原始 UTF-8，1=zlib）';
COMMENT ON COLUMN ods_raw_event_archive.kafka_topic IS 'Kafka topic 码';
COMMENT ON COLUMN ods_raw_event_archive.kafka_partition IS 'Kafka 分区号';
COMMENT ON COLUMN ods_raw_event_archive.plate_raw IS '原始车牌（未脱敏/未清洗）';
COMMENT ON COLUMN ods_raw_event_archive.payload_z IS 'zlib 压缩后的原始事件 JSON（UTF-8）';
COMMENT ON COLUMN ods_raw_event_archive.event_id IS '业务事件唯一标识 UUID（唯一）';

-- ---------- 13. dim_* 字典表 ----------
COMMENT ON COLUMN dim_road.road_id IS '路段 ID（smallint 代理键，按 road_code 排序分配）';
COMMENT ON COLUMN dim_road.road_code IS '路段编码';
COMMENT ON COLUMN dim_road.road_name IS '路段名称';

COMMENT ON COLUMN dim_section.section_id IS '片区/路段段 ID（smallint 代理键，按 section_code 排序分配）';
COMMENT ON COLUMN dim_section.section_code IS '片区/路段段编码';
COMMENT ON COLUMN dim_section.section_name IS '片区/路段段名称';

COMMENT ON COLUMN dim_org.org_id IS '管理机构 ID（smallint 代理键，按 org_code 排序分配）';
COMMENT ON COLUMN dim_org.org_code IS '管理机构编码';
COMMENT ON COLUMN dim_org.org_name IS '管理机构名称';

COMMENT ON COLUMN dim_toll.toll_id IS '收费站 ID（smallint 代理键，按 toll_code 排序分配）';
COMMENT ON COLUMN dim_toll.toll_code IS '收费站编码（含 fee entollstationhex 等补码）';
COMMENT ON COLUMN dim_toll.toll_name IS '收费站名称';
COMMENT ON COLUMN dim_toll.org_id IS '所属管理机构 ID（dim_org.org_id）';
COMMENT ON COLUMN dim_toll.hex_code IS '收费站 hex 编码（字典有值时保留）';
COMMENT ON COLUMN dim_toll.source IS '字典来源（ods_szdn_toll/location_dict/addcode/station/exit_*/trail_*/enter/fee_entollstationhex）';

COMMENT ON COLUMN dim_gantry.gantry_id IS '门架 ID（smallint 代理键，按 gantry_code 排序分配）';
COMMENT ON COLUMN dim_gantry.gantry_code IS '门架编码';
COMMENT ON COLUMN dim_gantry.gantry_name IS '门架名称';
COMMENT ON COLUMN dim_gantry.road_id IS '路段 ID（dim_road.road_id）';
COMMENT ON COLUMN dim_gantry.section_id IS '片区/路段段 ID（dim_section.section_id）';
COMMENT ON COLUMN dim_gantry.toll_id IS '收费站 ID（dim_toll.toll_id）';
COMMENT ON COLUMN dim_gantry.org_id IS '管理机构 ID（dim_org.org_id）';
COMMENT ON COLUMN dim_gantry.hex_code IS '门架二进制编号';
COMMENT ON COLUMN dim_gantry.pile_no IS '桩号';
COMMENT ON COLUMN dim_gantry.lon IS '经度（1e-6 度）';
COMMENT ON COLUMN dim_gantry.lat IS '纬度（1e-6 度）';
COMMENT ON COLUMN dim_gantry.device_ip IS '设备 IP（IPv4 转有符号 int4，补码存储）';

COMMENT ON COLUMN dim_service_area.service_id IS '服务区 ID（smallint 代理键，按 service_code 排序分配）';
COMMENT ON COLUMN dim_service_area.service_code IS '服务区编码';
COMMENT ON COLUMN dim_service_area.service_name IS '服务区名称';
COMMENT ON COLUMN dim_service_area.ip_address IS '服务区设备 IP（IPv4 转有符号 int4，补码存储）';

COMMENT ON COLUMN dim_obu.obu_id IS 'OBU ID（integer 代理键，按 obu_sn 排序分配）';
COMMENT ON COLUMN dim_obu.obu_sn IS 'OBU/CPC 序号编码（唯一）';
COMMENT ON COLUMN dim_obu.obu_mac IS 'OBU 物理地址（legacy 4 字节 hex 解码为 bytea）';
COMMENT ON COLUMN dim_obu.plate IS '关联车牌（legacy vehicleplate 去 _颜色 后缀）';

COMMENT ON COLUMN dim_location.location_id IS '位置 ID（沿用 zdata_location_dict.id；补码从 max+1 递增）';
COMMENT ON COLUMN dim_location.location_type IS '位置类型（1=门架，2=收费站，3=服务区，9=其他/兜底）';
COMMENT ON COLUMN dim_location.location_code IS '位置编码（standard_code / gantry_code / 兜底 ref）';
COMMENT ON COLUMN dim_location.name IS '位置名称';
COMMENT ON COLUMN dim_location.road_id IS '路段 ID（dim_road.road_id）';
COMMENT ON COLUMN dim_location.section_id IS '片区/路段段 ID（dim_section.section_id）';
COMMENT ON COLUMN dim_location.toll_id IS '收费站 ID（dim_toll.toll_id）';
COMMENT ON COLUMN dim_location.org_id IS '管理机构 ID（dim_org.org_id）';
COMMENT ON COLUMN dim_location.pile_no IS '桩号';
COMMENT ON COLUMN dim_location.lon IS '经度（1e-6 度）';
COMMENT ON COLUMN dim_location.lat IS '纬度（1e-6 度）';
COMMENT ON COLUMN dim_location.device_ip IS '设备 IP（IPv4 转有符号 int4，补码存储）';

-- ---------- 14. opt2_* 元数据表 ----------
COMMENT ON COLUMN opt2_migration_progress.table_name IS '目标表名（迁移期为 *_opt2 影子表名）';
COMMENT ON COLUMN opt2_migration_progress.legacy_rows IS 'legacy 源表行数';
COMMENT ON COLUMN opt2_migration_progress.opt2_rows IS 'opt2 目标表行数';
COMMENT ON COLUMN opt2_migration_progress.checksum IS '目标表按主键排序拼接后的 md5';
COMMENT ON COLUMN opt2_migration_progress.status IS '状态（OK/MISMATCH）';
COMMENT ON COLUMN opt2_migration_progress.finished_at IS '完成时间';

COMMENT ON COLUMN opt2_id_map.table_name IS 'legacy 源表名';
COMMENT ON COLUMN opt2_id_map.old_key IS 'legacy 旧键（big_id/datauuid/cid/id 文本）';
COMMENT ON COLUMN opt2_id_map.new_big_id IS '新分配的 64 位雪花 ID';
COMMENT ON COLUMN opt2_id_map.reason IS '分配原因（snowflake_pk_backfill/legacy_bigid_hex32→snowflake/business_datauuid→snowflake_pk 等）';

COMMENT ON COLUMN opt2_id_alloc.table_name IS 'legacy 源表名';
COMMENT ON COLUMN opt2_id_alloc.old_key IS 'legacy 旧键';
COMMENT ON COLUMN opt2_id_alloc.new_big_id IS '迁移期分配的 64 位雪花 ID';
COMMENT ON COLUMN opt2_id_alloc.event_ts IS '分配排序所用事件时间（Asia/Shanghai）';

COMMENT ON COLUMN opt2_code_map.domain IS '枚举域（datasource/cameratype/car_brand/fee_rate_version/outbox_* 等）';
COMMENT ON COLUMN opt2_code_map.raw_value IS 'legacy 原始取值';
COMMENT ON COLUMN opt2_code_map.code IS '映射后的 smallint 码';
COMMENT ON COLUMN opt2_code_map.note IS '备注（来源/说明）';

COMMENT ON COLUMN opt2_unmapped.table_name IS '涉及表名';
COMMENT ON COLUMN opt2_unmapped.column_name IS '涉及列名';
COMMENT ON COLUMN opt2_unmapped.raw_value IS '未映射/脏数据原始值';
COMMENT ON COLUMN opt2_unmapped.row_count IS '涉及行数';
COMMENT ON COLUMN opt2_unmapped.resolution IS '处置说明';

COMMENT ON COLUMN opt2_validation_results.seq IS '序号';
COMMENT ON COLUMN opt2_validation_results.check_name IS '校验项名称';
COMMENT ON COLUMN opt2_validation_results.expected IS '期望值';
COMMENT ON COLUMN opt2_validation_results.actual IS '实际值';
COMMENT ON COLUMN opt2_validation_results.passed IS '是否通过';
COMMENT ON COLUMN opt2_validation_results.checked_at IS '校验时间';

-- ---------- 15. 分区表列注释同步到全部分区（PG 列注释不随分区继承） ----------
DO $cmt$
DECLARE
  part regclass;
  col text;
  cmt text;
BEGIN
  FOR part IN
    SELECT inhrelid::regclass FROM pg_inherits
    WHERE inhparent = 'jl_data01.zdata_trail_fitting'::regclass
  LOOP
    FOR col, cmt IN
      SELECT a.attname, d.description
      FROM pg_attribute a
      JOIN pg_description d ON d.objoid = a.attrelid AND d.objsubid = a.attnum
      WHERE a.attrelid = 'jl_data01.zdata_trail_fitting'::regclass
        AND a.attnum > 0 AND NOT a.attisdropped
        AND d.description IS NOT NULL
    LOOP
      EXECUTE format('COMMENT ON COLUMN %s.%I IS %L', part, col, cmt);
    END LOOP;
  END LOOP;
END
$cmt$;
