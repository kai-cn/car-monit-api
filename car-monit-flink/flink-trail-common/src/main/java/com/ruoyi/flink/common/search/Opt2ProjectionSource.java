/*
 * @description opt2 表的 ES 投影来源：为 EsBackfillCli / ConsistencyCli 提供
 *              「(SELECT ... FROM opt2 表 LEFT JOIN 维表) src」子查询 FROM 子句，
 *              子查询输出列沿用 SearchTables 期望的 legacy 列别名（如 platenumber/tollcode/vehicleplate），
 *              使回填与对账 SQL（字段列表、时间过滤、主键过滤、分组桶）无需改动即可在 opt2 表上运行。
 * @author WorkBuddy AI
 * @date 2026-12-26
 */
package com.ruoyi.flink.common.search;

import com.ruoyi.flink.common.search.TableSpec;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * opt2 投影来源（仅生成 SQL 字符串）。
 */
public final class Opt2ProjectionSource {

    private Opt2ProjectionSource() {
    }

    /** FROM 子句（不含关键字 FROM）：返回 {@code (SELECT ...) opt2_src}。 */
    public static String fromClause(TableSpec spec, String schema) {
        return "(" + selectSql(spec, schema) + ") opt2_src";
    }

    private static String selectSql(TableSpec spec, String schema) {
        String schemaPrefix = "\"" + schema + "\".";
        String logical = spec.logicalName();
        Map<String, String> cols = new LinkedHashMap<String, String>();
        StringBuilder joins = new StringBuilder();

        if ("trail".equals(logical)) {
            // cid 双形态：uuid 列 → 32 位 hex；bytea 列 → '\x'+32hex，取后 32 位同样是 32hex。
            // 原写法 encode(t.cid,'hex') 在 06 号迁移（cid uuid）后报 function encode(uuid, unknown) does not exist。
            cols.put("cid", "right(replace(t.cid::text, '-', ''), 32)");
            cols.put("envehicleid", "t.plate");
            cols.put("exvehicleid", "t.plate");
            cols.put("extime", "t.extime");
            cols.put("entime", "t.entime");
            cols.put("enaxlecount", "t.en_axle_count");
            cols.put("envehicleclass", "t.en_vehicle_class");
            cols.put("exvehicleclass", "t.ex_vehicle_class");
            cols.put("enweight", "t.en_weight");
            cols.put("exweight", "t.ex_weight");
            cols.put("entolllaneid", "t.en_lane_id");
            cols.put("extolllaneid", "t.ex_lane_id");
            cols.put("trailtype", "t.trail_type");
            cols.put("point_count", "t.point_count");
            joins.append(" LEFT JOIN ").append(schemaPrefix).append("ods_szdn_toll ent ON ent.id = t.en_station_id");
            joins.append(" LEFT JOIN ").append(schemaPrefix).append("ods_szdn_toll ext ON ext.id = t.ex_station_id");
            cols.put("entollstationid", "ent.toll_code");
            cols.put("extollstationid", "ext.toll_code");
            cols.put("entollstationname", "ent.toll_name");
            cols.put("extollstationname", "ext.toll_name");
            // 首末点采集时间不在 SQL 里解：opt2_trailpoints_json 是 plpgsql 逐点解码（每点还要
            // 查一次位置字典），实测 2.7ms/行，100 万行回填要 45 分钟、临时文件堆到 4.8GB。
            // 这里只把 bin 取回，交给 SearchDocumentMapper#fillTrailCaptureTimes 用 Java 的
            // TrailPointBinaryCodec 解码（同一份 v2 字节格式），千行只需数毫秒。
            cols.put("trailpoints_bin", "t.trailpoints_bin");
            return buildSelect(cols, spec.physicalTable(), schemaPrefix, joins.toString());
        }

        switch (logical) {
            case "snapshot":
                cols.put("big_id", "t.big_id");
                cols.put("datauuid", "t.datauuid::varchar");
                cols.put("platenumber", "t.plate");
                cols.put("platecolorcode", "t.plate_color");
                cols.put("snapshottime", "t.snapshottime");
                cols.put("receivedtime", "t.receivedtime");
                cols.put("loadtime", "t.loadtime");
                cols.put("orgcode", "o.org_code");
                cols.put("orgname", "o.org_name");
                cols.put("gantrycode", "g.gantry_code");
                cols.put("gantryname", "g.gantry_name");
                cols.put("roadcode", "COALESCE(g.road_code, sec.road_code)");
                cols.put("roadname", "COALESCE(sec.road_name, (SELECT s2.road_name FROM " + schemaPrefix + "ods_szdn_section s2 WHERE s2.road_code = COALESCE(g.road_code, sec.road_code) LIMIT 1))");
                cols.put("sectioncode", "sec.section_code");
                cols.put("sectionname", "sec.section_name");
                cols.put("tollcode", "tl.toll_code");
                cols.put("tollname", "tl.toll_name");
                cols.put("hexcode", "g.hex_code");
                cols.put("pileno", "g.pile_no");
                cols.put("deviceid", "t.siteid::varchar");
                cols.put("direction", "t.direction");
                cols.put("laneid", "t.laneid");
                cols.put("cartypecode", "t.car_type::varchar");
                cols.put("carcolorcode", "t.car_color");
                cols.put("datasource", codeMapExpr(schemaPrefix, "datasource", "t.datasource"));
                cols.put("lon", "t.lon / 1000000.0");
                cols.put("lat", "t.lat / 1000000.0");
                joins.append(" LEFT JOIN ").append(schemaPrefix).append("ods_szdn_gantry g ON g.id = t.gantry_id");
                joins.append(" LEFT JOIN ").append(schemaPrefix).append("ods_szdn_section sec ON sec.id = COALESCE(t.section_id, (SELECT s.id FROM ").append(schemaPrefix).append("ods_szdn_section s WHERE s.section_code = g.section_code LIMIT 1))");
                joins.append(" LEFT JOIN ").append(schemaPrefix).append("ods_szdn_toll tl ON tl.id = COALESCE(t.toll_id, (SELECT x.id FROM ").append(schemaPrefix).append("ods_szdn_toll x WHERE x.toll_code = g.toll_code LIMIT 1))");
                joins.append(" LEFT JOIN ").append(schemaPrefix).append("ods_yhgl_v_base_org o ON o.id = COALESCE(t.org_id, (SELECT x.id FROM ").append(schemaPrefix).append("ods_yhgl_v_base_org x WHERE x.org_code = COALESCE(tl.org_code, g.org_code) LIMIT 1))");
                break;
            case "prov":
                cols.put("big_id", "t.big_id");
                cols.put("platenumber", "t.plate");
                cols.put("platecolorcode", "t.plate_color");
                cols.put("headcapturetime", "t.headcapturetime");
                cols.put("gantryid", "g.gantry_code");
                cols.put("devicecode", "t.siteid::varchar");
                cols.put("datasource", codeMapExpr(schemaPrefix, "datasource", "t.datasource"));
                joins.append(" LEFT JOIN ").append(schemaPrefix).append("ods_szdn_gantry g ON g.id = t.gantry_id");
                break;
            case "station":
                cols.put("big_id", "t.big_id");
                cols.put("platenumber", "t.plate");
                cols.put("platecolorcode", "t.plate_color");
                cols.put("snapshottime", "t.snapshottime");
                cols.put("tollcode", "tl.toll_code");
                cols.put("tollname", "tl.toll_name");
                cols.put("orgcode", "o.org_code");
                cols.put("laneid", "t.laneid");
                cols.put("datasource", codeMapExpr(schemaPrefix, "datasource", "t.datasource"));
                joins.append(" LEFT JOIN ").append(schemaPrefix).append("ods_szdn_toll tl ON tl.id = t.toll_id");
                joins.append(" LEFT JOIN ").append(schemaPrefix).append("ods_yhgl_v_base_org o ON o.id = t.org_id");
                break;
            case "service":
                cols.put("big_id", "t.big_id");
                cols.put("plateno", "t.plate");
                cols.put("crosstime", "t.crosstime");
                cols.put("servicename", "sa.service_name");
                joins.append(" LEFT JOIN ").append(schemaPrefix).append("ods_szdn_service sa ON sa.id = t.service_id");
                break;
            case "weight":
                cols.put("big_id", "t.big_id");
                cols.put("datauuid", "t.datauuid::varchar");
                cols.put("plateNo", "t.plate");
                cols.put("plateColorCode", "t.plate_color");
                cols.put("checkTime", "t.check_time");
                cols.put("dataSource", codeMapExpr(schemaPrefix, "datasource", "t.data_source"));
                cols.put("vehicleTypeCode", "t.vehicle_type::varchar");
                cols.put("siteId", "t.site_id");
                break;
            case "fee":
                cols.put("big_id", "t.big_id");
                cols.put("vehicleplate", "t.plate");
                cols.put("transtime", "t.transtime");
                cols.put("entime", "t.entime");
                cols.put("lastgantrytime", "t.lastgantrytime");
                cols.put("fee", "t.fee");
                cols.put("payfee", "t.pay_fee");
                cols.put("discountfee", "t.discount_fee");
                cols.put("feemileage", "t.fee_mileage");
                cols.put("entolllaneid", "t.entry_lane_id");
                cols.put("gantryid", "g.gantry_code");
                cols.put("dealstatus", "t.deal_status");
                cols.put("passstate", "t.pass_state");
                cols.put("plate_color", "t.plate_color");
                joins.append(" LEFT JOIN ").append(schemaPrefix).append("ods_szdn_gantry g ON g.id = t.gantry_id");
                break;
            case "fee_enter":
                cols.put("big_id", "t.big_id");
                cols.put("vehicleid", "t.plate");
                cols.put("entime", "t.entime");
                cols.put("entollstationid", "tl.toll_code");
                cols.put("entolllaneid", "t.entry_lane_id");
                cols.put("enweight", "t.en_weight");
                cols.put("enaxlecount", "t.axle_count");
                joins.append(" LEFT JOIN ").append(schemaPrefix).append("ods_szdn_toll tl ON tl.id = t.entry_station_id");
                break;
            case "fee_exit":
                cols.put("big_id", "t.big_id");
                cols.put("envehicleid", "t.plate");
                cols.put("extime", "t.extime");
                cols.put("entime", "t.entime");
                cols.put("entollstationid", "ent.toll_code");
                cols.put("entollstationname", "ent.toll_name");
                cols.put("extollstationid", "ext.toll_code");
                cols.put("extollstationname", "ext.toll_name");
                cols.put("entolllaneid", "t.entry_lane_id");
                cols.put("extolllaneid", "t.exit_lane_id");
                cols.put("envehicleclass", "t.vehicle_class");
                cols.put("exvehicleclass", "t.vehicle_class");
                cols.put("enweight", "t.en_weight");
                cols.put("exweight", "t.ex_weight");
                cols.put("fee", "t.fee");
                cols.put("payfee", "t.pay_fee");
                cols.put("discountfee", "t.discount_fee");
                joins.append(" LEFT JOIN ").append(schemaPrefix).append("ods_szdn_toll ent ON ent.id = t.entry_station_id");
                joins.append(" LEFT JOIN ").append(schemaPrefix).append("ods_szdn_toll ext ON ext.id = t.exit_station_id");
                break;
            default:
                throw new IllegalArgumentException("未知 SearchTables 逻辑表: " + logical);
        }
        return buildSelect(cols, spec.physicalTable(), schemaPrefix, joins.toString());
    }

    private static String codeMapExpr(String schemaPrefix, String domain, String codeColumn) {
        return "(SELECT cm.raw_value FROM " + schemaPrefix + "opt2_code_map cm WHERE cm.domain='"
                + domain + "' AND cm.code=" + codeColumn + " LIMIT 1)";
    }

    private static String buildSelect(Map<String, String> cols, String table, String schemaPrefix, String joins) {
        List<String> items = new ArrayList<String>();
        for (Map.Entry<String, String> e : cols.entrySet()) {
            items.add(e.getValue() + " AS \"" + e.getKey() + "\"");
        }
        StringBuilder sb = new StringBuilder("SELECT ");
        for (int i = 0; i < items.size(); i++) {
            if (i > 0) {
                sb.append(", ");
            }
            sb.append(items.get(i));
        }
        sb.append(" FROM ").append(schemaPrefix).append("\"").append(table).append("\" t").append(joins);
        return sb.toString();
    }

    /**
     * 主键在投影子查询中的类型族：{@code bigint} 或 {@code varchar}（供 ANY(?) 选择数组类型）。
     * big_id 子查询输出 bigint；datauuid/cid 子查询显式输出 varchar/text。
     */
    public static String pkType(TableSpec spec) {
        String key = spec.keyColumn();
        return "big_id".equals(key) ? "bigint" : "varchar";
    }

    /** trail 的 point_count / 首末点时间列片段（列已由子查询投影好，直接引用别名）。 */
    public static String trailSummarySelect() {
        return "point_count AS point_count, first_capture_time AS first_capture_time, "
                + "last_capture_time AS last_capture_time,";
    }
}
