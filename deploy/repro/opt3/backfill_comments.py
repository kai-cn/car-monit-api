#!/usr/bin/env python3
# 为 jl_data01 / ctl 下所有表（含分区子表、视图）与字段补齐中文 COMMENT，并导出 00_comments_backfill.sql
import subprocess, os

os.environ['PGPASSWORD'] = 'pg-test-2026'
PSQL = ['psql', '-h', '127.0.0.1', '-p', '5433', '-U', 'postgres', '-d', 'traffic', '-X', '-At', '-v', 'ON_ERROR_STOP=1']

def query(sql):
    out = subprocess.check_output(PSQL + ['-c', sql]).decode()
    return [line for line in out.splitlines() if line]

TBL_MAP = {
    'ods_rt_szdn_snapshot_flow_addcode': '门架牌识流水主表（ODS，去 dim 后直连 ODS 字典查询）',
    'ods_rt_szdn_snapshot_flow_addcode_ext': '门架牌识流水扩展属性表（与主表按 big_id 关联）',
    'ods_rt_szdn_snapshot_flow_addcode_legacy': '门架牌识流水 legacy 兼容视图/备份表',
    'ods_rt_szdn_snapshot_flow_addcode_abnormal': '门架牌识异常流水暂存表',
    'ods_rt_szdn_snapshot_flow_stationcapture_addcode': '收费站抓拍流水主表（ODS）',
    'ods_rt_szdn_snapshot_flow_provcapture_addcode': '省界抓拍流水主表（ODS）',
    'ods_rt_szdn_snapshot_flow_provcapture_addcode_ext': '省界抓拍流水扩展表',
    'ods_lwzxsfsj_fee_records_01': '门架交易流水（收费记录）主表（ODS）',
    'ods_lwzxsfsj_fee_records_01_ext': '门架交易流水扩展表（与主表按 big_id 关联）',
    'ods_lwzxsfsj_fee_station_enter_01': '收费站入口交易流水表（ODS）',
    'ods_lwzxsfsj_fee_station_enter_01_ext': '收费站入口交易流水扩展表',
    'ods_lwzxsfsj_fee_station_exit_01': '收费站出口交易流水表（ODS）',
    'ods_lwzxsfsj_fee_station_exit_01_ext': '收费站出口交易流水扩展表',
    'ods_szdn_province_border_vehicle_weight_newstructure': '省界门架货车计重/治超称重流水表（ODS）',
    'ods_cxzt_fwqclls': '服务区车辆抓拍历史流水表（ODS）',
    'ods_szdn_gantry': '门架基础字典表（ODS）',
    'ods_szdn_gantry_ip': '门架与设备 IP 映射字典表',
    'ods_szdn_toll': '收费站基础字典表（ODS）',
    'ods_szdn_toll_hex': '收费站 hex 编码映射字典表',
    'ods_szdn_toll_station_ip': '收费站车道/设备 IP 映射字典表',
    'ods_szdn_section': '路段基础字典表（ODS）',
    'ods_szdn_service': '服务区基础字典表（ODS）',
    'ods_yhgl_v_base_org': '组织机构基础字典表（用户管理来源）',
    'ods_lwzxsfsj_fee_gantry_fusion_01': '门架融合基础映射表（基础资料种子）',
    'dwd_lczt_fwqjcxx': '服务区基础信息字典表（DWD 基础资料）',
    'dwd_lczt_sfsjcxx': '收费站基础信息字典表（DWD 基础资料）',
    'dwd_lczt_sfzjcxx': '收费广场基础信息字典表（DWD 基础资料）',
    'dim_plate_color': '车牌颜色码表（去 dim 后仅保留的颜色枚举字典）',
    'zdata_location_dict': '位置编码统一字典（locationCode 到经纬度/路段/桩号映射）',
    'zdata_trail_fitting': '车辆历史轨迹拟合主表（codev3 结构：cid 为冻结锚点 UUID，按月分区）',
    'zdata_trail_fitting_v1': '车辆历史轨迹拟合 legacy v1 归档表',
    'zdata_trail_fitting_patch': '轨迹补点/修正增量补丁表（codev3 版本回溯，按月分区）',
    'zdata_trail_cid_anchor': '轨迹 cid 冻结锚点与 extime 锚点登记表',
    'zdata_trail_unfitting': '轨迹拟合失败/未匹配记录暂存表',
    'ods_raw_event_archive': 'PG 侧原始流水归档表（sink.raw.archive 落库，区别于湖仓 Iceberg Bronze）',
    'search_sync_outbox': '搜索同步 Outbox 事件表（PG 事务内写事件，OutboxRelay 投递 Kafka）',
    'search_sync_outbox_legacy': 'legacy 搜索同步 Outbox 历史表',
    'opt2_code_map': 'opt2 字典码值映射表（源系统码值到标准码值）',
    'opt2_id_alloc': 'opt2 稳定 big_id 分配记录表',
    'opt2_id_map': 'opt2 新旧业务主键映射表',
    'opt2_migration_progress': 'opt2/opt3 迁移批次进度记录表',
    'opt2_unmapped': 'opt2 去 dim 迁移未映射外键记录表',
    'opt2_validation_results': 'opt2 数据迁移校验结果汇总表',
    'ods_fk_remap_audit': '去 dim 外键重映射审计日志表',
    'schema_migration_log': 'SQL 结构迁移版本执行日志表',
    'dim_plate_color': '车牌颜色码表（枚举字典）',
    'bronze_start_at': '湖仓 Bronze 权威起点时间戳登记（行内键值表）',
    'export_task': '数据导出任务状态与控制表',
    'image_catalog': '车辆抓拍图片目录索引表',
    'image_deletion_audit': '抓拍图片删除审计表',
    'ingest_audit': '数据摄取批次审计表',
    'leader_epoch': 'Gold/写者选主 epoch 栅栏控制表',
    'pre_bronze_gap': '入湖前位点缺口跟踪表',
    'trail_revision': '轨迹修订审批与版本控制表',
}

OVERRIDE = {
    'actual': '实际值/实际扣费标识', 'added_count': '本次补增轨迹点数', 'added_points': '本次补增轨迹点二进制内容',
    'after_hash': '变更后内容哈希', 'before_hash': '变更前内容哈希', 'algorithm_identifier': '加密/签名算法标识',
    'antenna_id': '路侧天线(RSU)编号', 'applied_online': '是否已在线生效', 'approval_jti': '审批令牌 JWT ID',
    'attached': '是否已挂载/附加', 'avg_authority': '平均置信权威度', 'axle_model': '轴型模型编码', 'axle_num': '轴数',
    'axle_weights_bin': '各轴轴重二进制编码', 'axletype': '轴型编码', 'balance_after': '操作后卡内余额(分)', 'balance_before': '操作前卡内余额(分)',
    'brand': '车辆品牌', 'bucket': '存储桶名称', 'business_owner': '业务归属方', 'cameratype': '摄像机类型编码',
    'capturedate': '抓拍日期', 'card_fee_sum_after': '交易后 CPU 卡累计消费总额', 'card_fee_sum_before': '交易前 CPU 卡累计消费总额',
    'card_id': '通行卡编号', 'cardirection': '车辆方向编码', 'check_name': '校验规则名称', 'check_time': '称重检测时间',
    'checksum': '内容校验和', 'cid_legacy': 'legacy 旧版轨迹标识', 'computer_order': '计算机系统编号',
    'consume_time': '消费/消耗时间', 'consumer_group': 'Kafka 消费组名称', 'cover': '图片/封面标识',
    'cpu_card_id': 'CPU 卡号', 'cpu_card_type': 'CPU 卡类型', 'cpu_end_date': 'CPU 卡有效期止', 'cpu_issue_id': 'CPU 卡发行方标识',
    'cpu_net_id': 'CPU 卡网络标识', 'cpu_start_date': 'CPU 卡有效期起', 'cpu_version': 'CPU 卡版本号', 'danger_mark': '危险品标志',
    'deal_status': '处理状态', 'dedupe_key': '幂等去重键', 'detected_at': '检测到异常的时间', 'dim_code': '字典维度编码',
    'domain': '业务域编码', 'duplicate_of': '重复记录指向的主记录标识', 'electrical_percentage': 'OBU/卡片剩余电量百分比',
    'en_axle_count': '入口轴数', 'en_lane_id': '入口车道编号', 'en_station_id': '入口收费站编号', 'en_vehicle_class': '入口车辆收费类别',
    'en_vehicle_type': '入口车型编码', 'en_weight': '入口车货总重(kg)', 'entime': '入口时间', 'entry_lane_id': '入口车道号',
    'entry_lane_type': '入口车道类型', 'entry_station_id': '入口站标识', 'env_state': '环境/状态标记', 'epoch': '选主纪元号',
    'error': '错误信息', 'estimated_rows': '预估行数', 'evidence_ref': '证据引用路径', 'exit_lane_id': '出口车道号',
    'exit_station_id': '出口站标识', 'expected': '期望值', 'expires_at': '过期时间', 'export_type': '导出类型',
    'extend_attribute': '扩展属性键值', 'extendattribute': '扩展属性键值', 'extime': '出口时间', 'extime_anchor': '轨迹出口时间锚点（用于分区归属）',
    'facility_id': '门架/站点设施标识', 'facility_type': '设施类型', 'fee_board_play': '费显屏播报信息', 'fee_calc_result': '费率计算结果',
    'fee_calc_special': '特殊计费计算结果', 'fee_calc_specials': '特殊计费明细集合', 'fee_group': '费用分组', 'fee_info1': '费用扩展信息1',
    'fee_info2': '费用扩展信息2', 'fee_info3': '费用扩展信息3', 'fee_mileage': '计费里程(km)', 'fee_prov_begin_hex': '本省计费起始门架 hex',
    'fee_rate': '费率', 'fee_spare1': '费用备用字段1', 'fee_spare2': '费用备用字段2', 'fields_hash': '参与哈希的字段摘要',
    'first_authority': '首条权威记录标识', 'flow_table': '来源流水表名', 'gantry_hex_opposite': '对向门架 hex 编码',
    'gantry_order_num': '门架顺序号', 'gantrycode': '门架编码', 'gantryname': '门架名称', 'gap_from_offset': '缺口起始 Kafka 位点',
    'gap_id': '位点缺口编号', 'gap_to_offset': '缺口结束 Kafka 位点', 'grade_level': '等级编码', 'gradelevel': '等级编码',
    'head_direction': '车头方向角', 'head_image': '车头图片标识/地址', 'head_image_height': '车头图片高度(像素)', 'head_image_width': '车头图片宽度(像素)',
    'head_lane': '车头所在车道号', 'head_scene_type': '车头场景类型', 'headcapturetime': '车头抓拍时间', 'hexcode': 'hex 编码',
    'identification': '识别结果编码', 'image_id': '图片唯一标识', 'ingest_id': '摄取批次唯一标识', 'ingest_time': '入湖/摄取时间',
    'ip_address': 'IP 地址', 'is_overweight': '是否超限超载', 'kafka_offset': '来源 Kafka 位点', 'kafka_partition': '来源 Kafka 分区号',
    'kafka_topic': '来源 Kafka 主题', 'key_version': '密钥版本号', 'lane_no': '车道号', 'lane_type': '车道类型',
    'last_error': '最近一次错误信息', 'last_gantry_hex': '上一门架 hex 编码', 'lastgantrytime': '上一门架通行时间',
    'lat': '纬度（原始标定整数或浮点，视表约定）', 'lease_until': '租约到期时间', 'legal_hold': '司法保全标记（禁止删除）',
    'limit_weight': '核载/限载重量(kg)', 'load_rate': '实载率（百分比/小数按码表约定）', 'load_time': '数据加载时间', 'loadtime': '数据加载时间',
    'location_id': '标准位置 ID（去 dim 后回写）', 'lock_name': '分布式锁名称', 'lon': '经度（原始标定整数或浮点，视表约定）',
    'maindirection': '主线方向编码', 'maindirectionname': '主线方向名称', 'match_status': '匹配状态', 'media_no': '媒介(OBU/卡)编号',
    'media_type': '媒介类型（1=OBU 等，见 opt2_code_map）', 'mode': '模式编码', 'new_big_id': '映射后的新 big_id',
    'no_card_count': '无卡通行次数', 'nocard_times_after': '操作后无卡次数', 'nocard_times_before': '操作前无卡次数',
    'note': '备注说明', 'object_key': '对象存储对象键', 'obu_electrical': 'OBU 电量状态', 'obu_end_date': 'OBU 有效期止',
    'obu_fee_sum_after': '交易后 OBU 累计消费金额', 'obu_fee_sum_before': '交易前 OBU 累计消费金额', 'obu_info_type_read': 'OBU 读取信息类型',
    'obu_info_type_write': 'OBU 写入信息类型', 'obu_issue_id': 'OBU 发行方标识', 'obu_last_gantry_hex': 'OBU 内上一门架 hex',
    'obu_mac': 'OBU MAC 地址', 'obu_mileage_after': '交易后 OBU 累计里程', 'obu_mileage_before': '交易前 OBU 累计里程',
    'obu_pass_state': 'OBU 通行状态', 'obu_pay_fee_sum_after': '交易后 OBU 累计实付金额', 'obu_pay_fee_sum_before': '交易前 OBU 累计实付金额',
    'obu_prov_fee_sum_after': '交易后省内 OBU 累计应收金额', 'obu_prov_fee_sum_before': '交易前省内 OBU 累计应收金额',
    'obu_prov_pay_fee_sum_after': '交易后省内 OBU 累计实收金额', 'obu_prov_pay_fee_sum_before': '交易前省内 OBU 累计实收金额',
    'obu_prov_trade_succ_num_after': '交易后省内 OBU 累计交易成功次数', 'obu_prov_trade_succ_num_before': '交易前省内 OBU 累计交易成功次数',
    'obu_sign': 'OBU 签名数据', 'obu_sn': 'OBU 序列号', 'obu_start_date': 'OBU 有效期起', 'obu_state': 'OBU 状态',
    'obu_total_amount': 'OBU 交易总金额', 'obu_total_discount_amount': 'OBU 累计优惠金额', 'obu_total_trade_succ_num_after': '交易后 OBU 总成功次数',
    'obu_total_trade_succ_num_before': '交易前 OBU 总成功次数', 'obu_trade_result': 'OBU 交易结果码', 'obu_version': 'OBU 版本号',
    'occurred_at': '事件发生时间', 'old_id': '迁移前旧主键', 'old_key': '迁移前旧业务键', 'op': '变更操作类型',
    'oper_id': '操作员编号', 'operation': '操作类型（INSERT/UPDATE/DELETE 等）', 'operator_id': '操作人/处理机标识',
    'opt2_rows': 'opt2 迁移处理行数', 'org_scope': '机构权限范围', 'over_weight': '超重吨数/超限重量', 'owner_id': '归属用户/机构标识',
    'pass_state': '通行状态', 'passed': '是否校验通过', 'patch': '补丁内容（JSON/二进制）', 'path_fit_flag': '路径拟合标志',
    'plate_confidence': '车牌识别置信度', 'plate_image': '车牌图片地址/标识', 'plate_image_height': '车牌图片高度(像素)', 'plate_image_width': '车牌图片宽度(像素)',
    'plate_raw': '原始未清洗车牌串（可能带颜色后缀）', 'plate_token': '车牌 HMAC 令牌（去明文）', 'point_count': '轨迹点数量',
    'prov_min_fee': '省内最低费额', 'prov_trans_count': '省内交易次数', 'provfee': '省内通行费(分)', 'province_count': '途经省份数',
    'province_num_after': '操作后省份计数', 'province_num_before': '操作前省份计数', 'purpose': '用途说明', 'rate_compute': '费率计算标记',
    'rate_fit_count': '费率拟合次数', 'rate_version': '费率版本号', 'raw_code': '原始位置编码（带类型前缀）', 'raw_value': '原始值',
    'read_ciphertext_verify': '读回密文校验结果', 'ref_count': '引用计数', 'relaytime': '中继转发时间', 'relaytimeunix': '中继转发时间(Unix秒)',
    'removal_count': '移除点数', 'removed_count': '本次移除轨迹点数', 'requested_by': '请求发起人/服务', 'resolution': '图片分辨率',
    'result_type': '结果类型', 'retention_class': '数据保留级别', 'retry_count': '重试次数', 'revision_id': '修订版本 ID',
    'roll_vehicle_type': '计费/滚存车辆类型', 'row_count': '行数', 'row_id': '行唯一标识', 'schema_version': '消息结构版本号',
    'sent_at': '发送时间', 'service_id': '服务区/服务标识', 'sha256': 'SHA-256 摘要', 'shift': '班次', 'short_fee': '短路径费额',
    'short_fee_mileage': '最短路径里程', 'side_direction': '侧向/尾部方向角', 'side_image': '侧面图片地址', 'side_image_height': '侧面图片高度(像素)',
    'side_image_width': '侧面图片宽度(像素)', 'side_lane': '侧面车道号', 'side_scene_type': '侧面场景类型', 'sidecapturetime': '侧面/尾部抓拍时间',
    'signed_at': '签署时间', 'signed_status': '签署状态', 'size_bytes': '字节大小', 'smallsideimagewidth': '小图宽度(像素)',
    'snap_picture_path': '抓拍图片存储路径', 'snappicturepath': '抓拍图片存储路径', 'spc_rate_version': '特殊费率版本号',
    'special_type': '特殊车辆/事件类型', 'special_vehicle': '特殊车辆标记', 'speed': '车速(km/h)', 'split_province': '拆分省份代码',
    'standard_code': '标准位置编码', 'start_ingest_time': '起始摄取时间', 'start_offset': '起始 Kafka 位点', 'state_type': '轨迹点来源状态类型（ZdTrails:*）',
    'storage_class': '存储类别', 'tac': '交易验证码(TAC)', 'tail_lane': '车尾车道号', 'tail_plate': '尾车牌号', 'tail_plate_color': '尾车牌颜色',
    'tailcapturetime': '车尾抓拍时间', 'tailcapturetimeunix': '车尾抓拍时间(Unix秒)', 'tenant_id': '租户标识', 'time_from': '起始时间',
    'time_to': '截止时间', 'toll_interval_id': '收费区间编号', 'toll_interval_sign': '收费区间签名', 'topic': 'Kafka 主题名',
    'trade_read_ciphertext': '交易读卡密文', 'trade_write_ciphertext': '交易写卡密文', 'trajectory_id': '轨迹标识',
    'trailpoints': '轨迹点 JSON 串（解码后）', 'trailpoints_bin': '轨迹点二进制编码（TrailPointCodec v2）', 'trans_no': '交易流水号',
    'trans_pay_type': '交易支付方式', 'vcount': '版本/记录计数', 'vehicle_brand': '车辆品牌', 'vehicle_color': '车身颜色', 'vehicle_height': '车高(mm)',
    'vehicle_length': '车长(mm)', 'vehicle_seat': '座位数', 'vehicle_sign': '车辆特征签名', 'vehicle_sign_id': '车辆特征标识ID',
    'vehicle_user_type': '车辆用户类型', 'vehicle_weight': '车重(kg)', 'vehicle_width': '车宽(mm)', 'vehicletype': '车型编码',
    'verify_code': '校验验证码', 'version_no': '轨迹版本号（单调递增）', 'weighing_images': '称重抓拍图片集合', 'wheel_base': '轴距',
    'wheel_count': '轮数', 'width': '宽度', 'car_height': '车高(mm)', 'car_length': '车长(mm)', 'car_weight': '车重(kg)',
}

# 词根组合兜底（处理其余未列名字）
WORDS = [
    ('vehicle', '车辆'), ('class', '收费类别'), ('type', '类型'), ('color', '颜色'), ('code', '编码'), ('name', '名称'),
    ('time', '时间'), ('unix', '(Unix秒)'), ('fee', '费额'), ('pay', '支付'), ('discount', '优惠'), ('total', '总'),
    ('count', '数量'), ('num', '数量'), ('no', '编号'), ('id', '标识'), ('ids', '标识集'), ('bin', '二进制编码'),
    ('date', '日期'), ('time', '时间'), ('status', '状态'), ('state', '状态'), ('flag', '标志'), ('mode', '模式'),
    ('rate', '费率/比率'), ('version', '版本'), ('plate', '车牌'), ('car', '车辆'), ('gantry', '门架'), ('toll', '收费站'),
    ('station', '收费站'), ('section', '路段'), ('service', '服务区/服务'), ('road', '道路'), ('lane', '车道'),
    ('entry', '入口'), ('exit', '出口'), ('en', '入口'), ('ex', '出口'), ('prov', '省内'), ('province', '省份'),
    ('city', '城市'), ('area', '区域'), ('org', '机构'), ('user', '用户'), ('task', '任务'), ('table', '表'),
    ('column', '字段'), ('row', '行'), ('partition', '分区'), ('offset', '位点'), ('topic', 'Kafka主题'),
    ('source', '来源'), ('target', '目标'), ('data', '数据'), ('info', '信息'), ('detail', '详情'), ('content', '内容'),
    ('payload', '消息载荷'), ('raw', '原始'), ('json', 'JSON'), ('str', '字符串'), ('hash', '哈希'), ('key', '键'),
    ('value', '值'), ('val', '值'), ('param', '参数'), ('params', '参数'), ('config', '配置'), ('remark', '备注'),
    ('comment', '备注'), ('note', '备注'), ('reason', '原因'), ('message', '消息'), ('msg', '消息'), ('log', '日志'),
    ('audit', '审计'), ('record', '记录'), ('result', '结果'), ('check', '校验'), ('verify', '校验'), ('valid', '有效'),
    ('create', '创建'), ('created', '创建'), ('update', '更新'), ('updated', '更新'), ('delete', '删除'), ('deleted', '删除'),
    ('at', '时间'), ('by', '人'), ('from', '起始'), ('to', '目标'), ('start', '起始'), ('end', '结束'),
    ('first', '首次'), ('last', '最后'), ('next', '下一'), ('prev', '上一'), ('max', '最大'), ('min', '最小'),
    ('avg', '平均'), ('sum', '合计'), ('all', '全部'), ('cur', '当前'), ('current', '当前'), ('new', '新'), ('old', '旧'),
    ('is', '是否'), ('has', '是否有'), ('enable', '启用'), ('enabled', '启用'), ('active', '活跃'), ('online', '在线'),
    ('offline', '离线'), ('success', '成功'), ('fail', '失败'), ('failed', '失败'), ('error', '错误'), ('err', '错误'),
    ('code', '码'), ('seq', '序号'), ('order', '顺序'), ('sort', '排序'), ('index', '索引'), ('level', '级别'),
    ('grade', '等级'), ('group', '分组'), ('type', '类型'), ('sub', '子'), ('ext', '扩展'), ('extra', '扩展'),
    ('big', '大'), ('long', '长'), ('int', '整型'), ('str', '串'), ('dec', '数值'), ('double', '双精度'), ('float', '浮点'),
    ('point', '点'), ('points', '轨迹点'), ('trail', '轨迹'), ('route', '路径'), ('path', '路径'), ('track', '轨迹'),
    ('location', '位置'), ('loc', '位置'), ('pos', '位置'), ('pile', '桩号'), ('mileage', '里程'), ('km', '公里'),
    ('m', '米'), ('kg', '千克'), ('weight', '重量'), ('axle', '轴'), ('load', '载荷'), ('limit', '限值'),
    ('image', '图片'), ('picture', '图片'), ('pic', '图片'), ('photo', '照片'), ('url', 'URL'), ('path', '路径'),
    ('width', '宽'), ('height', '高'), ('length', '长度'), ('size', '大小'), ('bytes', '字节数'), ('byte', '字节'),
    ('lon', '经度'), ('lat', '纬度'), ('lng', '经度'), ('direction', '方向'), ('dir', '方向'), ('angle', '角度'),
    ('speed', '速度'), ('capture', '抓拍'), ('snap', '抓拍'), ('snapshot', '快照'), ('shoot', '拍摄'),
    ('device', '设备'), ('ip', 'IP地址'), ('mac', 'MAC地址'), ('terminal', '终端'), ('obu', 'OBU'), ('rsu', 'RSU'),
    ('card', '卡'), ('idcard', '身份证'), ('pass', '通行'), ('trans', '交易'), ('trade', '交易'), ('deal', '处理'),
    ('fee', '费用'), ('price', '单价'), ('amount', '金额'), ('money', '金额'), ('cent', '分'), ('yuan', '元'),
    ('set', '集合'), ('map', '映射'), ('list', '列表'), ('array', '数组'), ('dict', '字典'), ('code', '字典码'),
    ('retry', '重试'), ('times', '次数'), ('time', '次'), ('delay', '延迟'), ('timeout', '超时'), ('expire', '过期'),
    ('lock', '锁'), ('owner', '所有者'), ('scope', '范围'), ('role', '角色'), ('perm', '权限'), ('tenant', '租户'),
    ('schema', '结构'), ('fields', '字段集'), ('field', '字段'), ('col', '列'), ('attr', '属性'), ('prop', '属性'),
]

def comment_for(col, table):
    if col in OVERRIDE:
        return OVERRIDE[col]
    # 先尝试常见完整词组
    direct = {
        'big_id': '主键 ID（确定性生成的稳定 64 位整数）', 'cid': '业务关联键/轨迹标识（32 位十六进制或 UUID 按表约定）',
        'plate': '车牌号码（规范化车牌核心）', 'platecolor': '车牌颜色码', 'platecolorcode': '车牌颜色代码',
        'platenumber': '车牌号码', 'platetype': '车牌类型', 'platetypecode': '车牌类型代码', 'plate_type': '车牌类型',
        'color': '颜色编码', 'id': '主键标识', 'datauuid': '数据唯一标识（抓拍五表业务键，对应轨迹点 pointUuid）',
        'guid': '设备侧辅助 GUID（不作 pointUuid 主键）', 'direction': '方向编码（0=上行/1=下行或按字典约定）',
        'lat': '纬度', 'lon': '经度', 'longitude': '经度', 'latitude': '纬度', 'fee': '交易费额(分)',
        'discount_fee': '优惠金额(分)', 'pay_fee': '实付金额(分)', 'trans_fee': '交易应收金额(分)', 'trans_type': '交易类型',
        'trade_type': '交易类型', 'vehicle_type': '车型编码', 'vehicle_class': '车辆收费类别', 'vehicle_speed': '车速(km/h)',
        'vehicle_sign': '车辆签名标识', 'vehicle_sign_id': '车辆签名标识 ID', 'version': '版本号', 'version_no': '版本号',
        'created_at': '创建时间', 'updated_at': '最后更新时间', 'deleted_at': '逻辑删除时间', 'status': '状态',
        'remark': '备注', 'note': '备注', 'params': '扩展参数(JSON)', 'payload': '业务消息载荷(JSON)',
        'payload_hash': '载荷 JCS 规范化哈希', 'payload_codec': '载荷压缩/编码格式', 'payload_z': '压缩后的载荷二进制',
        'snappicturepath': '抓拍图片路径', 'snapshottime': '抓拍时间', 'snapshottimeunix': '抓拍时间(Unix秒)',
        'transtime': '交易时间', 'receivetime': '接收时间', 'receivedtime': '接收时间', 'receivedtimeunix': '接收时间(Unix秒)',
        'ingest_time': '摄取时间', 'event_time': '事件发生时间', 'event_ts': '事件时间戳', 'event_id': '事件唯一标识',
        'source_system': '来源系统编码（如 HUAWEI_IOTDA）', 'source_table': '来源表名', 'source_version': '源端版本号',
        'table_name': '表名', 'column_name': '列名', 'flow_table': '关联流水表名', 'datasource': '数据源编码',
        'data_source': '数据来源', 'data_type': '数据类型', 'dedupe_key': '幂等去重键', 'task_id': '任务 ID',
        'user_id': '用户 ID', 'operator_id': '操作员标识', 'oper_id': '操作员编号', 'ip': 'IP 地址', 'ip_address': 'IP 地址',
        'device_id': '设备 ID', 'device_ip': '设备 IP 地址', 'deviceid': '设备编码/ID', 'deviceip': '设备 IP 地址',
        'location_code': '位置编码', 'location_id': '标准位置标识', 'roadcode': '道路编码', 'roadname': '道路名称',
        'sectioncode': '路段编码', 'sectionname': '路段名称', 'section_id': '路段内部标识', 'tollcode': '收费站编码',
        'tollname': '收费站名称', 'toll_code': '收费站编码', 'toll_id': '收费站内部标识', 'toll_name': '收费站名称',
        'gantry_id': '门架标识/编号', 'gantrycode': '门架编码', 'gantryname': '门架名称', 'gantry_type': '门架类型',
        'hexcode': '门架/站 hex 编码', 'hex_code': 'hex 编码', 'pile_no': '桩号文本（如 K456+794）', 'pile_no_k': '桩号公里数值',
        'pileno': '桩号文本', 'axle_count': '轴数', 'total_weight': '车货总重(kg)', 'limit_weight': '限载重量(kg)',
        'load_rate': '实载率', 'over_weight': '超重重量', 'brand': '品牌', 'carbrand': '车辆品牌', 'carcolor': '车身颜色',
        'carcolorcode': '车身颜色代码', 'car_class': '车辆类别', 'cartype': '车型编码', 'cartypecode': '车型类型代码',
        'car_model_code': '车辆型号代码', 'car_type': '车型编码', 'car_type': '车辆类型', 'platenumber': '车牌号',
        'headcapturetime': '车头抓拍时间', 'provfee': '省内费额(分)', 'prov_fee': '省内费额(分)',
        'fee_mileage': '计费里程', 'fee_group': '费用分组', 'media_no': '媒介编号', 'media_type': '媒介类型',
        'terminal_no': '终端机编号', 'terminal_trans_no': '终端交易流水号', 'tac': '交易验证码 TAC',
        'cpu_end_date': 'CPU卡有效期止', 'cpu_start_date': 'CPU卡有效期起', 'deal_status': '处理状态',
        'trade_result': '交易结果码', 'obu_trade_result': 'OBU交易结果码', 'path_fit_flag': '路径拟合标志',
        'match_status': '匹配状态', 'split_province': '拆分省份', 'spc_rate_version': '特殊费率版本',
        'rate_fit_count': '费率拟合次数', 'rate_version': '费率版本', 'rate_compute': '费率计算标记',
        'siteid': '站点编号', 'site_id': '站点标识', 'service_id': '服务/服务区标识', 'orgcode': '机构编码',
        'orgname': '机构名称', 'org_id': '机构 ID', 'org_code': '机构编码', 'code': '编码', 'name': '名称',
        'mode': '模式', 'seq': '序号', 'sort': '排序号', 'type': '类型', 'status': '状态', 'remark': '备注',
    }
    if col in direct:
        return direct[col]
    if col in OVERRIDE:
        return OVERRIDE[col]
    # 分词：先按 _ 切，再对每个片段做最长词根匹配
    import re
    parts = []
    for chunk in col.lower().split('_'):
        if chunk in ('', '-'):
            continue
        # 直接全词命中
        cm = dict(WORDS)
        if chunk in cm:
            parts.append(cm[chunk])
            continue
        i = 0
        buf = ''
        while i < len(chunk):
            hit = None
            for wlen in range(min(12, len(chunk) - i), 0, -1):
                w = chunk[i:i+wlen]
                if w in cm:
                    hit = (wlen, cm[w])
                    break
            if hit:
                if buf:
                    parts.append(buf)
                    buf = ''
                parts.append(hit[1])
                i += hit[0]
            else:
                buf += chunk[i]
                i += 1
        if buf:
            parts.append(buf)
    label = ''.join(parts)
    if not label or all(ord(c) < 128 for c in label):
        label = f'{col}（{table} 业务字段）'
    return label[:120]

def lit(s):
    return "'" + str(s).replace("'", "''") + "'"

tables = query("""SELECT n.nspname||'|'||c.relname FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname IN ('jl_data01','ctl') AND c.relkind IN ('r','p','v') AND obj_description(c.oid) IS NULL ORDER BY 1""")

lines = ['-- 自动生成的表/字段注释补全脚本（由 backfill_comments.py 生成，幂等可重复执行）', '\\set ON_ERROR_STOP on']
for row in tables:
    s, t = row.split('|', 1)
    base = t
    desc = None
    if t in TBL_MAP:
        desc = TBL_MAP[t]
    else:
        # 分区表继承父表注释 + 分区后缀
        p = query(f"""SELECT obj_description(p.oid) FROM pg_inherits i JOIN pg_class p ON p.oid=i.inhparent
                      JOIN pg_namespace n ON n.oid=p.relnamespace WHERE i.inhrelid='{s}.{t}'::regclass LIMIT 1""")
        suffix = t
        if p and p[0]:
            desc = p[0] + '（分区 ' + t.split('_p')[-1] + '）'
        else:
            # 去掉常见 _pYYYYMMDD / _pYYYYMM 后缀查同名前缀
            import re
            stem = re.sub(r'_p(20\d{4,6}|default|legacy)$', '', t)
            if stem in TBL_MAP:
                desc = TBL_MAP[stem] + f'（分区/子表 {t}）'
            else:
                desc = f'{t} 业务表'
    lines.append(f"COMMENT ON TABLE {s}.{t} IS {lit(desc)};")

cols = query("""SELECT n.nspname, c.relname, a.attname FROM pg_attribute a JOIN pg_class c ON a.attrelid=c.oid
JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname IN ('jl_data01','ctl') AND c.relkind IN ('r','p') AND a.attnum>0 AND NOT a.attisdropped
AND col_description(a.attrelid,a.attnum) IS NULL ORDER BY 1,2,3""")
for s, t, col in [r.split('|', 2) for r in cols]:
    desc = comment_for(col, t)
    lines.append(f"COMMENT ON COLUMN {s}.{t}.{col} IS {lit(desc)};")

sql_text = '\n'.join(lines) + '\n'
out_sql = '/workspace/car-monit-api/deploy/sql/opt3/00_comments_backfill.sql'
open(out_sql, 'w').write(sql_text)
subprocess.check_call(['psql', '-h', '127.0.0.1', '-p', '5433', '-U', 'postgres', '-d', 'traffic', '-q', '-f', out_sql], env=os.environ)
print('applied statements:', len(lines) - 2)
left_t = query("SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname IN ('jl_data01','ctl') AND c.relkind IN ('r','p') AND obj_description(c.oid) IS NULL")[0]
left_c = query("SELECT count(*) FROM pg_attribute a JOIN pg_class c ON a.attrelid=c.oid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname IN ('jl_data01','ctl') AND c.relkind IN ('r','p') AND a.attnum>0 AND NOT a.attisdropped AND col_description(a.attrelid,a.attnum) IS NULL")[0]
print('remaining missing table comments:', left_t, 'missing column comments:', left_c)
