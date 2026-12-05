/*
 * @description V2 同步表注册表：逻辑表 → 物理表 / 主键 / 业务时间 / 索引前缀 / 字段投影。
 *              字段名严格对齐 pro-business-api 的 es/v3 模板（snapshottime/platenumber/...），
 *              保证 v2 切换后 API 查询 DSL 不用改；新增 source_table 区分 5 类抓拍。
 *              9 张表的列名/类型差异全部收敛在这里，捕获/回灌/对账共用。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.common.search;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 表规格注册表（不可变、线程安全）。
 */
public final class SearchTables {

    private static final List<TableSpec> ALL;
    private static final Map<String, TableSpec> BY_LOGICAL;
    private static final Map<String, TableSpec> BY_PHYSICAL;

    static {
        List<TableSpec> specs = new ArrayList<TableSpec>();

        specs.add(spec("snapshot", "ods_rt_szdn_snapshot_flow_addcode",
                "big_id", "snapshottime", "snapshot-flow-v2", "platenumber", "platecolorcode",
                map("big_id", "big_id",
                        "datauuid", "datauuid",
                        "platenumber", "platenumber",
                        "platecolorcode", "platecolorcode",
                        "snapshottime", "snapshottime",
                        "receivedtime", "receivedtime",
                        "loadtime", "loadtime",
                        "orgcode", "orgcode",
                        "orgname", "orgname",
                        "gantrycode", "gantrycode",
                        "gantryname", "gantryname",
                        "roadcode", "roadcode",
                        "roadname", "roadname",
                        "sectioncode", "sectioncode",
                        "sectionname", "sectionname",
                        "tollcode", "tollcode",
                        "tollname", "tollname",
                        "hexcode", "hexcode",
                        "pileno", "pileno",
                        "deviceid", "deviceid",
                        "direction", "direction",
                        "laneid", "laneid",
                        "cartypecode", "cartypecode",
                        "carcolorcode", "carcolorcode",
                        "datasource", "datasource",
                        "lon", "lon",
                        "lat", "lat"),
                none()));

        specs.add(spec("prov", "ods_rt_szdn_snapshot_flow_provcapture_addcode",
                "big_id", "headcapturetime", "snapshot-flow-v2", "platenumber", "platecolorcode",
                map("big_id", "big_id",
                        "platenumber", "platenumber",
                        "platecolorcode", "platecolorcode",
                        "headcapturetime", "snapshottime",
                        "gantryid", "gantrycode",
                        "devicecode", "deviceid",
                        "datasource", "datasource"),
                none()));

        specs.add(spec("station", "ods_rt_szdn_snapshot_flow_stationcapture_addcode",
                "big_id", "snapshottime", "snapshot-flow-v2", "platenumber", "platecolorcode",
                map("big_id", "big_id",
                        "platenumber", "platenumber",
                        "platecolorcode", "platecolorcode",
                        "snapshottime", "snapshottime",
                        "tollcode", "tollcode",
                        "tollname", "tollname",
                        "orgcode", "orgcode",
                        "laneid", "laneid",
                        "datasource", "datasource"),
                none()));

        specs.add(spec("service", "ods_cxzt_fwqclls",
                "big_id", "crosstime", "snapshot-flow-v2", "plateno", null,
                map("big_id", "big_id",
                        "plateno", "platenumber",
                        "crosstime", "snapshottime",
                        "servicename", "gantryname"),
                none()));

        specs.add(spec("weight", "ods_szdn_province_border_vehicle_weight_newstructure",
                "datauuid", "checkTime", "snapshot-flow-v2", "plateNo", "plateColorCode",
                map("datauuid", "big_id",
                        "datauuid", "datauuid",
                        "plateNo", "platenumber",
                        "plateColorCode", "platecolorcode",
                        "checkTime", "snapshottime",
                        "dataSource", "datasource",
                        "vehicleTypeCode", "cartypecode",
                        "siteId", "siteid"),
                none()));

        specs.add(spec("fee", "ods_lwzxsfsj_fee_records_01",
                "big_id", "transtime", "fee-records-v2", "vehicleplate", null,
                map("big_id", "big_id",
                        "vehicleplate", "vehicleplate",
                        "transtime", "transtime",
                        "entime", "entime",
                        "extime", "extime",
                        "lastgantrytime", "lastgantrytime",
                        "fee", "fee",
                        "payfee", "payfee",
                        "discountfee", "discountfee",
                        "feemileage", "feemileage",
                        "envehicleclass", "envehicleclass",
                        "exvehicleclass", "exvehicleclass",
                        "enweight", "enweight",
                        "exweight", "exweight",
                        "entollstationid", "entollstationid",
                        "entollstationname", "entollstationname",
                        "extollstationid", "extollstationid",
                        "extollstationname", "extollstationname",
                        "entolllaneid", "entolllaneid",
                        "extolllaneid", "extolllaneid",
                        "gantryid", "gantryid",
                        "dealstatus", "dealstatus",
                        "passstate", "passstate"),
                none()));

        specs.add(spec("fee_enter", "ods_lwzxsfsj_fee_station_enter_01",
                "big_id", "entime", "fee-records-v2", "vehicleid", null,
                map("big_id", "big_id",
                        "vehicleid", "vehicleplate",
                        "entime", "entime",
                        "entollstationid", "entollstationid",
                        "entolllaneid", "entolllaneid",
                        "enweight", "enweight",
                        "enaxlecount", "axlecount"),
                none()));

        specs.add(spec("fee_exit", "ods_lwzxsfsj_fee_station_exit_01",
                "big_id", "extime", "fee-records-v2", "envehicleid", null,
                map("big_id", "big_id",
                        "envehicleid", "vehicleplate",
                        "extime", "extime",
                        "entime", "entime",
                        "entollstationid", "entollstationid",
                        "entollstationname", "entollstationname",
                        "extollstationid", "extollstationid",
                        "extollstationname", "extollstationname",
                        "entolllaneid", "entolllaneid",
                        "extolllaneid", "extolllaneid",
                        "envehicleclass", "envehicleclass",
                        "exvehicleclass", "exvehicleclass",
                        "enweight", "enweight",
                        "exweight", "exweight",
                        "fee", "fee",
                        "payfee", "payfee",
                        "discountfee", "discountfee"),
                none()));

        specs.add(spec("trail", "zdata_trail_fitting",
                "cid", "extime", "trail-fitting-v2", "envehicleid", null,
                map("cid", "cid",
                        "envehicleid", "envehicleid",
                        "exvehicleid", "exvehicleid",
                        "extime", "extime",
                        "entime", "entime",
                        "enaxlecount", "enaxlecount",
                        "envehicleclass", "envehicleclass",
                        "exvehicleclass", "exvehicleclass",
                        "enweight", "enweight",
                        "exweight", "exweight",
                        "entolllaneid", "entolllaneid",
                        "extolllaneid", "extolllaneid",
                        "entollstationid", "entollstationid",
                        "extollstationid", "extollstationid",
                        "entollstationname", "entollstationname",
                        "extollstationname", "extollstationname",
                        "trailtype", "trailtype"),
                Arrays.asList("point_count", "first_capture_time", "last_capture_time",
                        "route_gantries", "route_sections", "route_truncated")));

        ALL = Collections.unmodifiableList(specs);
        Map<String, TableSpec> byLogical = new LinkedHashMap<String, TableSpec>();
        Map<String, TableSpec> byPhysical = new LinkedHashMap<String, TableSpec>();
        for (TableSpec spec : specs) {
            byLogical.put(spec.logicalName(), spec);
            byPhysical.put(spec.physicalTable(), spec);
        }
        BY_LOGICAL = Collections.unmodifiableMap(byLogical);
        BY_PHYSICAL = Collections.unmodifiableMap(byPhysical);
    }

    private SearchTables() {
    }

    public static List<TableSpec> all() {
        return ALL;
    }

    public static TableSpec byLogical(String name) {
        return BY_LOGICAL.get(name);
    }

    public static TableSpec byPhysical(String table) {
        return BY_PHYSICAL.get(table);
    }

    /** 需要在 ES 建索引的逻辑表（去重）。 */
    public static List<String> logicalNames() {
        List<String> names = new ArrayList<String>();
        for (TableSpec spec : ALL) {
            if (!names.contains(spec.logicalName())) {
                names.add(spec.logicalName());
            }
        }
        return names;
    }

    private static TableSpec spec(String logical, String physical, String key, String time,
                                  String indexPrefix, String plateColumn, String colorCodeColumn,
                                  Map<String, String> fields, List<String> passthrough) {
        return new TableSpec(logical, physical, key, time, indexPrefix, plateColumn, colorCodeColumn,
                fields, passthrough);
    }

    private static Map<String, String> map(String... kv) {
        Map<String, String> m = new LinkedHashMap<String, String>();
        for (int i = 0; i + 1 < kv.length; i += 2) {
            m.put(kv[i], kv[i + 1]);
        }
        return m;
    }

    private static List<String> none() {
        return Collections.emptyList();
    }
}
