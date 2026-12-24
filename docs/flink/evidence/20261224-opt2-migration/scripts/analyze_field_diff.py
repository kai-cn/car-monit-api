#!/usr/bin/env python3
"""校验 opt2 表 vs legacy 原表的字段归属：外置 dim / 改名收敛 / 拆分 / 去除，并输出逐列矩阵。

输出（写到证据目录）：
  - field_diff_matrix.csv
  - field_diff_report.json
  - field_diff_summary.txt
用法（WSL）：python3 analyze_field_diff.py
"""
import csv
import json
import os
from collections import Counter, defaultdict

import psycopg

HERE = os.path.dirname(os.path.abspath(__file__))
EVID = os.path.dirname(HERE)

CONN = dict(host="127.0.0.1", port=5433, user="postgres", password="pg-test-2026",
            dbname="traffic", client_encoding="UTF8", options="-c search_path=jl_data01")

TABLES = [
    "ods_rt_szdn_snapshot_flow_addcode",
    "ods_rt_szdn_snapshot_flow_provcapture_addcode",
    "ods_rt_szdn_snapshot_flow_stationcapture_addcode",
    "ods_lwzxsfsj_fee_records_01",
    "ods_lwzxsfsj_fee_station_enter_01",
    "ods_lwzxsfsj_fee_station_exit_01",
    "ods_szdn_province_border_vehicle_weight_newstructure",
    "ods_cxzt_fwqclls",
    "zdata_trail_fitting",
    "search_sync_outbox",
]

# 每表：keep = {legacy列: (opt2列, 备注)}；dim = {legacy列: dim表.列}；
# split = {legacy列: ([目标列], 备注)}；drop = {legacy列: (category, 理由)}
# category: duplicate 语义重复 / derived 派生可还原 / empty 全空或常量 / omitted 精简省略 / unmapped 疑似遗漏待确认
SPEC = {
    "ods_rt_szdn_snapshot_flow_addcode": {
        "keep": {
            "big_id": ("big_id", "重新分配为 64 位雪花主键（旧值见 opt2_id_map）"),
            "datasource": ("datasource", "文本→smallint 码（opt2_code_map.datasource）"),
            "cameratype": ("cameratype", "文本→smallint 码（opt2_code_map.cameratype）"),
            "direction": ("direction", "保留"),
            "lon": ("lon", "numeric(9,6)→integer，单位 1e-6 度"),
            "lat": ("lat", "numeric(9,6)→integer，单位 1e-6 度"),
            "deviceip": ("device_ip", "文本 IPv4→有符号 int4（补码）"),
            "siteid": ("siteid", "int4→smallint"),
            "laneid": ("laneid", "保留"),
            "snapshottime": ("snapshottime", "保留"),
            "receivedtime": ("receivedtime", "保留"),
            "loadtime": ("loadtime", "保留"),
            "platenumber": ("plate", "改名 plate，varchar(16)"),
            "platecolorcode": ("plate_color", "改名 plate_color，沿用原 smallint 码"),
            "platetypecode": ("plate_type", "改名 plate_type，沿用原 smallint 码"),
            "plateconfidence": ("plate_confidence", "改名 plate_confidence"),
            "carbrand": ("car_brand", "文本品牌→smallint 码（opt2_code_map.car_brand）"),
            "carcolorcode": ("car_color", "改名 car_color，沿用原 smallint 码"),
            "cartypecode": ("car_type", "改名 car_type，沿用原 smallint 码"),
            "gradelevel": ("gradelevel", "保留"),
            "datauuid": ("datauuid", "varchar→uuid"),
        },
        "dim": {
            "gantrycode": "dim_gantry.gantry_code（经 gantry_id）",
            "gantryname": "dim_gantry.gantry_name（经 gantry_id）",
            "roadcode": "dim_road.road_code（经 road_id）",
            "roadname": "dim_road.road_name（经 road_id）",
            "sectioncode": "dim_section.section_code（经 section_id）",
            "sectionname": "dim_section.section_name（经 section_id）",
            "tollcode": "dim_toll.toll_code（经 toll_id）",
            "tollname": "dim_toll.toll_name（经 toll_id）",
            "orgcode": "dim_org.org_code（经 org_id）",
            "orgname": "dim_org.org_name（经 org_id）",
            "hexcode": "dim_gantry.hex_code（经 gantry_id）",
            "pileno": "dim_gantry.pile_no（经 gantry_id）",
        },
        "split": {},
        "drop": {
            "deviceid": ("derived", "设备编号，与 device_ip 近似一一对应（265 个编号 / 266 个组合），可由 device_ip→dim_gantry 还原；opt2 未保留"),
            "snapshottimeunix": ("duplicate", "与 snapshottime 重复的 Unix 时间戳，可由 extract(epoch) 还原"),
            "receivedtimeunix": ("duplicate", "与 receivedtime 重复的 Unix 时间戳，可由 extract(epoch) 还原"),
            "platecolor": ("duplicate", "车牌颜色中文文本，与 platecolorcode→plate_color 码重复"),
            "platetype": ("duplicate", "车牌类型文本，与 platetypecode→plate_type 码重复"),
            "carcolor": ("duplicate", "车辆颜色文本，与 carcolorcode→car_color 码重复"),
            "cartype": ("duplicate", "车辆类型文本，与 cartypecode→car_type 码重复"),
            "cardirection": ("empty", "基准全空（0/936），opt2 不再保留"),
            "snappicturepath": ("omitted", "图片路径（900/936 非空）；opt2 精简未保留，可按 datauuid/抓拍规则还原或存对象存储"),
            "reserve3": ("empty", "备用字段，基准全空（0/936）"),
        },
    },
    "ods_rt_szdn_snapshot_flow_provcapture_addcode": {
        "keep": {
            "big_id": ("big_id", "重新分配为雪花主键"),
            "deviceip": ("device_ip", "文本 IPv4→有符号 int4"),
            "tailcapturetime": ("tailcapturetime", "保留"),
            "platecolorcode": ("plate_color", "改名 plate_color"),
            "cover": ("cover", "文本→smallint 码（opt2_code_map.cover）"),
            "averageauthoritative": ("avg_authority", "改名 avg_authority"),
            "headlanecode": ("head_lane", "改名 head_lane（3/356 非空）"),
            "carlength": ("car_length", "改名 car_length"),
            "resulttype": ("result_type", "文本→smallint 码（opt2_code_map.result_type，3/356 非空）"),
            "carhight": ("car_height", "改名 car_height"),
            "carmodelscode": ("car_model_code", "改名 car_model_code"),
            "firstauthoritative": ("first_authority", "改名 first_authority"),
            "axlecount": ("axle_count", "改名 axle_count"),
            "tailplatenumber": ("tail_plate", "改名 tail_plate（基准全空）"),
            "sidecapturetime": ("sidecapturetime", "保留"),
            "sidelanecode": ("side_lane", "改名 side_lane（3/356 非空）"),
            "wheelbase": ("wheel_base", "改名 wheel_base（3/356 非空）"),
            "wheelcount": ("wheel_count", "改名 wheel_count（3/356 非空）"),
            "datasource": ("datasource", "文本→smallint 码（opt2_code_map.datasource）"),
            "carclass": ("car_class", "改名 car_class（基准全空）"),
            "envstate": ("env_state", "文本→smallint 码（opt2_code_map.env_state）"),
            "sidedrivingdirectioncode": ("side_direction", "改名 side_direction"),
            "speed": ("speed", "文本→smallint（3/356 非空）"),
            "headdrivingdirectioncode": ("head_direction", "改名 head_direction"),
            "carweight": ("car_weight", "改名 car_weight（基准全空）"),
            "platenumber": ("plate", "改名 plate"),
            "tailplatecolorcode": ("tail_plate_color", "改名 tail_plate_color"),
            "taillanecode": ("tail_lane", "改名 tail_lane（基准全空）"),
            "siteid": ("siteid", "保留"),
            "headcapturetime": ("headcapturetime", "保留"),
            "uploadtime": ("uploadtime", "保留"),
            "guid": ("guid", "时间戳_32hex→UUID（实测 356 行仅 354 个 distinct，未建唯一约束）"),
            "loadtime": ("loadtime", "保留"),
            "gradelevel": ("grade_level", "改名 grade_level"),
            "datauuid": ("datauuid", "varchar→uuid"),
        },
        "dim": {"gantryid": "dim_gantry.gantry_code（经 gantry_id；G0001/G0002 占位未匹配为 NULL）"},
        "split": {},
        "drop": {
            "tailcapturetimeunix": ("duplicate", "与 tailcapturetime 重复的 Unix 时间戳"),
            "sidecapturetimeunix": ("duplicate", "与 sidecapturetime 重复的 Unix 时间戳"),
            "uploadtimeunix": ("duplicate", "与 uploadtime 重复的 Unix 时间戳"),
            "headcapturetimeunix": ("duplicate", "与 headcapturetime 重复的 Unix 时间戳"),
            "platecolor": ("duplicate", "车牌颜色文本，与 platecolorcode→plate_color 重复"),
            "tailplatecolor": ("duplicate", "车尾车牌颜色文本，与 tailplatecolorcode→tail_plate_color 重复"),
            "carmodels": ("duplicate", "车型名称文本（恒 '未知'），与 carmodelscode→car_model_code 重复"),
            "cartype": ("duplicate", "车辆类型文本（恒 '未知'），与 car_model_code 重复"),
            "sidedrivingdirection": ("duplicate", "车侧行驶方向文本，与 sidedrivingdirectioncode→side_direction 重复"),
            "headdrivingdirection": ("duplicate", "车头行驶方向文本，与 headdrivingdirectioncode→head_direction 重复"),
            "extendattribute": ("omitted", "扩展属性 JSON（仅 3/356 非空），opt2 精简未保留"),
            "attached": ("omitted", "附加检测 JSON（仅 3/356 非空），opt2 精简未保留"),
            "smallsideimagewidth": ("empty", "基准全空（0/356）"),
            "smallsideimageheight": ("empty", "基准全空（0/356）"),
            "axletype": ("derived", "轴型文本（仅 3/356 非空，如 1+1+2），可由 axlecount 派生/低价值；opt2 未保留"),
            "specialvehicle": ("unmapped", "特殊车辆标识：基准 356 行全有值（1×353 / 0×3）；31 号文档保留与删除清单均未列明，opt2 未映射——疑似遗漏，建议确认是否补列"),
            "laneposition": ("empty", "基准全空（0/356）"),
            "tailplateimageheight": ("empty", "基准全空（0/356）"),
            "plateimagewidth": ("omitted", "车牌图宽度（356 非空，图片元数据），opt2 精简未保留"),
            "plateimageheight": ("omitted", "车牌图高度（356 非空，图片元数据），opt2 精简未保留"),
            "specialclass": ("empty", "基准全空（0/356）"),
            "tailimage": ("empty", "基准全空（0/356）"),
            "smallsideimage": ("empty", "基准全空（0/356）"),
            "headimageheight": ("omitted", "车头图高度（356 非空，图片元数据），opt2 精简未保留"),
            "sideimagewidth": ("omitted", "车身图宽度（356 非空，图片元数据），opt2 精简未保留"),
            "sideimageheight": ("omitted", "车身图高度（356 非空，图片元数据），opt2 精简未保留"),
            "tailimagewidth": ("empty", "基准 353 行非空但恒为 0（常量）"),
            "tailimageheight": ("empty", "基准 353 行非空但恒为 0（常量）"),
            "tailplateimage": ("empty", "基准全空（0/356）"),
            "plateimage": ("omitted", "车牌图路径（356 非空），opt2 精简未保留"),
            "headimage": ("omitted", "车头图路径（356 非空），opt2 精简未保留"),
            "headimagewidth": ("omitted", "车头图宽度（356 非空，图片元数据），opt2 精简未保留"),
            "sideimage": ("omitted", "车身图路径（3/356 非空），opt2 精简未保留"),
            "sidescenetypecode": ("unmapped", "车侧拍摄场景编码：基准 356 行全有值（0×353 / 6×3）；31 号文档未列明，opt2 未保留——疑似遗漏，建议确认"),
            "sidescenetype": ("unmapped", "车侧拍摄场景文本（'其他'×353 / '单目-三目'×3），与 sidescenetypecode 成对且编码未保留——疑似遗漏，建议确认"),
            "headscenetypecode": ("unmapped", "车头拍摄场景编码：基准 356 行全有值（0×353 / 1×3）；31 号文档未列明，opt2 未保留——疑似遗漏，建议确认"),
            "headscenetype": ("unmapped", "车头拍摄场景文本（'其他'×353 / '固定卡口'×3），与 headscenetypecode 成对且编码未保留——疑似遗漏，建议确认"),
            "changelane": ("empty", "变道信息，基准 356 行恒为 '正常'（常量）"),
            "impostoraxlecount": ("empty", "假轴数，基准 356 行恒为 0（常量）"),
            "tailplateposition": ("empty", "基准全空（0/356）"),
            "tailplateimagewidth": ("empty", "基准全空（0/356）"),
            "plateposition": ("empty", "基准全空（0/356）"),
            "devicecode": ("derived", "设备编号（11 个 distinct），可由 device_ip/gantry 还原，opt2 未保留"),
            "reserve1": ("empty", "备用字段，基准全空（0/356）"),
            "reserve2": ("empty", "备用字段，基准全空（0/356）"),
            "reserve3": ("empty", "备用字段，基准全空（0/356）"),
        },
    },
    "ods_rt_szdn_snapshot_flow_stationcapture_addcode": {
        "keep": {
            "big_id": ("big_id", "重新分配为雪花主键"),
            "datasource": ("datasource", "文本→smallint 码"),
            "cameratype": ("cameratype", "文本→smallint 码"),
            "deviceip": ("device_ip", "文本 IPv4→有符号 int4"),
            "siteid": ("siteid", "int4→smallint"),
            "laneid": ("laneid", "保留"),
            "snapshottime": ("snapshottime", "保留"),
            "receivedtime": ("receivedtime", "保留"),
            "platenumber": ("plate", "改名 plate"),
            "platecolorcode": ("plate_color", "改名 plate_color"),
            "platetypecode": ("plate_type", "改名 plate_type"),
            "plateconfidence": ("plate_confidence", "改名 plate_confidence"),
            "carbrand": ("car_brand", "文本→smallint 码（opt2_code_map.car_brand）"),
            "carcolorcode": ("car_color", "改名 car_color"),
            "cartypecode": ("car_type", "改名 car_type"),
            "cardirectioncode": ("cardirection", "改名 cardirection"),
            "maindirection": ("maindirection", "文本 '1'/'2'→smallint"),
            "loadtime": ("loadtime", "保留"),
            "gradelevel": ("gradelevel", "保留"),
            "datauuid": ("datauuid", "varchar→uuid"),
        },
        "dim": {
            "tollcode": "dim_toll.toll_code（经 toll_id）",
            "tollname": "dim_toll.toll_name（经 toll_id）",
            "orgcode": "dim_org.org_code（经 org_id；左补 0 至 9 位匹配）",
        },
        "split": {},
        "drop": {
            "deviceid": ("empty", "设备编号，基准 851 行恒为 '00000000'（常量）"),
            "snapshottimeunix": ("duplicate", "与 snapshottime 重复的 Unix 时间戳"),
            "receivedtimeunix": ("duplicate", "与 receivedtime 重复的 Unix 时间戳"),
            "platecolor": ("duplicate", "车牌颜色文本，与 platecolorcode→plate_color 重复"),
            "platetype": ("duplicate", "车牌类型文本，与 platetypecode→plate_type 重复"),
            "carcolor": ("duplicate", "车辆颜色文本，与 carcolorcode→car_color 重复"),
            "cartype": ("duplicate", "车辆类型文本，与 cartypecode→car_type 重复"),
            "cardirection": ("empty", "行驶方向文本，基准全空（0/851）"),
            "snappicturepath": ("omitted", "图片路径（851 非空），opt2 精简未保留"),
            "maindirectionname": ("duplicate", "出入口方向名称文本（含编码乱码），与 maindirection 码重复"),
            "reserve3": ("empty", "备用字段，基准全空（0/851）"),
        },
    },
    "ods_lwzxsfsj_fee_records_01": {
        "keep": {
            "big_id": ("big_id", "重新分配为雪花主键"),
            "transtime": ("transtime", "保留"),
            "entime": ("entime", "保留"),
            "receivetime": ("receivetime", "保留"),
            "lastgantrytime": ("lastgantrytime", "保留"),
            "load_time": ("load_time", "保留"),
            "gantrytype": ("gantry_type", "文本→smallint"),
            "gantryordernum": ("gantry_order_num", "改名 gantry_order_num"),
            "entolllaneid": ("entry_lane_id", "文本车道号（01..72）→smallint"),
            "axlecount": ("axle_count", "改名 axle_count"),
            "dealstatus": ("deal_status", "文本→smallint"),
            "discountfee": ("discount_fee", "numeric→integer（分，×100）"),
            "fee": ("fee", "numeric→integer（分，×100）"),
            "feemileage": ("fee_mileage", "numeric→integer（0.01，×100）"),
            "matchstatus": ("match_status", "文本→smallint"),
            "mediatype": ("media_type", "文本→smallint"),
            "obupassstate": ("obu_pass_state", "文本→smallint"),
            "passstate": ("pass_state", "文本→smallint"),
            "pathfitflag": ("path_fit_flag", "文本→smallint"),
            "payfee": ("pay_fee", "numeric→integer（分，×100）"),
            "ratefitcount": ("rate_fit_count", "改名 rate_fit_count"),
            "rateversion": ("rate_version", "含竖线文本→smallint 码（opt2_code_map.fee_rate_version）"),
            "servicetype": ("service_type", "文本→smallint"),
            "totalweight": ("total_weight", "numeric→integer（0.01kg，×100）"),
            "traderesult": ("trade_result", "文本→smallint"),
            "tradetype": ("trade_type", "文本→smallint"),
            "transtype": ("trans_type", "文本→smallint"),
            "obutraderesult": ("obu_trade_result", "文本→smallint"),
            "grade_level": ("grade_level", "保留"),
        },
        "dim": {
            "gantryid": "dim_gantry.gantry_code（经 gantry_id）",
            "gantryhex": "dim_gantry.hex_code（经 gantry_id，编码重复）",
            "obusn": "dim_obu.obu_sn（经 obu_id）",
            "obumac": "dim_obu.obu_mac（经 obu_id）",
            "entollstationhex": "dim_toll.toll_code（补码后经 entry_station_id）",
        },
        "split": {"vehicleplate": (["plate", "plate_color"], "拆为车牌核心 plate + _颜色 后缀 plate_color")},
        "drop": {
            "cpuvehicleplate": ("duplicate", "CPU 内车牌，与 vehicleplate→plate 重复"),
            "cpuvehicletype": ("duplicate", "CPU 内车型，与车辆类型字段重复"),
            "feevehicletype": ("duplicate", "计费车型，与车辆类型字段重复"),
            "obuvehicleplate": ("duplicate", "OBU 车牌，与 vehicleplate→plate 重复"),
            "obuvehicletype": ("duplicate", "OBU 车牌类型，与车辆类型字段重复"),
            "obulastgantrytime": ("duplicate", "OBU 内记录的上一个门架时间，与 lastgantrytime 同秒重复（31 号文档删除的 5 个同秒处理时刻之一）"),
            "stationdbtime": ("duplicate", "门架后台入库时间，与 transtime 同秒处理时刻（31 号文档删除的 5 个同秒处理时刻之一）"),
            "stationdealtime": ("duplicate", "门架后台处理时间，与 transtime 同秒处理时刻"),
            "stationmatchtime": ("duplicate", "门架后台匹配时间，与 transtime 同秒处理时刻"),
            "stationvalidtime": ("duplicate", "门架后台去重时间，与 transtime 同秒处理时刻"),
            "passid": ("derived", "通行 id，可由业务键派生"),
            "tradeid": ("derived", "计费交易编号，可由 big_id/交易键派生"),
            "hourbatchno": ("derived", "小时批次号，可由 transtime 派生"),
            "holidaystate": ("empty", "节假日状态，基准 1016 行恒为 '0'（常量）"),
            "params": ("empty", "参数，基准 816 行非空但恒为 '{}'（常量）"),
            "pcrsuversion": ("empty", "PC-RSU 接口协议版本号，基准全空（0/1016）"),
            "validstatus": ("empty", "去重状态，基准 1016 行恒为 '0'（常量）"),
            "readcipherverify": ("empty", "EF04 加密摘要验证结果，基准全空（0/1016）"),
            "tradewritecipher": ("empty", "EF04 加密摘要，基准全空（0/1016）"),
            "tradereadcipher": ("empty", "EF04 加密摘要，基准全空（0/1016）"),
            "vehicletype": ("unmapped", "车辆类型：基准 1016 行全有值（14 个码）；opt2 收费流水 34 列未保留 vehicle_type（31 号文档把 obuvehicletype 等归为'与车辆字段重复'，但车辆类型列本身未落表）——疑似遗漏，建议确认补列"),
            "vehicleclass": ("unmapped", "车种：基准 1016 行全有值（10 个码）；opt2 收费流水未保留 vehicle_class（入口/出口/轨迹表均保留）——疑似遗漏，建议确认补列"),
            "transfee": ("unmapped", "卡面扣费金额：基准 1016 行全有值（145 个 distinct）；opt2 收费流水未保留 trans_fee（入口/出口表均保留）——疑似遗漏，建议确认"),
            "terminalno": ("unmapped", "终端机编号：基准 1016 行全有值（629 distinct）；opt2 收费流水未保留（入口/出口表保留为 bigint）——疑似遗漏，建议确认"),
            "terminaltransno": ("unmapped", "PSAM 卡脱机交易序列号：基准 731 行非空（447 distinct）；opt2 收费流水未保留（入口/出口表保留为 bigint）——疑似遗漏，建议确认"),
            "enlanetype": ("unmapped", "入口车道类型：基准 966 行非空（8 个码）；opt2 收费流水未保留——疑似遗漏，建议确认"),
            "cid": ("unmapped", "cid：基准 816/1016 非空且每行唯一（816 distinct）；31 号文档称其'空'与基准不符，opt2 未保留——疑似遗漏，建议确认"),
            # 以下为 ETC 交易明细/协议审计/累计值/加密摘要等，opt2 精简省略（基准有值但非核心查询字段）
            "algorithmidentifier": ("omitted", "算法标识（1016 非空，2 值），ETC 协议审计属性，opt2 精简未保留"),
            "antennaid": ("omitted", "天线 ID（1016 非空，8 值），交易明细，opt2 精简未保留"),
            "balanceafter": ("omitted", "交易后余额（731 非空），卡片交易明细，opt2 精简未保留"),
            "balancebefore": ("omitted", "交易前余额（731 非空），卡片交易明细，opt2 精简未保留"),
            "cardfeesumafter": ("omitted", "交易后卡片累计金额（731 非空），累计值明细，opt2 精简未保留"),
            "cardfeesumbefore": ("omitted", "交易前卡片累计金额（731 非空），累计值明细，opt2 精简未保留"),
            "computerorder": ("omitted", "控制器序号（1016 非空，2 值），交易明细，opt2 精简未保留"),
            "consumetime": ("omitted", "交易耗时 ms（1016 非空），交易明细，opt2 精简未保留"),
            "cpucardid": ("omitted", "CPU 卡编号（731 非空），卡片明细，opt2 精简未保留"),
            "cpucardtype": ("omitted", "CPU 卡类型（731 非空），卡片明细，opt2 精简未保留"),
            "cpuenddate": ("omitted", "CPU 截止日期（731 非空），卡片明细，opt2 精简未保留"),
            "cpuissueid": ("omitted", "CPU 发行方标识（731 非空），卡片明细，opt2 精简未保留"),
            "cpunetid": ("omitted", "CPU 网络编号（731 非空），卡片明细，opt2 精简未保留"),
            "cpustartdate": ("omitted", "CPU 起始日期（731 非空），卡片明细，opt2 精简未保留"),
            "cpuversion": ("omitted", "CPU 用户卡版本号（731 非空），卡片明细，opt2 精简未保留"),
            "discountfeegroup": ("omitted", "优惠金额组合（743 非空），计费协议明细，opt2 精简未保留"),
            "feecalcresult": ("omitted", "计费模块响应计费结果（1016 非空，2 值），计费明细，opt2 精简未保留"),
            "feecalcspecial": ("omitted", "计费接口特情值（1016 非空），计费明细，opt2 精简未保留"),
            "feecalcspecials": ("omitted", "计费特情值组合（743 非空），计费明细，opt2 精简未保留"),
            "feegroup": ("omitted", "交易金额组合（743 非空），计费协议明细，opt2 精简未保留"),
            "feeinfo1": ("omitted", "计费信息1（743 非空），计费明细，opt2 精简未保留"),
            "feeinfo2": ("omitted", "计费信息2（743 非空），计费明细，opt2 精简未保留"),
            "feeinfo3": ("omitted", "计费信息3（743 非空），计费明细，opt2 精简未保留"),
            "feeprovbeginhex": ("omitted", "本省计费起点 hex（1016 非空），计费明细，opt2 精简未保留"),
            "feespare1": ("omitted", "计费协议保留字段1（1016 非空），opt2 精简未保留"),
            "feespare2": ("omitted", "计费协议保留字段2（1016 非空），opt2 精简未保留"),
            "gantryhexopposite": ("omitted", "对向门架 Hex 值（1015 非空），交易明细，opt2 精简未保留"),
            "lastgantryhex": ("omitted", "上一个门架 hex（495 非空），交易明细，opt2 精简未保留"),
            "nocardtimesafter": ("omitted", "交易后累计无卡次数（731 非空），累计值明细，opt2 精简未保留"),
            "nocardtimesbefore": ("omitted", "交易前累计无卡次数（731 非空），累计值明细，opt2 精简未保留"),
            "obuelectrical": ("omitted", "OBU/CPC 电量百分比（1016 非空），OBU 明细，opt2 精简未保留"),
            "obuenddate": ("omitted", "OBU/CPC 截止日期（1016 非空），OBU 明细，opt2 精简未保留"),
            "obufeesumafter": ("omitted", "交易后标签累计实收金额（443 非空），累计值明细，opt2 精简未保留"),
            "obufeesumbefore": ("omitted", "交易前标签累计实收金额（731 非空），累计值明细，opt2 精简未保留"),
            "obuinfotyperead": ("omitted", "读取标签入口信息类型（731 非空），OBU 明细，opt2 精简未保留"),
            "obuinfotypewrite": ("omitted", "写入标签入口信息类型（1016 非空），OBU 明细，opt2 精简未保留"),
            "obuissueid": ("omitted", "OBU/CPC 发行方标识（1016 非空），OBU 明细，opt2 精简未保留"),
            "obulastgantryhex": ("omitted", "OBU 中上一个门架 HEX（714 非空），OBU 明细，opt2 精简未保留"),
            "obumileageafter": ("omitted", "交易后标签累计里程（1016 非空），累计值明细，opt2 精简未保留"),
            "obumileagebefore": ("omitted", "交易前标签累计里程（1016 非空），累计值明细，opt2 精简未保留"),
            "obupayfeesumafter": ("omitted", "交易后标签累计应收金额（731 非空），累计值明细，opt2 精简未保留"),
            "obupayfeesumbefore": ("omitted", "交易前标签累计应收金额（731 非空），累计值明细，opt2 精简未保留"),
            "obuprovfeesumafter": ("omitted", "交易后标签累计金额（省内，731 非空），累计值明细，opt2 精简未保留"),
            "obuprovfeesumbefore": ("omitted", "交易前标签累计金额（省内，731 非空），累计值明细，opt2 精简未保留"),
            "obuprovpayfeesumafter": ("omitted", "交易后标签累计应收金额（省内，731 非空），累计值明细，opt2 精简未保留"),
            "obuprovpayfeesumbefore": ("omitted", "交易前标签累计应收金额（省内，731 非空），累计值明细，opt2 精简未保留"),
            "obuprovtradesuccnumafter": ("omitted", "省内交易后标签累计写入成功数量（1016 非空），累计值明细，opt2 精简未保留"),
            "obuprovtradesuccnumbefore": ("omitted", "省内交易前标签累计写入成功数量（1016 非空），累计值明细，opt2 精简未保留"),
            "obusign": ("omitted", "OBU 单/双片标识（731 非空），OBU 明细，opt2 精简未保留"),
            "obustartdate": ("omitted", "OBU/CPC 起始日期（1016 非空），OBU 明细，opt2 精简未保留"),
            "obustate": ("omitted", "OBU/CPC 状态（1016 非空，11 值），OBU 明细，opt2 精简未保留"),
            "obutotaltradesuccnumafter": ("omitted", "交易后标签累计写入成功总量（731 非空），累计值明细，opt2 精简未保留"),
            "obutotaltradesuccnumbefore": ("omitted", "交易前标签累计写入成功总量（731 非空），累计值明细，opt2 精简未保留"),
            "obuversion": ("omitted", "OBU/CPC 版本号（1016 非空），OBU 明细，opt2 精简未保留"),
            "payfeegroup": ("omitted", "应收金额组合（743 非空），计费协议明细，opt2 精简未保留"),
            "provminfee": ("omitted", "本省累计通行金额参考（仅 5/1016 非空），低非空率明细，opt2 精简未保留"),
            "provincenumafter": ("omitted", "交易后累计省份数量（1016 非空），累计值明细，opt2 精简未保留"),
            "provincenumbefore": ("omitted", "交易前累计省份数量（1016 非空），累计值明细，opt2 精简未保留"),
            "keyversion": ("omitted", "消费密钥版本号（1016 非空），加密/协议明细，opt2 精简未保留"),
            "ratecompute": ("omitted", "计费模块计费模式（1016 非空，2 值），计费明细，opt2 精简未保留"),
            "readciphertextverify": ("omitted", "EF04 加密摘要验证结果（731 非空，0/-1），加密校验明细，opt2 精简未保留"),
            "tac": ("omitted", "TAC 码（731 非空），加密校验码，opt2 精简未保留"),
            "tollintervalid": ("omitted", "收费单元编号组合（1016 非空），计费明细，opt2 精简未保留"),
            "tollintervalsign": ("omitted", "收费单元处理标识（1016 非空），计费明细，opt2 精简未保留"),
            "tradereadciphertext": ("omitted", "EF04 加密摘要（730 非空），加密明细，opt2 精简未保留"),
            "tradewriteciphertext": ("omitted", "EF04 加密摘要（730 非空），加密明细，opt2 精简未保留"),
            "transno": ("omitted", "IC 卡交易序号（731 非空），交易明细，opt2 精简未保留"),
            "vehiclehight": ("omitted", "车高（1016 非空），车辆描述明细，opt2 精简未保留"),
            "vehiclelength": ("omitted", "车长（1016 非空），车辆描述明细，opt2 精简未保留"),
            "vehicleseat": ("omitted", "车辆座位数/载重（731 非空），车辆描述明细，opt2 精简未保留"),
            "vehiclesign": ("omitted", "车辆状态标识（1016 非空，3 值），交易明细，opt2 精简未保留"),
            "vehicleusertype": ("omitted", "车辆用户类型（731 非空），交易明细，opt2 精简未保留"),
            "vehiclewidth": ("omitted", "车宽（1016 非空），车辆描述明细，opt2 精简未保留"),
            "verifycode": ("omitted", "校验码（1016 非空），交易明细，opt2 精简未保留"),
        },
    },
    "ods_lwzxsfsj_fee_station_enter_01": {
        "keep": {
            "big_id": ("big_id", "重新分配为雪花主键"),
            "entime": ("entime", "保留"),
            "receivetime": ("receivetime", "保留"),
            "load_time": ("load_time", "保留"),
            "enaxlecount": ("axle_count", "改名 axle_count"),
            "entolllaneid": ("entry_lane_id", "站码+车道长串取末两位→smallint"),
            "vehicleclass": ("vehicle_class", "文本→smallint"),
            "vehicletype": ("vehicle_type", "文本→smallint"),
            "enweight": ("en_weight", "numeric→integer（kg）"),
            "transfee": ("trans_fee", "numeric→integer（分，×100）"),
            "mediatype": ("media_type", "文本→smallint"),
            "lanetype": ("lane_type", "文本→smallint"),
            "transtype": ("trans_type", "文本→smallint"),
            "operid": ("oper_id", "文本→integer"),
            "shift": ("shift", "文本→smallint"),
            "grade_level": ("grade_level", "文本→smallint"),
            "terminalno": ("terminal_no", "hex 串→bigint（bit(48)）"),
            "terminaltransno": ("terminal_trans_no", "hex 串→bigint（bit(48)）"),
            "identifyvehicleid": ("plate", "去 _颜色 后缀→plate"),
        },
        "dim": {"entollstationid": "dim_toll.toll_code（经 entry_station_id）"},
        "split": {},
        "drop": {
            "entolllanehex": ("duplicate", "入口车道 hex，与 entolllaneid→entry_lane_id 重复"),
            "vehicleid": ("duplicate", "车牌号+类型，与 identifyvehicleid→plate 重复（31 号文档：重复车牌留一份）"),
            "id": ("derived", "id（'E'||big_id 派生），可由 big_id 派生"),
            "passid": ("derived", "通行 id，可由业务键派生"),
            "cid": ("derived", "cid（117/317 非空），轨迹关联键可由 id/big_id 派生，opt2 未保留"),
            "operationmedia": ("empty", "作业媒介，基准 317 行恒为 '1'（常量）"),
            "params": ("empty", "参数，基准 317 行恒为 '{}'（常量）"),
            "signstatus": ("empty", "标记状态，基准 317 行恒为 '1'（常量）"),
            "cardid": ("omitted", "CPC/ETC 卡编号（313 非空），卡片明细，opt2 精简未保留"),
            "electricalpercentage": ("omitted", "OBU/CPC 电量百分比（316 非空），设备明细，opt2 精简未保留"),
            "specialtype": ("omitted", "特殊类型（仅 1/317 非空），低非空率明细，opt2 精简未保留"),
            "tac": ("omitted", "TAC 码（315 非空），加密校验码，opt2 精简未保留"),
            "vcount": ("omitted", "总数（317 非空，1/0），交易明细，opt2 精简未保留"),
            "vehiclesign": ("omitted", "车辆识别标识（317 非空），交易明细，opt2 精简未保留"),
            "vehiclesignid": ("omitted", "车牌识别流水号（308 非空），识别明细，opt2 精简未保留"),
        },
    },
    "ods_lwzxsfsj_fee_station_exit_01": {
        "keep": {
            "big_id": ("big_id", "重新分配为雪花主键"),
            "entime": ("entime", "保留"),
            "extime": ("extime", "保留"),
            "receivetime": ("receivetime", "保留"),
            "load_time": ("load_time", "保留"),
            "entolllaneid": ("entry_lane_id", "站码+车道长串取末两位→smallint"),
            "extolllaneid": ("exit_lane_id", "站码+车道长串取末两位→smallint"),
            "exvehicleclass": ("vehicle_class", "出口车种→smallint"),
            "exvehicletype": ("vehicle_type", "出口车型→smallint"),
            "axlecount": ("axle_count", "改名 axle_count"),
            "enweight": ("en_weight", "保留（kg）"),
            "exweight": ("ex_weight", "保留（kg）"),
            "fee": ("fee", "保留（原 int4，单位待确认）"),
            "payfee": ("pay_fee", "改名 pay_fee（原 int4 原样）"),
            "transfee": ("trans_fee", "改名 trans_fee（原 int4 原样）"),
            "discountfee": ("discount_fee", "改名 discount_fee（原 int4 原样）"),
            "feemileage": ("fee_mileage", "改名 fee_mileage（原 int4 原样）"),
            "feerate": ("fee_rate", "numeric→integer（×10000）"),
            "mediatype": ("media_type", "文本→smallint"),
            "lanetype": ("lane_type", "文本→smallint"),
            "transtype": ("trans_type", "文本→smallint"),
            "transpaytype": ("trans_pay_type", "文本→smallint"),
            "operid": ("oper_id", "文本→integer"),
            "shift": ("shift", "文本→smallint"),
            "grade_level": ("grade_level", "文本→smallint"),
            "provincecount": ("province_count", "改名 province_count"),
            "provtranscount": ("prov_trans_count", "改名 prov_trans_count"),
            "terminalno": ("terminal_no", "hex 串→bigint（bit(48)）"),
            "terminaltransno": ("terminal_trans_no", "hex 串→bigint（bit(48)）"),
            "exvehicleid": ("plate", "去 _颜色 后缀→plate"),
        },
        "dim": {
            "entollstationid": "dim_toll.toll_code（经 entry_station_id；-1/0 占位为 NULL）",
            "extollstationid": "dim_toll.toll_code（经 exit_station_id）",
            "entollstationname": "dim_toll.toll_name（经 entry_station_id）",
            "extollstationname": "dim_toll.toll_name（经 exit_station_id）",
        },
        "split": {},
        "drop": {
            "entolllanehex": ("duplicate", "入口车道 hex，与 entolllaneid→entry_lane_id 重复"),
            "envehicleid": ("duplicate", "入口车牌，与 exvehicleid→plate 同车重复（三份车牌留一份）"),
            "envehicletype": ("duplicate", "入口车型，与 exvehicletype→vehicle_type 重复（保留出口车型）"),
            "identifyvehicleid": ("duplicate", "识别车牌，与 exvehicleid→plate 同车重复（三份车牌留一份）"),
            "id": ("derived", "id（派生），可由 big_id 派生"),
            "passid": ("derived", "通行 id，可由业务键派生"),
            "cid": ("derived", "cid（70/270 非空），轨迹关联键可由 id/big_id 派生，opt2 未保留"),
            "entryoperatorid": ("empty", "入口操作人员 id，基准全空（0/270）"),
            "params": ("empty", "参数，基准 270 行恒为 '{}'（常量）"),
            "signstatus": ("empty", "标记状态，基准 270 行恒为 '1'（常量）"),
            "enaxlecount": ("unmapped", "入口车轴数：基准 70/270 非空（恒 2）；opt2 出口表仅保留 axle_count（出口车轴数），未保留入口轴数——疑似遗漏，建议确认"),
            "obuid": ("unmapped", "OBU 序号编码：基准 40/270 非空，其中 35 个可匹配 dim_obu.obu_sn；opt2 出口表未保留 obu_id 列（仅收费流水表有）——疑似遗漏，建议确认"),
            "actualfeeclass": ("omitted", "实际计费方式（270 非空，5 值），计费明细，opt2 精简未保留"),
            "electricalpercentage": ("omitted", "OBU/CPC 电量百分比（270 非空），设备明细，opt2 精简未保留"),
            "envehicleclass": ("omitted", "入口车种（270 非空），opt2 出口表仅保留出口车种 vehicle_class，未保留入口车种"),
            "feeboardplay": ("omitted", "费显显示信息（270 非空，2 值），交易明细，opt2 精简未保留"),
            "identification": ("omitted", "开票标识（270 非空，2 值），交易明细，opt2 精简未保留"),
            "mediano": ("omitted", "介质编码（269 非空，67 值），交易明细，opt2 精简未保留"),
            "nocardcount": ("omitted", "标签无卡累计次数（270 非空，-1/0），累计值明细，opt2 精简未保留"),
            "obusign": ("omitted", "OBU 单/双片标识（42 非空），OBU 明细，opt2 精简未保留"),
            "obutotalamount": ("omitted", "OBU 总累计交易金额（270 非空），累计值明细，opt2 精简未保留"),
            "obutotaldiscountamount": ("omitted", "OBU 累计优惠后通行费金额（270 非空），累计值明细，opt2 精简未保留"),
            "paycardid": ("omitted", "支付 id（41 非空），支付明细，opt2 精简未保留"),
            "paytype": ("omitted", "支付类型（270 非空，5 值），交易明细，opt2 精简未保留"),
            "provfee": ("omitted", "本省费用（70 非空），费用明细，opt2 精简未保留"),
            "shortfee": ("omitted", "最短收费金额（270 非空），计费明细，opt2 精简未保留"),
            "shortfeemileage": ("omitted", "最短路径里程数（270 非空），计费明细，opt2 精简未保留"),
            "spcrateversion": ("omitted", "全网最小费额费率版本号（270 非空，3 值），计费明细，opt2 精简未保留"),
            "specialtype": ("omitted", "特殊类型（仅 2/270 非空），低非空率明细，opt2 精简未保留"),
            "splitprovince": ("omitted", "多条省内交易信息（269/270 非空，70 个 distinct，含非空 JSON；31 号文档称常量 [] 与基准不完全一致），opt2 精简未保留"),
            "tac": ("omitted", "TAC 码（269 非空），加密校验码，opt2 精简未保留"),
            "vehiclesign": ("omitted", "车辆状态标识（270 恒 0xff），交易明细，opt2 精简未保留"),
            "vehiclesignid": ("omitted", "车牌识别流水号（267 非空），识别明细，opt2 精简未保留"),
        },
    },
    "ods_szdn_province_border_vehicle_weight_newstructure": {
        "keep": {
            "dataSource": ("data_source", "文本→smallint 码（opt2_code_map.datasource）"),
            "dataType": ("data_type", "文本→smallint 码（opt2_code_map.data_type）"),
            "plateNo": ("plate", "脏值（车牌/车牌图片未匹配）置 NULL，见 opt2_unmapped"),
            "siteId": ("site_id", "文本→smallint"),
            "driveNo": ("lane_no", "改名 lane_no"),
            "plateColorCode": ("plate_color", "文本→smallint"),
            "plateTypeCode": ("plate_type", "文本→smallint"),
            "vehicleColorCode": ("vehicle_color", "文本→smallint 码（opt2_code_map.vehicle_color，Z→0）"),
            "vehicleTypeCode": ("vehicle_type", "文本→smallint 码（opt2_code_map.vehicle_type，X99→0）"),
            "vehicleSpeed": ("vehicle_speed", "改名 vehicle_speed"),
            "isOverweight": ("is_overweight", "int→boolean"),
            "axleNum": ("axle_num", "改名 axle_num"),
            "overWeight": ("over_weight", "改名 over_weight"),
            "vehicleWeight": ("vehicle_weight", "改名 vehicle_weight"),
            "limitWeight": ("limit_weight", "改名 limit_weight"),
            "checkTime": ("check_time", "改名 check_time"),
            "axleModel": ("axle_model", "改名 axle_model"),
            "loadRate": ("load_rate", "double→smallint（×10000）"),
            "load_time": ("load_time", "保留"),
            "grade_level": ("grade_level", "保留"),
            "datauuid": ("datauuid", "varchar→uuid"),
        },
        "dim": {"location": "dim_location.location_code/name（经 location_id；bwlocation:文本）"},
        "split": {"axleArray": (["axle_weights_bin"], "轴型 JSON 数组→bytea：1B 轴数 + n×2B 大端 uint16（kg）")},
        "drop": {
            "plateColor": ("duplicate", "车牌颜色文本，与 plateColorCode→plate_color 重复"),
            "plateType": ("duplicate", "车牌类型文本，与 plateTypeCode→plate_type 重复"),
            "vehicleColor": ("duplicate", "车辆颜色文本，与 vehicleColorCode→vehicle_color 重复"),
            "vehicleType": ("duplicate", "车辆类型文本，与 vehicleTypeCode→vehicle_type 重复"),
            "checkTimeUnix": ("duplicate", "与 checkTime 重复的 Unix 时间戳"),
            "weighingImagesArry": ("omitted", "称重图片 URL 数组（290 个 distinct），可还原/非核心，opt2 精简未保留"),
            "reserve1": ("empty", "备用字段，基准全空（0/300）"),
            "reserve2": ("empty", "备用字段，基准全空（0/300）"),
            "reserve3": ("empty", "备用字段，基准全空（0/300）"),
        },
    },
    "ods_cxzt_fwqclls": {
        "keep": {
            "big_id": ("big_id", "重新分配为雪花主键"),
            "vehiclebrand": ("vehicle_brand", "改名 vehicle_brand（基准全空）"),
            "rollvehiclestype": ("roll_vehicle_type", "改名 roll_vehicle_type（基准全空）"),
            "directionname": ("direction", "方向文本→smallint（基准全空）"),
            "platetype": ("plate_type", "改名 plate_type（基准全空）"),
            "dangmark": ("danger_mark", "改名 danger_mark（基准全空）"),
            "crosstime": ("crosstime", "保留"),
            "axles": ("axle_count", "轴数字段（legacy 注释误写'坐标'；基准全空），改名 axle_count"),
            "devicename": ("device_id", "设备名称→设备 ID smallint（基准全空）"),
            "ipaddress": ("ip_address", "改名 ip_address（基准全空）"),
            "vehicletype": ("vehicle_type", "改名 vehicle_type（基准全空）"),
            "load_time": ("load_time", "字符串→timestamp（基准全空）"),
            "grade_level": ("grade_level", "字符串→smallint（基准全空）"),
            "plateno": ("plate", "改名 plate（基准全空）"),
            "datauuid": ("datauuid", "非 UUID→md5('cxzt:'||原值) 确定性 UUID"),
        },
        "dim": {"servicename": "dim_service_area.service_name（经 service_id；基准全空）"},
        "split": {},
        "drop": {
            "targetpicurl": ("empty", "抓拍照片 url，基准全空（0/3）"),
            "platepicurl": ("empty", "车牌照片 url，基准全空（0/3）"),
        },
    },
    "zdata_trail_fitting": {
        "keep": {
            "cid": ("cid", "hex/带连字符 UUID→bytea(16)"),
            "enaxlecount": ("en_axle_count", "改名 en_axle_count"),
            "entime": ("entime", "保留"),
            "entolllaneid": ("en_lane_id", "站码+车道长串取末两位→smallint"),
            "envehicleclass": ("en_vehicle_class", "改名 en_vehicle_class"),
            "envehicleid": ("plate", "车牌（去 _颜色 后缀）→plate"),
            "envehicletype": ("en_vehicle_type", "改名 en_vehicle_type"),
            "enweight": ("en_weight", "保留（kg）"),
            "extime": ("extime", "保留（分区键）"),
            "extolllaneid": ("ex_lane_id", "站码+车道长串取末两位→smallint"),
            "exvehicleclass": ("ex_vehicle_class", "改名 ex_vehicle_class"),
            "exvehicletype": ("ex_vehicle_type", "改名 ex_vehicle_type"),
            "exweight": ("ex_weight", "保留（kg）"),
            "trailtype": ("trail_type", "int4→smallint"),
        },
        "dim": {
            "entollstationid": "dim_toll.toll_code（经 en_station_id）",
            "extollstationid": "dim_toll.toll_code（经 ex_station_id）",
            "entollstationname": "dim_toll.toll_name（经 en_station_id）",
            "extollstationname": "dim_toll.toll_name（经 ex_station_id）",
        },
        "split": {"trailpoints": (["trailpoints_bin", "point_count"], "text[] JSON 点集→codec v2 bytea + point_count")},
        "drop": {
            "exvehicleid": ("duplicate", "出口车牌，与 envehicleid 同车重复（31 号文档明确删除 exvehicleid，保留一份车牌）"),
        },
    },
    "search_sync_outbox": {
        "keep": {
            "id": ("id", "重新分配为 64 位雪花主键（映射见 opt2_id_map）"),
            "event_time": ("event_time", "保留"),
            "created_at": ("created_at", "保留"),
            "sent_at": ("sent_at", "保留"),
            "table_name": ("table_name", "文本→smallint 码（opt2_code_map.outbox_table）"),
            "op": ("op", "文本→smallint 码（opt2_code_map.outbox_op）"),
            "schema_version": ("schema_version", "int4→smallint"),
            "status": ("status", "文本→smallint 码（opt2_code_map.outbox_status，SENT→1）"),
            "retry_count": ("retry_count", "int4→smallint"),
            "event_id": ("event_id", "32 位 hex→uuid"),
            "pk": ("pk", "varchar(40)"),
            "last_error": ("last_error", "varchar(200)"),
            "payload": ("payload", "text 原样保留（v4 短字段改名延期）"),
        },
        "dim": {},
        "split": {},
        "drop": {},
    },
}

CAT_LABEL = {
    "kept": "保留（改名/类型收敛/码表映射）",
    "dim": "外置 dim 表",
    "split": "拆分/重编码",
    "duplicate": "去除：语义重复",
    "derived": "去除：派生/可还原",
    "empty": "去除：全空或常量",
    "omitted": "去除：精简省略",
    "unmapped": "去除：疑似遗漏（待确认）",
}


def main():
    with psycopg.connect(**CONN) as conn, conn.cursor() as cur:
        def cols(table):
            cur.execute("""SELECT column_name, data_type FROM information_schema.columns
                           WHERE table_schema='jl_data01' AND table_name=%s ORDER BY ordinal_position""", (table,))
            return cur.fetchall()

        rows = []
        problems = []
        summary = defaultdict(Counter)
        for t in TABLES:
            legacy = cols(t + "_legacy")
            opt2 = [c[0] for c in cols(t)]
            opt2_set = set(opt2)
            spec = SPEC[t]
            # 非空行数
            nn = {}
            for c, _ in legacy:
                cur.execute(f'SELECT count("{c}") FROM jl_data01."{t}_legacy"')
                nn[c] = cur.fetchone()[0]
            mapped = set()
            for c, dtype in legacy:
                mapped.add(c)
                if c in spec["keep"]:
                    target, note = spec["keep"][c]
                    if target not in opt2_set:
                        problems.append(f"{t}.{c}: keep target {target} not in opt2")
                    disp, cat, tg, reason = "kept", "kept", target, note
                elif c in spec["dim"]:
                    disp, cat, tg, reason = "dim", "dim", spec["dim"][c], "外置维度表（事实表只存代理键）"
                elif c in spec["split"]:
                    targets, note = spec["split"][c]
                    for x in targets:
                        if x not in opt2_set:
                            problems.append(f"{t}.{c}: split target {x} not in opt2")
                    disp, cat, tg, reason = "split", "split", "+".join(targets), note
                elif c in spec["drop"]:
                    dcat, reason = spec["drop"][c]
                    disp, cat, tg = "dropped", dcat, ""
                else:
                    problems.append(f"{t}.{c}: UNCLASSIFIED")
                    disp, cat, tg, reason = "dropped", "unclassified", "", ""
                summary[t][cat] += 1
                rows.append({
                    "table": t, "legacy_column": c, "legacy_type": dtype, "non_null_rows": nn[c],
                    "disposition": disp, "category": cat, "opt2_target": tg, "reason": reason,
                })
            extra = set(spec["keep"]) | set(spec["dim"]) | set(spec["split"]) | set(spec["drop"])
            for x in extra - mapped:
                problems.append(f"{t}.{x}: in SPEC but not in legacy table")

    # 写 CSV
    csv_path = os.path.join(EVID, "field_diff_matrix.csv")
    with open(csv_path, "w", encoding="utf-8-sig", newline="") as f:
        w = csv.DictWriter(f, fieldnames=["table", "legacy_column", "legacy_type", "non_null_rows",
                                          "disposition", "category", "opt2_target", "reason"])
        w.writeheader()
        w.writerows(rows)

    # 汇总
    total = Counter()
    for t in TABLES:
        for k, v in summary[t].items():
            total[k] += v
    report = {
        "problems": problems,
        "total_legacy_columns": len(rows),
        "totals": dict(total),
        "per_table": {t: dict(summary[t]) for t in TABLES},
        "unmapped_fields": [
            {"table": r["table"], "column": r["legacy_column"], "non_null": r["non_null_rows"], "reason": r["reason"]}
            for r in rows if r["category"] == "unmapped"
        ],
        "rows": rows,
    }
    with open(os.path.join(EVID, "field_diff_report.json"), "w", encoding="utf-8") as f:
        json.dump(report, f, ensure_ascii=False, indent=1)

    lines = []
    lines.append(f"legacy 列总数: {len(rows)}")
    for k in ["kept", "dim", "split", "duplicate", "derived", "empty", "omitted", "unmapped"]:
        lines.append(f"  {CAT_LABEL[k]}: {total.get(k, 0)}")
    lines.append("")
    lines.append("逐表:")
    for t in TABLES:
        c = summary[t]
        lines.append(f"  {t}: legacy {sum(c.values())} = kept {c['kept']} + dim {c['dim']} + split {c['split']} "
                     f"+ drop {c['duplicate']+c['derived']+c['empty']+c['omitted']+c['unmapped']} "
                     f"(dup {c['duplicate']}, derived {c['derived']}, empty {c['empty']}, omitted {c['omitted']}, unmapped {c['unmapped']})")
    lines.append("")
    lines.append(f"疑似遗漏待确认字段: {len(report['unmapped_fields'])}")
    for u in report["unmapped_fields"]:
        lines.append(f"  - {u['table']}.{u['column']} (非空 {u['non_null']}): {u['reason']}")
    if problems:
        lines.append("")
        lines.append("PROBLEMS:")
        lines.extend("  " + p for p in problems)
    txt = "\n".join(lines) + "\n"
    with open(os.path.join(EVID, "field_diff_summary.txt"), "w", encoding="utf-8") as f:
        f.write(txt)
    print(txt)
    if problems:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
