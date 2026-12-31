/*
 * @description opt2 实时写入映射器：把 Kafka 报文的 legacy payload 字段转换为 opt2 主表（8 张）、
 *              39 号 1:1 扩展表（4 张）与 ods_raw_event_archive（zlib 归档）所需的列值。
 *              转换规则与 deploy/sql/legacy/opt2/003_transform_ods.sql、migrate_opt2.py 保持一致：
 *              金额原值为分（round 整数化，不 ×100/÷100）、IP→int4 有符号、hex→bigint、经纬度×1e6、
 *              维表 code→数值 id、码表 domain+raw_value→code、ext 按需写入（全空行不写）。
 * @author WorkBuddy AI
 * @date 2026-12-26
 */
package com.ruoyi.flink.common.jdbc;

import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.util.Json;

import java.io.ByteArrayOutputStream;
import java.math.BigDecimal;
import java.math.BigInteger;
import java.math.RoundingMode;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.Timestamp;
import java.time.Instant;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.UUID;
import com.ruoyi.flink.common.util.UuidV7;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.zip.Deflater;

/**
 * legacy payload → opt2 行映射。
 */
public final class Opt2OdsMapper {

    public static final Pattern PLATE_RE = Pattern.compile("^[\\u4e00-\\u9fff][A-Z][A-Z0-9]{4,6}$");
    private static final Pattern UUID_RE =
            Pattern.compile("(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$");
    private static final Pattern IP_RE = Pattern.compile("^\\d{1,3}\\.\\d{1,3}\\.\\d{1,3}\\.\\d{1,3}$");
    private static final Pattern LANE_TAIL2 = Pattern.compile("(\\d{2})$");
    private static final Pattern LANE_TAIL = Pattern.compile("(\\d{1,3})$");
    private static final String ARCHIVE_SOURCE_DOMAIN = "archive_source_table";
    private static final String ARCHIVE_TOPIC_DOMAIN = "archive_kafka_topic";

    /** 8 张 ODS 表（state_type 码表默认值与 002_dict_seed 一致）。 */
    private static final String[] SOURCE_TABLES = {
            "ods_rt_szdn_snapshot_flow_addcode",
            "ods_rt_szdn_snapshot_flow_provcapture_addcode",
            "ods_rt_szdn_snapshot_flow_stationcapture_addcode",
            "ods_lwzxsfsj_fee_records_01",
            "ods_lwzxsfsj_fee_station_enter_01",
            "ods_lwzxsfsj_fee_station_exit_01",
            "ods_szdn_province_border_vehicle_weight_newstructure",
            "ods_cxzt_fwqclls"
    };

    /** 维表与码表内存快照（启动/重连时从 opt2 库加载，也可由单测手工填充）。 */
    public static final class Dictionaries {
        public final Map<String, Integer> gantryByCode = new HashMap<String, Integer>();
        public final Map<Integer, Integer> gantryByIp = new HashMap<Integer, Integer>();
        public final Map<Integer, int[]> gantryLonLat = new HashMap<Integer, int[]>();
        public final Map<String, Integer> roadByCode = new HashMap<String, Integer>();
        public final Map<String, Integer> sectionByCode = new HashMap<String, Integer>();
        public final Map<String, Integer> tollByCode = new HashMap<String, Integer>();
        public final Map<String, Integer> orgByCode = new HashMap<String, Integer>();
        public final Map<Integer, Integer> orgById = new HashMap<Integer, Integer>();
        public final Map<String, Integer> obuBySn = new HashMap<String, Integer>();
        public final Map<Integer, Integer> obuById = new HashMap<Integer, Integer>();
        public final Map<String, Integer> serviceByCode = new HashMap<String, Integer>();
        public final Map<Integer, Integer> serviceByIp = new HashMap<Integer, Integer>();
        public final Map<String, Integer> locByCode = new HashMap<String, Integer>();
        public final Map<String, Integer> locByName = new HashMap<String, Integer>();
        /** domain -> (raw_value -> code)。 */
        public final Map<String, Map<String, Integer>> codeMap = new HashMap<String, Map<String, Integer>>();
        public final Map<String, Integer> archiveSourceCodes = new HashMap<String, Integer>();
        public final Map<String, Integer> archiveTopicCodes = new HashMap<String, Integer>();

        public static Dictionaries load(Connection conn, String schema) throws Exception {
            Dictionaries d = new Dictionaries();
            d.loadFrom(conn, schema);
            return d;
        }

        public void loadFrom(Connection conn, String schema) throws Exception {
            gantryByCode.clear();
            gantryByIp.clear();
            gantryLonLat.clear();
            roadByCode.clear();
            sectionByCode.clear();
            tollByCode.clear();
            orgByCode.clear();
            orgById.clear();
            obuBySn.clear();
            obuById.clear();
            serviceByCode.clear();
            serviceByIp.clear();
            locByCode.clear();
            locByName.clear();
            codeMap.clear();
            archiveSourceCodes.clear();
            archiveTopicCodes.clear();

            try (java.sql.Statement st = conn.createStatement()) {
                // 维表一律取真实 ODS 基础表主键（009 起统一为 id 整数），不再读 dim_* 合成代理键
                try (ResultSet rs = st.executeQuery(
                        "SELECT g.id, g.gantry_code, g.gantry_code_merge, g.lon, g.lat, ip.ip FROM " + schema + ".ods_szdn_gantry g "
                        + "LEFT JOIN LATERAL (SELECT ip FROM " + schema + ".ods_szdn_gantry_ip ip "
                        + "WHERE ip.gantry_code = g.gantry_code ORDER BY ip.id LIMIT 1) ip ON true")) {
                    while (rs.next()) {
                        int id = rs.getInt(1);
                        putIfAbsent(gantryByCode, rs.getString(2), id);
                        putIfAbsent(gantryByCode, rs.getString(3), id);
                        Integer ip = ip2int(rs.getString(6));
                        if (ip != null) {
                            gantryByIp.putIfAbsent(ip, id);
                        }
                        Integer lon = parseCoord(rs.getString(4));
                        Integer lat = parseCoord(rs.getString(5));
                        if (lon != null && lat != null) {
                            gantryLonLat.put(id, new int[]{lon, lat});
                        }
                    }
                }
                // road：ODS 目前没有 road 主表，road_id 暂不映射（保持 null），需先补 ODS road 主数据
                try (ResultSet rs = st.executeQuery(
                        "SELECT section_code, id FROM " + schema + ".ods_szdn_section")) {
                    while (rs.next()) {
                        if (rs.getString(1) != null) {
                            sectionByCode.put(rs.getString(1), rs.getInt(2));
                        }
                    }
                }
                // toll：toll_code / state_code / state_code_merge / toll_code_merge / hex_code 都映射到同一 ODS 主键
                try (ResultSet rs = st.executeQuery(
                        "SELECT id, toll_code, state_code, state_code_merge, toll_code_merge, hex_code FROM " + schema + ".ods_szdn_toll")) {
                    while (rs.next()) {
                        int id = rs.getInt(1);
                        for (int i = 2; i <= 6; i++) {
                            putIfAbsent(tollByCode, rs.getString(i), id);
                        }
                    }
                }
                try (ResultSet rs = st.executeQuery(
                        "SELECT org_code, id FROM " + schema + ".ods_yhgl_v_base_org")) {
                    while (rs.next()) {
                        int id = rs.getInt(2);
                        if (rs.getString(1) != null) {
                            orgByCode.put(rs.getString(1), id);
                        }
                        orgById.put(id, id);
                    }
                }
                // OBU：ODS 无 OBU 主表，不再从 dim_obu 取 seed 反推键；obu_id 保持 null
                try (ResultSet rs = st.executeQuery(
                        "SELECT service_code, id FROM " + schema + ".ods_szdn_service")) {
                    while (rs.next()) {
                        if (rs.getString(1) != null) {
                            serviceByCode.put(rs.getString(1), rs.getInt(2));
                        }
                    }
                }
                try (ResultSet rs = st.executeQuery(
                        "SELECT raw_code, standard_code FROM " + schema + ".zdata_location_dict "
                        + "WHERE raw_code LIKE 'serviceip:%'")) {
                    while (rs.next()) {
                        String raw = rs.getString(1);
                        String std = rs.getString(2);
                        Integer serviceId = std == null ? null : serviceByCode.get(std);
                        if (raw == null || serviceId == null) {
                            continue;
                        }
                        int colon = raw.indexOf(':');
                        if (colon >= 0 && colon + 1 < raw.length()) {
                            Integer ip = ip2int(raw.substring(colon + 1).trim());
                            if (ip != null) {
                                serviceByIp.putIfAbsent(ip, serviceId);
                            }
                        }
                    }
                }
                try (ResultSet rs = st.executeQuery(
                        "SELECT id, raw_code, standard_code, name FROM " + schema + ".zdata_location_dict")) {
                    while (rs.next()) {
                        int id = rs.getInt(1);
                        String raw = rs.getString(2);
                        String code = rs.getString(3);
                        String name = rs.getString(4);
                        if (raw != null) {
                            locByCode.putIfAbsent(raw, id);
                        }
                        if (code != null) {
                            locByCode.putIfAbsent(code, id);
                        }
                        if (name != null) {
                            locByName.putIfAbsent(name, id);
                        }
                    }
                }
            }
            try (PreparedStatement ps = conn.prepareStatement(
                    "SELECT domain, raw_value, code FROM " + schema + ".opt2_code_map")) {
                try (ResultSet rs = ps.executeQuery()) {
                    while (rs.next()) {
                        String domain = rs.getString(1);
                        String raw = rs.getString(2);
                        Integer code = rs.getInt(3);
                        Map<String, Integer> m = codeMap.get(domain);
                        if (m == null) {
                            m = new HashMap<String, Integer>();
                            codeMap.put(domain, m);
                        }
                        m.put(raw, code);
                    }
                }
            }
            for (int i = 0; i < SOURCE_TABLES.length; i++) {
                Integer c = code(ARCHIVE_SOURCE_DOMAIN, SOURCE_TABLES[i]);
                archiveSourceCodes.put(SOURCE_TABLES[i], c != null ? c : (i + 1));
            }
            Integer t = code(ARCHIVE_TOPIC_DOMAIN, "device-raw-data");
            archiveTopicCodes.put("device-raw-data", t != null ? t : 1);
        }

        public Integer code(String domain, String raw) {
            if (raw == null) {
                return null;
            }
            Map<String, Integer> m = codeMap.get(domain);
            return m == null ? null : m.get(raw);
        }
    }

    private final Dictionaries dict;

    public Opt2OdsMapper(Dictionaries dict) {
        this.dict = dict;
    }

    /** 映射结果：主表行（按 opt2 列名）、ext 行（全空为 null）、幂等键。 */
    public static final class Row {
        public final long bigId;
        public final Map<String, Object> main;
        public final Map<String, Object> ext;
        public final String dedupeKey;

        Row(long bigId, Map<String, Object> main, Map<String, Object> ext, String dedupeKey) {
            this.bigId = bigId;
            this.main = main;
            this.ext = ext;
            this.dedupeKey = dedupeKey;
        }
    }

    /**
     * 映射一条 legacy payload 到 opt2 主表与 ext 表。
     *
     * @param type      事件来源类型
     * @param payload   原始报文 payload（legacy 字段名，大小写不敏感）
     * @param captureMs 业务采集时间（epoch 毫秒）
     * @param extSchemas 各 ext 表 TableSchema（用于按列类型转换 ext 值；无对应表时传 null）
     */
    public Row map(StateType type, Map<String, Object> payload, long captureMs,
                   Map<String, TableSchema> extSchemas) {
        return mapLower(type, lowerKeys(payload), captureMs, extSchemas);
    }

    /**
     * 映射一条<b>已全小写键</b>的 legacy payload（造数热路径用）。
     *
     * <p>批量造数每行都要过 {@code lowerKeys} 拷贝一份 40+ 键的 HashMap，
     * 2500 万行下是数亿次无用分配；模拟器 EventFactory 产出的字段名本就全小写
     * （除 BORDER_WEIGHING 的驼峰键），可直接跳过拷贝。</p>
     *
     * @param lower 键已小写的 payload（调用方保证不改写）
     */
    /**
     * 填充收费流水主表列（不含 big_id）。
     *
     * <p>批量造数热路径直接写入复用的 {@link Payload}，避免每行构造 LinkedHashMap
     * 及「Map → Payload」二次拷贝；实时链路与单测仍走 {@link #mapLower} 的 Map 版本。</p>
     */
    public void mapFeeFields(Map<String, Object> lower, Map<String, Object> m) {

        String vehicleplate = str(lower.get("vehicleplate"));
        m.put("transtime", ts(first(lower, "transtime", "transtimeunix")));
        m.put("entime", ts(first(lower, "entime", "entimeunix")));
        m.put("receivetime", ts(first(lower, "receivetime", "receivetimeunix")));
        m.put("lastgantrytime", ts(first(lower, "lastgantrytime", "lastgantrytimeunix")));
        m.put("load_time", ts(first(lower, "load_time", "loadtime")));
        m.put("gantry_id", dict.gantryByCode.get(str(first(lower, "gantryid", "gantrycode"))));
        m.put("gantry_type", i16(lower.get("gantrytype"), true));
        m.put("gantry_order_num", i32(lower.get("gantryordernum")));
        // legacy 收费流水的 entollstationid 对应 ods_szdn_toll.state_code/state_code_merge；
        // entollstationhex 仅 16 个在 ODS hex_code 中，作为兜底而不是首选
        Integer entryStationId = dict.tollByCode.get(str(lower.get("entollstationid")));
        if (entryStationId == null) {
            entryStationId = dict.tollByCode.get(str(lower.get("entollstationhex")));
        }
        m.put("entry_station_id", entryStationId);
        m.put("entry_lane_id", i16(lower.get("entolllaneid"), true));
        m.put("plate_color", plateColorOf(vehicleplate, lower.get("platecolorcode")));
        m.put("media_type", i16(lower.get("mediatype"), true));
        m.put("trade_type", i16(lower.get("tradetype"), true));
        m.put("trans_type", i16(lower.get("transtype"), true));
        m.put("service_type", i16(lower.get("servicetype"), true));
        m.put("axle_count", i16(lower.get("axlecount"), true));
        m.put("total_weight", i32Round(lower.get("totalweight")));
        m.put("obu_id", obuId(dict, lower));
        m.put("obu_sn", hexBytes(str(firstNonNull(lower, "obusn", "obu_sn"))));
        m.put("obu_mac", hexBytes(str(firstNonNull(lower, "obumac", "obu_mac"))));
        m.put("fee", i32Round(lower.get("fee")));
        m.put("pay_fee", i32Round(lower.get("payfee")));
        m.put("discount_fee", i32Round(lower.get("discountfee")));
        m.put("fee_mileage", i32Round(lower.get("feemileage")));
        m.put("path_fit_flag", i16(lower.get("pathfitflag"), true));
        m.put("match_status", i16(lower.get("matchstatus"), true));
        m.put("deal_status", i16(lower.get("dealstatus"), true));
        m.put("pass_state", i16(lower.get("passstate"), true));
        m.put("obu_pass_state", i16(lower.get("obupassstate"), true));
        m.put("trade_result", i16(lower.get("traderesult"), true));
        m.put("obu_trade_result", i16(lower.get("obutraderesult"), true));
        m.put("rate_fit_count", i16(lower.get("ratefitcount"), true));
        m.put("rate_version", dict.code("fee_rate_version", str(lower.get("rateversion"))));
        m.put("grade_level", i16(first(lower, "grade_level", "gradelevel"), true));
        m.put("plate", plate16(beforeUnderscore(vehicleplate != null ? vehicleplate : str(lower.get("platenumber")))));
        m.put("vehicle_class", i16(first(lower, "vehicleclass", "feevehicletype"), true));
        m.put("vehicle_type", i16(lower.get("vehicletype"), true));
        m.put("trans_fee", i32Round(lower.get("transfee")));
        m.put("terminal_no", hexBigint(lower.get("terminalno")));
        m.put("terminal_trans_no", hexBigint(lower.get("terminaltransno")));
        m.put("entry_lane_type", hexLaneType(lower.get("enlanetype")));
        m.put("cid", left(btrim(lower.get("cid")), 36));
    }

    public Row mapLower(StateType type, Map<String, Object> lower, long captureMs,
                        Map<String, TableSchema> extSchemas) {
        Map<String, Object> m = new LinkedHashMap<String, Object>(64);
        String dedupeKey = dedupeKeyOf(type, lower);
        long bigId = deterministicBigId(captureMs, type.name() + ":" + dedupeKey);
        m.put("big_id", bigId);
        String datauuid = uuidOrNull(lower.get("datauuid"));
        if (datauuid == null) {
            datauuid = deterministicUuid("datauuid:" + type.name() + ":" + dedupeKey, captureMs);
        }

        switch (type) {
            case GANTRY_CAPTURE:
                m.put("snapshottime", ts(first(lower, "snapshottime", "snapshottimeunix")));
                m.put("receivedtime", ts(first(lower, "receivedtime", "receivedtimeunix")));
                m.put("loadtime", ts(first(lower, "loadtime", "load_time")));
                m.put("lon", scaleCoord(l(lower.get("lon"))));
                m.put("lat", scaleCoord(l(lower.get("lat"))));
                m.put("device_ip", ip2int(lower.get("deviceip")));
                m.put("siteid", i16(lower.get("siteid"), true));
                m.put("gantry_id", dict.gantryByCode.get(str(lower.get("gantrycode"))));
                m.put("road_id", dict.roadByCode.get(str(lower.get("roadcode"))));
                m.put("section_id", dict.sectionByCode.get(str(lower.get("sectioncode"))));
                m.put("toll_id", dict.tollByCode.get(str(lower.get("tollcode"))));
                m.put("org_id", orgId(dict, str(lower.get("orgcode")), false));
                m.put("laneid", i16(lower.get("laneid"), true));
                m.put("plate_color", i16(lower.get("platecolorcode"), true));
                m.put("plate_type", i16(lower.get("platetypecode"), true));
                m.put("plate_confidence", i16(lower.get("plateconfidence"), true));
                m.put("car_brand", dict.code("car_brand", str(lower.get("carbrand"))));
                m.put("car_color", i16(lower.get("carcolorcode"), true));
                m.put("car_type", i16(lower.get("cartypecode"), true));
                m.put("direction", i16(lower.get("direction"), true));
                m.put("gradelevel", i16(first(lower, "gradelevel", "grade_level"), true));
                m.put("datasource", dict.code("datasource", str(lower.get("datasource"))));
                m.put("cameratype", dict.code("cameratype", str(lower.get("cameratype"))));
                m.put("plate", plate16(str(lower.get("platenumber"))));
                m.put("datauuid", datauuid);
                m.put("snap_picture_path", left(lower.get("snappicturepath"), 512));
                break;
            case PROV_CAPTURE: {
                m.put("headcapturetime", ts(first(lower, "headcapturetime", "headcapturetimeunix")));
                m.put("sidecapturetime", ts(first(lower, "sidecapturetime", "sidecapturetimeunix")));
                m.put("tailcapturetime", ts(first(lower, "tailcapturetime", "tailcapturetimeunix")));
                m.put("uploadtime", ts(first(lower, "uploadtime", "uploadtimeunix")));
                m.put("loadtime", ts(first(lower, "loadtime", "load_time")));
                Integer ip = ip2int(lower.get("deviceip"));
                Integer gid = dict.gantryByCode.get(str(lower.get("gantryid")));
                if (gid == null && ip != null) {
                    gid = dict.gantryByIp.get(ip);
                }
                int[] coords = gid == null ? null : dict.gantryLonLat.get(gid);
                m.put("lon", coords != null ? coords[0] : scaleCoord(l(lower.get("lon"))));
                m.put("lat", coords != null ? coords[1] : scaleCoord(l(lower.get("lat"))));
                m.put("device_ip", ip);
                m.put("siteid", i16(lower.get("siteid"), false));
                m.put("gantry_id", gid);
                m.put("plate_color", i16(lower.get("platecolorcode"), true));
                m.put("tail_plate_color", i16(lower.get("tailplatecolorcode"), true));
                m.put("speed", i16(lower.get("speed"), true));
                m.put("car_model_code", i16(lower.get("carmodelscode"), true));
                m.put("car_class", null); // 003 固定 NULL::smallint
                m.put("axle_count", i16(lower.get("axlecount"), true));
                m.put("car_weight", i16(lower.get("carweight"), true));
                m.put("car_length", i16(lower.get("carlength"), true));
                m.put("car_height", i16(lower.get("carhight"), true));
                m.put("wheel_base", i16(lower.get("wheelbase"), true));
                m.put("wheel_count", i16(lower.get("wheelcount"), true));
                m.put("head_lane", i16(lower.get("headlanecode"), true));
                m.put("tail_lane", i16(lower.get("taillanecode"), true));
                m.put("side_lane", i16(lower.get("sidelanecode"), true));
                m.put("head_direction", i16(lower.get("headdrivingdirectioncode"), true));
                m.put("side_direction", i16(lower.get("sidedrivingdirectioncode"), true));
                m.put("datasource", dict.code("datasource", str(lower.get("datasource"))));
                m.put("result_type", dict.code("result_type", str(lower.get("resulttype"))));
                m.put("cover", dict.code("cover", str(lower.get("cover"))));
                m.put("env_state", dict.code("env_state", str(lower.get("envstate"))));
                m.put("avg_authority", i16(lower.get("averageauthoritative"), true));
                m.put("first_authority", i16(lower.get("firstauthoritative"), true));
                m.put("grade_level", i16(first(lower, "gradelevel", "grade_level"), true));
                m.put("plate", plate16(str(lower.get("platenumber"))));
                m.put("tail_plate", plate16(str(lower.get("tailplatenumber"))));
                m.put("guid", guidUuid(lower.get("guid"), dedupeKey, captureMs));
                m.put("datauuid", datauuid);
                m.put("special_vehicle", i16(lower.get("specialvehicle"), true));
                m.put("side_scene_type", i16(lower.get("sidescenetypecode"), true));
                m.put("head_scene_type", i16(lower.get("headscenetypecode"), true));
                m.put("head_image", left(lower.get("headimage"), 256));
                m.put("plate_image", left(lower.get("plateimage"), 256));
                m.put("side_image", left(lower.get("sideimage"), 256));
                break;
            }
            case STATION_CAPTURE:
                m.put("snapshottime", ts(first(lower, "snapshottime", "snapshottimeunix")));
                m.put("receivedtime", ts(first(lower, "receivedtime", "receivedtimeunix")));
                m.put("loadtime", ts(first(lower, "loadtime", "load_time")));
                m.put("toll_id", dict.tollByCode.get(str(lower.get("tollcode"))));
                m.put("org_id", orgId(dict, str(lower.get("orgcode")), true));
                m.put("device_ip", ip2int(lower.get("deviceip")));
                m.put("siteid", i16(lower.get("siteid"), true));
                m.put("laneid", i16(lower.get("laneid"), true));
                m.put("plate_color", i16(lower.get("platecolorcode"), true));
                m.put("plate_type", i16(lower.get("platetypecode"), true));
                m.put("plate_confidence", i16(lower.get("plateconfidence"), true));
                m.put("car_brand", dict.code("car_brand", str(lower.get("carbrand"))));
                m.put("car_color", i16(lower.get("carcolorcode"), true));
                m.put("car_type", i16(lower.get("cartypecode"), true));
                m.put("cardirection", i16(lower.get("cardirectioncode"), true));
                m.put("maindirection", i16(lower.get("maindirection"), true));
                m.put("datasource", dict.code("datasource", str(lower.get("datasource"))));
                m.put("cameratype", dict.code("cameratype", str(lower.get("cameratype"))));
                m.put("gradelevel", i16(first(lower, "gradelevel", "grade_level"), true));
                m.put("plate", plate16(str(lower.get("platenumber"))));
                m.put("datauuid", datauuid);
                m.put("snap_picture_path", left(lower.get("snappicturepath"), 512));
                break;
            case FEE_RECORD:
                mapFeeFields(lower, m);
                break;
            case FEE_STATION_ENTER:
                m.put("entime", ts(first(lower, "entime", "entimeunix")));
                m.put("receivetime", ts(first(lower, "receivetime", "receivetimeunix")));
                m.put("load_time", ts(first(lower, "load_time", "loadtime")));
                m.put("entry_station_id", dict.tollByCode.get(str(lower.get("entollstationid"))));
                m.put("entry_lane_id", laneTail(lower.get("entolllaneid")));
                m.put("vehicle_class", i16(lower.get("vehicleclass"), true));
                m.put("vehicle_type", i16(lower.get("vehicletype"), true));
                m.put("axle_count", i16(first(lower, "enaxlecount", "axlecount"), true));
                m.put("en_weight", i32Round(lower.get("enweight")));
                m.put("trans_fee", i32Round(lower.get("transfee")));
                m.put("media_type", i16(lower.get("mediatype"), true));
                m.put("lane_type", i16(lower.get("lanetype"), true));
                m.put("trans_type", i16(lower.get("transtype"), true));
                m.put("oper_id", i32Strict(lower.get("operid")));
                m.put("shift", i16(lower.get("shift"), true));
                m.put("grade_level", i16(first(lower, "grade_level", "gradelevel"), true));
                m.put("terminal_no", hexBigint(lower.get("terminalno")));
                m.put("terminal_trans_no", hexBigint(lower.get("terminaltransno")));
                m.put("plate", plate16(beforeUnderscore(str(firstNonNull(lower,
                        "identifyvehicleid", "vehicleid", "envehicleid", "platenumber")))));
                m.put("cid", left(btrim(str(lower.get("cid"))), 36));
                break;
            case FEE_STATION_EXIT:
                m.put("entime", ts(first(lower, "entime", "entimeunix")));
                m.put("extime", ts(first(lower, "extime", "extimeunix")));
                m.put("receivetime", ts(first(lower, "receivetime", "receivetimeunix")));
                m.put("load_time", ts(first(lower, "load_time", "loadtime")));
                m.put("entry_station_id", dict.tollByCode.get(str(lower.get("entollstationid"))));
                m.put("entry_lane_id", laneTail(lower.get("entolllaneid")));
                m.put("exit_station_id", dict.tollByCode.get(str(lower.get("extollstationid"))));
                m.put("exit_lane_id", laneTail(lower.get("extolllaneid")));
                m.put("vehicle_class", i16(first(lower, "exvehicleclass", "vehicleclass"), true));
                m.put("vehicle_type", i16(first(lower, "exvehicletype", "vehicletype"), true));
                m.put("axle_count", i16(lower.get("axlecount"), true));
                m.put("en_weight", i32Round(lower.get("enweight")));
                m.put("ex_weight", i32Round(lower.get("exweight")));
                m.put("fee", i32Round(lower.get("fee")));
                m.put("pay_fee", i32Round(lower.get("payfee")));
                m.put("trans_fee", i32Round(lower.get("transfee")));
                m.put("discount_fee", i32Round(lower.get("discountfee")));
                m.put("fee_mileage", i32Round(lower.get("feemileage")));
                m.put("fee_rate", feerate(lower.get("feerate")));
                m.put("media_type", i16(lower.get("mediatype"), true));
                m.put("lane_type", i16(lower.get("lanetype"), true));
                m.put("trans_type", i16(lower.get("transtype"), true));
                m.put("trans_pay_type", i16(lower.get("transpaytype"), true));
                m.put("oper_id", i32Strict(lower.get("operid")));
                m.put("shift", i16(lower.get("shift"), true));
                m.put("grade_level", i16(first(lower, "grade_level", "gradelevel"), true));
                m.put("province_count", i16(lower.get("provincecount"), true));
                m.put("prov_trans_count", i16(lower.get("provtranscount"), true));
                m.put("terminal_no", hexBigint(lower.get("terminalno")));
                m.put("terminal_trans_no", hexBigint(lower.get("terminaltransno")));
                m.put("plate", plate16(beforeUnderscore(str(firstNonNull(lower,
                        "exvehicleid", "envehicleid", "identifyvehicleid", "platenumber")))));
                m.put("en_axle_count", i16(lower.get("enaxlecount"), true));
                m.put("obu_id", obuId(dict, lower));
                m.put("obu_sn", hexBytes(str(firstNonNull(lower, "obusn", "obu_sn"))));
                m.put("obu_mac", hexBytes(str(firstNonNull(lower, "obumac", "obu_mac"))));
                m.put("cid", left(btrim(str(lower.get("cid"))), 36));
                break;
            case BORDER_WEIGHING:
                m.put("datauuid", datauuid);
                m.put("check_time", ts(first(lower, "checktime", "checktimeunix")));
                m.put("load_time", ts(first(lower, "load_time", "loadtime")));
                m.put("site_id", i16(lower.get("siteid"), false));
                m.put("location_id", weightLocation(dict, str(lower.get("location"))));
                m.put("lane_no", i16(first(lower, "driveno", "laneno"), true));
                m.put("plate_color", i16(lower.get("platecolorcode"), true));
                m.put("plate_type", i16(lower.get("platetypecode"), true));
                m.put("vehicle_color", dict.code("vehicle_color", str(lower.get("vehiclecolorcode"))));
                m.put("vehicle_type", dict.code("vehicle_type", str(lower.get("vehicletypecode"))));
                m.put("vehicle_speed", i16(lower.get("vehiclespeed"), true));
                m.put("is_overweight", bool(lower.get("isoverweight")));
                m.put("axle_num", i16(lower.get("axlenum"), true));
                m.put("over_weight", i32Round(lower.get("overweight")));
                m.put("vehicle_weight", i32Round(lower.get("vehicleweight")));
                m.put("limit_weight", i32Round(lower.get("limitweight")));
                m.put("axle_model", i16(lower.get("axlemodel"), true));
                m.put("load_rate", loadRate(lower.get("loadrate")));
                m.put("grade_level", i16(first(lower, "grade_level", "gradelevel"), true));
                m.put("data_source", dict.code("datasource", str(lower.get("datasource"))));
                m.put("data_type", dict.code("data_type", str(lower.get("datatype"))));
                m.put("plate", weightPlate(first(lower, "platenumber", "plateno")));
                m.put("axle_weights_bin", encodeAxleWeights(first(lower, "axlearray")));
                m.put("weighing_images", jsonbValue(first(lower, "weighingimagesarry", "weighingimages")));
                break;
            case SERVICE_AREA_CAPTURE:
                m.put("crosstime", ts(first(lower, "crosstime", "crosstimeunix")));
                m.put("load_time", ts(first(lower, "load_time", "loadtime")));
                m.put("vehicle_brand", i16(lower.get("vehiclebrand"), true));
                m.put("roll_vehicle_type", i16(lower.get("rollvehicletype"), true));
                m.put("direction", i16(lower.get("direction"), true));
                m.put("plate_type", i16(lower.get("platetype"), true));
                m.put("danger_mark", i16(lower.get("dangermark"), true));
                m.put("axle_count", i16(first(lower, "axlecount", "axlenum"), true));
                m.put("device_id", i16Strict(lower.get("deviceid")));
                m.put("ip_address", ip2int(lower.get("deviceip")));
                m.put("service_id", serviceId(dict, lower));
                m.put("vehicle_type", i16(first(lower, "vehicletype", "vehicletypecode"), true));
                m.put("grade_level", i16(first(lower, "grade_level", "gradelevel"), true));
                m.put("plate", plate16(str(first(lower, "plateno", "platenumber", "plate"))));
                m.put("datauuid", datauuid);
                break;
            default:
                throw new IllegalArgumentException("不支持的 StateType: " + type);
        }

        String extTable = extTableOf(type);
        Map<String, Object> ext = null;
        if (extTable != null && extSchemas != null) {
            TableSchema extSchema = extSchemas.get(extTable);
            if (extSchema != null) {
                ext = buildExt(extTable, bigId, lower, extSchema);
            }
        }
        return new Row(bigId, m, ext, dedupeKey);
    }

    /** ext 表名（无 ext 的来源返回 null）。 */
    public static String extTableOf(StateType type) {
        switch (type) {
            case PROV_CAPTURE:
                return "ods_rt_szdn_snapshot_flow_provcapture_addcode_ext";
            case FEE_RECORD:
                return "ods_lwzxsfsj_fee_records_01_ext";
            case FEE_STATION_ENTER:
                return "ods_lwzxsfsj_fee_station_enter_01_ext";
            case FEE_STATION_EXIT:
                return "ods_lwzxsfsj_fee_station_exit_01_ext";
            default:
                return null;
        }
    }

    private Map<String, Object> buildExt(String extTable, long bigId, Map<String, Object> lower,
                                         TableSchema extSchema) {
        Map<String, String> sources = Opt2ExtMappings.EXT_SOURCES.get(extTable);
        Map<String, Object> out = new LinkedHashMap<String, Object>();
        out.put("big_id", bigId);
        boolean any = false;
        for (TableSchema.Column col : extSchema.getColumns()) {
            if ("big_id".equalsIgnoreCase(col.getName())) {
                continue;
            }
            String legacyKey = sources == null ? null : sources.get(col.getName());
            Object raw = legacyKey == null ? null : lower.get(legacyKey.toLowerCase(Locale.ROOT));
            Object val = extValue(col.getDataType(), raw);
            out.put(col.getName(), val);
            if (val != null) {
                any = true;
            }
        }
        return any ? out : null;
    }

    private static Object extValue(String dataType, Object raw) {
        if (raw == null) {
            return null;
        }
        String t = dataType.toLowerCase(Locale.ROOT);
        if (t.contains("smallint")) {
            return i16(raw, true);
        }
        if (t.contains("bigint")) {
            BigDecimal bd = decimal(raw);
            try {
                return bd == null ? null : bd.setScale(0, RoundingMode.HALF_UP).longValueExact();
            } catch (ArithmeticException e) {
                return null;
            }
        }
        if (t.contains("integer")) {
            return i32Round(raw);
        }
        if (t.equals("boolean")) {
            return bool(raw);
        }
        if (t.equals("jsonb") || t.equals("json")) {
            return jsonbValue(raw);
        }
        if (t.contains("bytea")) {
            return raw instanceof byte[] ? raw : null;
        }
        return raw.toString();
    }

    /** 构造 opt2 ods_raw_event_archive 一行（14 列）。 */
    public Map<String, Object> archiveRow(StateType type, Map<String, Object> payload, long captureMs,
                                         long ingestMs, String topic, int partition, long offset,
                                         String eventLocationCode, String eventId) {
        Map<String, Object> a = new LinkedHashMap<String, Object>();
        String rawJson = Json.write(payload);
        a.put("big_id", deterministicBigId(ingestMs, "archive:" + eventId));
        a.put("capture_time", ts(captureMs));
        a.put("ingest_time", ts(ingestMs));
        a.put("created_at", ts(ingestMs));
        a.put("kafka_offset", offset);
        Integer locId = resolveLocationId(dict, eventLocationCode);
        a.put("location_code", locId);
        a.put("state_type", stateIndexOf(type));
        Integer srcCode = dict.archiveSourceCodes.get(type.table());
        if (srcCode == null) {
            for (int i = 0; i < SOURCE_TABLES.length; i++) {
                if (SOURCE_TABLES[i].equals(type.table())) {
                    srcCode = i + 1;
                    break;
                }
            }
        }
        a.put("source_table", srcCode != null ? srcCode : 1);
        String topicKey = topic == null ? "device-raw-data" : topic;
        Integer topicCode = dict.archiveTopicCodes.get(topicKey);
        a.put("kafka_topic", topicCode != null ? topicCode : 1);
        a.put("payload_codec", (short) 1); // 1 = zlib
        a.put("kafka_partition", (short) partition);
        Map<String, Object> lowerPayload = lowerKeys(payload);
        a.put("plate_raw", left(first(lowerPayload, "platenumber", "plateno", "vehicleplate", "plate"), 16));
        a.put("payload_z", deflate(rawJson.getBytes(StandardCharsets.UTF_8)));
        UUID eid = UuidV7.fromSeed(captureMs, "archive:" + eventId);
        a.put("event_id", eid.toString());
        return a;
    }

    /** 解析位置字符串为 zdata_location_dict.id（兼容 gantry:/station:/bwlocation: 等前缀）。 */
    public static Integer resolveLocationId(Dictionaries dict, String locationRef) {
        if (locationRef == null || locationRef.trim().isEmpty()) {
            return null;
        }
        String s = locationRef.trim();
        if (dict.locByCode.containsKey(s)) {
            return dict.locByCode.get(s);
        }
        int colon = s.indexOf(':');
        if (colon >= 0) {
            String tail = s.substring(colon + 1);
            if (dict.locByCode.containsKey(tail)) {
                return dict.locByCode.get(tail);
            }
            if (dict.locByName.containsKey(tail)) {
                return dict.locByName.get(tail);
            }
        }
        return dict.locByName.get(s);
    }

    public static int stateIndexOf(StateType type) {
        switch (type) {
            case FEE_RECORD:
            case FEE_STATION_ENTER:
            case FEE_STATION_EXIT:
                return 0;
            case GANTRY_CAPTURE:
                return 1;
            case STATION_CAPTURE:
                return 2;
            case PROV_CAPTURE:
                return 3;
            case BORDER_WEIGHING:
                return 4;
            case SERVICE_AREA_CAPTURE:
                return 5;
            default:
                return 1;
        }
    }

    // ------------------------------------------------------------------
    // 辅助转换
    // ------------------------------------------------------------------

    /** 由业务时间与去重键构造确定性雪花形态 big_id（同毫秒重放幂等，无跨实例冲突）。 */
    public static long deterministicBigId(long eventMs, String key) {
        long h = 0xcbf29ce484222325L;
        for (int i = 0; i < key.length(); i++) {
            h ^= key.charAt(i);
            h *= 0x100000001b3L;
        }
        // SplitMix64 终混合：原实现只做一次 xor-shift*常数，低位 22 bit 对雪花形态的
        // 顺序 key（FEE_RECORD:id:<递增 big_id>）分布有偏，同秒多事件时 big_id 冲突被
        // ON CONFLICT(big_id) DO NOTHING 静默吞掉（实测 1 万轨迹约 180 条缴费流水丢失）。
        h ^= h >>> 30;
        h *= 0xbf58476d1ce4e5b9L;
        h ^= h >>> 27;
        h *= 0x94d049bb133111ebL;
        h ^= h >>> 31;
        long t = eventMs - 1_704_067_200_000L; // 2024-01-01 epoch，与 SnowflakeIdGenerator 一致
        if (t < 0) {
            t = 0;
        }
        return ((t & ((1L << 41) - 1)) << 22) | (h & 0x3FFFFFL);
    }

    public static byte[] deflate(byte[] data) {
        Deflater def = new Deflater(Deflater.DEFAULT_COMPRESSION);
        try {
            def.setInput(data);
            def.finish();
            ByteArrayOutputStream bos = new ByteArrayOutputStream(Math.max(64, data.length / 3));
            byte[] buf = new byte[1024];
            while (!def.finished()) {
                int n = def.deflate(buf);
                bos.write(buf, 0, n);
            }
            return bos.toByteArray();
        } finally {
            def.end();
        }
    }

    public static byte[] inflate(byte[] compressed) throws java.io.IOException {
        java.util.zip.Inflater inf = new java.util.zip.Inflater();
        try {
            inf.setInput(compressed);
            ByteArrayOutputStream bos = new ByteArrayOutputStream();
            byte[] buf = new byte[1024];
            while (!inf.finished()) {
                int n = inf.inflate(buf);
                if (n == 0) {
                    if (inf.needsInput() || inf.needsDictionary()) {
                        break;
                    }
                }
                bos.write(buf, 0, n);
            }
            return bos.toByteArray();
        } catch (java.util.zip.DataFormatException e) {
            throw new java.io.IOException("zlib inflate failed", e);
        } finally {
            inf.end();
        }
    }

    /** 轴重 JSON 数组 → bytea（byte0=根数，后续每轴 uint16 大端 axleInfo，与迁移一致）。 */
    public static byte[] encodeAxleWeights(Object raw) {
        if (raw == null) {
            return null;
        }
        try {
            JsonNode arr = raw instanceof String ? Json.readTree((String) raw) : Json.mapper().valueToTree(raw);
            if (arr == null || !arr.isArray()) {
                return null;
            }
            ByteBuffer buf = ByteBuffer.allocate(1 + arr.size() * 2).order(ByteOrder.BIG_ENDIAN);
            buf.put((byte) (arr.size() & 0xFF));
            for (JsonNode el : arr) {
                int w = el.path("axleInfo").asInt(-1);
                if (w < 0 || w > 65535) {
                    return null;
                }
                buf.putShort((short) w);
            }
            return buf.array();
        } catch (Exception e) {
            return null;
        }
    }

    private static String jsonbValue(Object raw) {
        if (raw == null) {
            return null;
        }
        try {
            if (raw instanceof Map || raw instanceof List) {
                return Json.write(raw);
            }
            String s = raw.toString().trim();
            if (s.isEmpty()) {
                return null;
            }
            Json.readTree(s); // 校验合法 JSON
            return s;
        } catch (Exception e) {
            return null;
        }
    }

    private static String dedupeKeyOf(StateType type, Map<String, Object> lower) {
        Object legacyId = first(lower, "big_id", "id", "datauuid");
        String plate = str(first(lower, "platenumber", "vehicleplate", "identifyvehicleid", "exvehicleid", "envehicleid", "plateno"));
        Object time = first(lower, "transtime", "entime", "extime", "snapshottime", "headcapturetime", "checktime", "crosstime");
        if (legacyId != null && !legacyId.toString().trim().isEmpty()) {
            return "id:" + legacyId.toString().trim();
        }
        return String.valueOf(plate) + "|" + String.valueOf(time) + "|" + type.name();
    }

    private static Map<String, Object> lowerKeys(Map<String, Object> payload) {
        if (payload == null || payload.isEmpty()) {
            return new HashMap<String, Object>();
        }
        // 快路径：绝大多数模拟器/现网报文键已全小写，无需拷贝 40+ 键 HashMap
        boolean allLower = true;
        for (String k : payload.keySet()) {
            if (k != null && hasAsciiUpper(k)) {
                allLower = false;
                break;
            }
        }
        if (allLower) {
            return payload;
        }
        Map<String, Object> out = new HashMap<String, Object>((int) (payload.size() / 0.75f) + 1);
        for (Map.Entry<String, Object> e : payload.entrySet()) {
            String k = e.getKey();
            if (k != null) {
                out.put(hasAsciiUpper(k) ? k.toLowerCase(Locale.ROOT) : k, e.getValue());
            }
        }
        return out;
    }

    private static boolean hasAsciiUpper(String s) {
        for (int i = 0, n = s.length(); i < n; i++) {
            char c = s.charAt(i);
            if (c >= 'A' && c <= 'Z') {
                return true;
            }
        }
        return false;
    }

    private static boolean isAsciiDigits(String s) {
        if (s.isEmpty()) {
            return false;
        }
        for (int i = 0, n = s.length(); i < n; i++) {
            char c = s.charAt(i);
            if (c < '0' || c > '9') {
                return false;
            }
        }
        return true;
    }

    private static boolean isHex32(String s) {
        if (s.length() != 32) {
            return false;
        }
        for (int i = 0; i < 32; i++) {
            char c = s.charAt(i);
            boolean ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
            if (!ok) {
                return false;
            }
        }
        return true;
    }

    private static Object first(Map<String, Object> lower, String... keys) {
        for (String k : keys) {
            Object v = lower.get(k);
            if (v != null) {
                return v;
            }
        }
        return null;
    }

    private static Object firstNonNull(Map<String, Object> lower, String... keys) {
        for (String k : keys) {
            Object v = lower.get(k);
            if (v != null && !v.toString().trim().isEmpty()) {
                return v;
            }
        }
        return null;
    }

    private static String str(Object v) {
        return v == null ? null : v.toString();
    }

    private static Object btrim(Object v) {
        return v == null ? null : v.toString().trim();
    }

    private static String beforeUnderscore(String s) {
        if (s == null) {
            return null;
        }
        int i = s.indexOf('_');
        return i >= 0 ? s.substring(0, i) : s;
    }

    private static String plate16(String s) {
        if (s == null) {
            return null;
        }
        s = s.trim();
        return s.isEmpty() ? null : (s.length() > 16 ? s.substring(0, 16) : s);
    }

    private static String weightPlate(Object v) {
        String s = str(v);
        if (s == null) {
            return null;
        }
        s = s.trim();
        return PLATE_RE.matcher(s).matches() ? s : null;
    }

    private static String left(Object v, int max) {
        if (v == null) {
            return null;
        }
        String s = v.toString();
        return s.length() > max ? s.substring(0, max) : s;
    }

    private static String guidUuid(Object raw, String dedupeKey, long captureMs) {
        String s = str(raw);
        if (s != null) {
            int p = s.indexOf('_');
            String tail = p >= 0 ? s.substring(p + 1) : s;
            String hex = tail.replace("-", "").trim();
            if (isHex32(hex)) {
                return hex.substring(0, 8) + "-" + hex.substring(8, 12) + "-" + hex.substring(12, 16)
                        + "-" + hex.substring(16, 20) + "-" + hex.substring(20);
            }
            if (UUID_RE.matcher(s).matches()) {
                return s;
            }
        }
        return deterministicUuid("guid:" + dedupeKey, captureMs);
    }

    private static String uuidOrNull(Object v) {
        if (v == null) {
            return null;
        }
        String s = v.toString().trim();
        return UUID_RE.matcher(s).matches() ? s.toLowerCase(Locale.ROOT) : null;
    }

    /**
     * payload 缺少 uuid 时的兜底生成：使用 UUIDv7 并以事件毫秒时间为前缀。
     * seed 仅用于保持方法语义（不再用 MD5 折叠为 UUIDv3），唯一性由 UuidV7 保证。
     */
    private static String deterministicUuid(String seed, long epochMillis) {
        return UuidV7.fromSeed(epochMillis, seed).toString();
    }

    private static Integer orgId(Dictionaries dict, String orgCode, boolean lpad9) {
        if (orgCode == null) {
            return null;
        }
        String code = orgCode.trim();
        Integer id = dict.orgByCode.get(code);
        boolean digits = isAsciiDigits(code);
        if (id == null && digits && code.length() < 9) {
            StringBuilder sb = new StringBuilder(9);
            for (int i = code.length(); i < 9; i++) {
                sb.append('0');
            }
            id = dict.orgByCode.get(sb.append(code).toString());
        }
        if (id == null && digits) {
            try {
                id = dict.orgById.get(Integer.valueOf(code));
            } catch (NumberFormatException ignored) {
                // 超范围忽略
            }
        }
        return id;
    }

    private static byte[] hexBytes(String s) {
        if (s == null) {
            return null;
        }
        String h = s.trim();
        int n = h.length();
        if ((n & 1) != 0) {
            return null;
        }
        byte[] out = new byte[n / 2];
        for (int i = 0; i < out.length; i++) {
            int hi = hexNibble(h.charAt(i * 2));
            int lo = hexNibble(h.charAt(i * 2 + 1));
            if ((hi | lo) < 0) {
                return null;
            }
            out[i] = (byte) ((hi << 4) | lo);
        }
        return out;
    }

    private static int hexNibble(char c) {
        if (c >= '0' && c <= '9') return c - '0';
        if (c >= 'a' && c <= 'f') return c - 'a' + 10;
        if (c >= 'A' && c <= 'F') return c - 'A' + 10;
        return -1;
    }

    private static Integer obuId(Dictionaries dict, Map<String, Object> lower) {
        String sn = str(firstNonNull(lower, "obusn", "obu_sn"));
        Integer id = sn == null ? null : dict.obuBySn.get(sn);
        if (id == null) {
            id = i32(lower.get("obu_id"));
            if (id != null) {
                id = dict.obuById.get(id);
            }
        }
        return id;
    }

    private static Integer serviceId(Dictionaries dict, Map<String, Object> lower) {
        Integer id = dict.serviceByCode.get(str(first(lower, "servicecode", "service_code")));
        if (id == null) {
            Integer ip = ip2int(lower.get("deviceip"));
            id = ip == null ? null : dict.serviceByIp.get(ip);
        }
        if (id == null) {
            id = i32(first(lower, "serviceid", "service_id"));
        }
        return id;
    }

    private static Integer weightLocation(Dictionaries dict, String location) {
        if (location == null || location.trim().isEmpty()) {
            return null;
        }
        String s = location.trim();
        Integer id = dict.locByName.get(s);
        if (id != null) {
            return id;
        }
        id = dict.locByCode.get("bwlocation:" + s);
        return id != null ? id : dict.locByCode.get(s);
    }

    private static Integer plateColorOf(String vehicleplate, Object fallback) {
        if (vehicleplate != null) {
            int us = vehicleplate.indexOf('_');
            if (us >= 0 && us + 1 < vehicleplate.length()) {
                int len = vehicleplate.length();
                int i = us + 1;
                while (i < len && vehicleplate.charAt(i) <= ' ') {
                    i++;
                }
                int end = len;
                while (end > i && vehicleplate.charAt(end - 1) <= ' ') {
                    end--;
                }
                if (end > i) {
                    int value = 0;
                    boolean ok = true;
                    for (int k = i; k < end; k++) {
                        char c = vehicleplate.charAt(k);
                        if (c < '0' || c > '9') {
                            ok = false;
                            break;
                        }
                        value = value * 10 + (c - '0');
                        if (value > 2147483647L) {
                            ok = false;
                            break;
                        }
                    }
                    if (ok) {
                        return Integer.valueOf(value);
                    }
                }
            }
        }
        return i32(fallback);
    }

    private static Integer laneTail(Object v) {
        if (v == null) {
            return null;
        }
        String s = v.toString().trim();
        Matcher m = LANE_TAIL2.matcher(s);
        if (m.find()) {
            return Integer.valueOf(m.group(1));
        }
        Matcher m2 = LANE_TAIL.matcher(s);
        return m2.find() ? Integer.valueOf(m2.group(1)) : null;
    }

    private static Integer hexLaneType(Object v) {
        if (v == null) {
            return null;
        }
        String s = v.toString().trim();
        int len = s.length();
        if (len == 0 || len > 2) {
            return null;
        }
        int value = 0;
        for (int i = 0; i < len; i++) {
            int d = Character.digit(s.charAt(i), 16);
            if (d < 0) {
                return null;
            }
            value = (value << 4) | d;
        }
        return Integer.valueOf(value);
    }

    private static Integer feerate(Object v) {
        BigDecimal bd = decimal(v);
        return bd == null ? null : bd.multiply(new BigDecimal(10000)).setScale(0, RoundingMode.HALF_UP).intValue();
    }

    private static Integer loadRate(Object v) {
        BigDecimal bd = decimal(v);
        return bd == null ? null : bd.multiply(new BigDecimal(10000)).setScale(0, RoundingMode.HALF_UP).intValue();
    }

    private static Integer scaleCoord(Double v) {
        if (v == null) {
            return null;
        }
        if (Math.abs(v) > 1000D) {
            return v.intValue(); // 上游已是 ×1e6 整数坐标
        }
        return BigDecimal.valueOf(v).setScale(6, RoundingMode.HALF_UP)
                .movePointRight(6).intValue();
    }

    private static Integer parseCoord(String v) {
        if (v == null || v.trim().isEmpty()) {
            return null;
        }
        try {
            return scaleCoord(Double.parseDouble(v.trim()));
        } catch (NumberFormatException e) {
            return null;
        }
    }

    private static void putIfAbsent(Map<String, Integer> map, String key, int value) {
        if (key != null && !key.trim().isEmpty()) {
            map.putIfAbsent(key.trim(), value);
        }
    }

    private static Double l(Object v) {
        if (v == null) {
            return null;
        }
        if (v instanceof Number) {
            return ((Number) v).doubleValue();
        }
        try {
            String s = v.toString().trim();
            // 已是整数放大的坐标（绝对值 > 1000）不再乘 1e6
            return Double.parseDouble(s);
        } catch (NumberFormatException e) {
            return null;
        }
    }

    private static Integer ip2int(Object v) {
        if (v == null) {
            return null;
        }
        if (v instanceof Number) {
            return ((Number) v).intValue();
        }
        String s = v.toString().trim();
        if (!IP_RE.matcher(s).matches()) {
            return null;
        }
        String[] parts = s.split("\\.");
        long total = 0L;
        for (String part : parts) {
            long p = Long.parseLong(part);
            if (p > 255) {
                return null;
            }
            total = total * 256L + p;
        }
        return (int) (total >= 2147483648L ? total - 4294967296L : total);
    }

    private static Long hexBigint(Object v) {
        if (v == null) {
            return null;
        }
        String s = v.toString().trim();
        int len = s.length();
        if (len == 0 || len > 12) {
            return null;
        }
        long value = 0L;
        for (int i = 0; i < len; i++) {
            int d = Character.digit(s.charAt(i), 16);
            if (d < 0) {
                return null;
            }
            value = (value << 4) | d;
        }
        return Long.valueOf(value);
    }

    private static BigDecimal decimal(Object v) {
        if (v == null) {
            return null;
        }
        if (v instanceof BigDecimal) {
            return (BigDecimal) v;
        }
        String s = v.toString().trim();
        if (s.isEmpty()) {
            return null;
        }
        try {
            return new BigDecimal(s);
        } catch (NumberFormatException e) {
            return null;
        }
    }

    private static Short i16(Object v, boolean strict) {
        Integer i = strict ? i32Strict(v) : i32Round(v);
        if (i == null || i < Short.MIN_VALUE || i > Short.MAX_VALUE) {
            return null;
        }
        return i.shortValue();
    }

    private static Integer i16Strict(Object v) {
        Short s = i16(v, true);
        return s == null ? null : s.intValue();
    }

    private static Integer i32Strict(Object v) {
        if (v == null) {
            return null;
        }
        if (v instanceof Integer || v instanceof Short || v instanceof Byte) {
            return Integer.valueOf(((Number) v).intValue());
        }
        if (v instanceof Long) {
            long l = ((Long) v).longValue();
            return l < Integer.MIN_VALUE || l > Integer.MAX_VALUE ? null : Integer.valueOf((int) l);
        }
        String s = v.toString();
        int len = s.length();
        int i = 0;
        while (i < len && s.charAt(i) <= ' ') {
            i++;
        }
        while (len > i && s.charAt(len - 1) <= ' ') {
            len--;
        }
        if (i >= len) {
            return null;
        }
        boolean negative = false;
        if (s.charAt(i) == '-') {
            negative = true;
            i++;
            if (i >= len) {
                return null;
            }
        }
        long value = 0L;
        for (; i < len; i++) {
            char c = s.charAt(i);
            if (c < '0' || c > '9') {
                return null;
            }
            value = value * 10L + (c - '0');
            if (value > 2147483648L) {
                return null;
            }
        }
        if (negative) {
            return value > 2147483648L ? null : Integer.valueOf((int) -value);
        }
        return value > 2147483647L ? null : Integer.valueOf((int) value);
    }

    private static Integer i32(Object v) {
        return i32Round(v);
    }

    private static Integer i32Round(Object v) {
        if (v == null) {
            return null;
        }
        if (v instanceof Integer || v instanceof Short || v instanceof Byte) {
            return Integer.valueOf(((Number) v).intValue());
        }
        if (v instanceof Long) {
            long l = ((Long) v).longValue();
            return l < Integer.MIN_VALUE || l > Integer.MAX_VALUE ? null : Integer.valueOf((int) l);
        }
        if (v instanceof Number) {
            double d = ((Number) v).doubleValue();
            if (Double.isNaN(d) || Double.isInfinite(d)) {
                return null;
            }
            double r = d >= 0D ? Math.floor(d + 0.5D) : Math.ceil(d - 0.5D);
            if (r > Integer.MAX_VALUE || r < Integer.MIN_VALUE) {
                return null;
            }
            return Integer.valueOf((int) r);
        }
        BigDecimal bd = decimal(v);
        try {
            return bd == null ? null : bd.setScale(0, RoundingMode.HALF_UP).intValueExact();
        } catch (ArithmeticException e) {
            return null;
        }
    }

    private static Boolean bool(Object v) {
        if (v == null) {
            return null;
        }
        if (v instanceof Boolean) {
            return (Boolean) v;
        }
        if (v instanceof Number) {
            return ((Number) v).intValue() != 0;
        }
        String s = v.toString().trim().toLowerCase(Locale.ROOT);
        if ("true".equals(s) || "1".equals(s) || "t".equals(s)) {
            return Boolean.TRUE;
        }
        if ("false".equals(s) || "0".equals(s) || "f".equals(s)) {
            return Boolean.FALSE;
        }
        return null;
    }

    private static Object ts(Object v) {
        if (v == null) {
            return null;
        }
        if (v instanceof Timestamp) {
            return v;
        }
        if (v instanceof java.util.Date) {
            return new Timestamp(((java.util.Date) v).getTime());
        }
        if (v instanceof Number) {
            long n = ((Number) v).longValue();
            Instant inst = Math.abs(n) < 100_000_000_000L
                    ? Instant.ofEpochSecond(n) : Instant.ofEpochMilli(n);
            return Timestamp.from(inst);
        }
        String s = v.toString().trim();
        int len = s.length();
        if (len == 0) {
            return null;
        }
        boolean allDigits = true;
        for (int i = 0; i < len; i++) {
            char c = s.charAt(i);
            if (c < '0' || c > '9') {
                allDigits = false;
                break;
            }
        }
        if (allDigits) {
            long n = Long.parseLong(s);
            Instant inst = n < 100_000_000_000L ? Instant.ofEpochSecond(n) : Instant.ofEpochMilli(n);
            return Timestamp.from(inst);
        }
        return s.indexOf('T') < 0 ? s : s.replace('T', ' ');
    }
}
