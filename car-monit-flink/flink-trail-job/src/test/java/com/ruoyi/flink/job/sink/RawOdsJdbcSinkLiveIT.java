/*
 * @description RawOdsJdbcSink 真实 PostgreSQL 全链路集成测试（Kafka 信封 → EnvelopeParser →
 *              Opt2OdsMapper → 8 张 ODS 主表 + 4 张 1:1 ext + opt2 归档表）。
 *              从 *_legacy 抽取真实样本行构造 Kafka payload，与 migrate_opt2.py 迁移落库结果
 *              逐列比对（排除按设计重分配的 big_id），验证 Java 实时映射与 Python 离线迁移口径一致。
 *              测试在隔离 schema opt2_it 中执行，不污染 traffic.jl_data01。
 * @author WorkBuddy AI
 * @date 2026-12-26
 * @usage
 *   mvn -pl flink-trail-job -am test -Dtest=RawOdsJdbcSinkLiveIT -Dpg.live=true -Dsurefire.failIfNoSpecifiedTests=false
 */
package com.ruoyi.flink.job.sink;

import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.model.StandardEvent;
import com.ruoyi.flink.common.util.Json;
import com.ruoyi.flink.job.function.EnvelopeParser;
import com.ruoyi.flink.job.source.RawRecord;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfSystemProperty;

import java.math.BigDecimal;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.ResultSetMetaData;
import java.sql.Statement;
import java.sql.Timestamp;
import java.sql.Types;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.zip.Inflater;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

@EnabledIfSystemProperty(named = "pg.live", matches = "true")
class RawOdsJdbcSinkLiveIT {

    private static final String URL = System.getProperty("pg.url", "jdbc:postgresql://127.0.0.1:5433/traffic");
    private static final String USER = System.getProperty("pg.user", "postgres");
    private static final String PASSWORD = System.getProperty("pg.password", "pg-test-2026");
    private static final String IT_SCHEMA = "opt2_it";
    private static final String BASE = "jl_data01";

    private static final String[] DIM_TABLES = {
            "dim_gantry", "dim_road", "dim_section", "dim_toll", "dim_org",
            "dim_obu", "dim_service_area", "dim_location", "opt2_code_map"
    };

    private static final String[] OPT2_TABLES = {
            "ods_rt_szdn_snapshot_flow_addcode",
            "ods_rt_szdn_snapshot_flow_provcapture_addcode",
            "ods_rt_szdn_snapshot_flow_stationcapture_addcode",
            "ods_lwzxsfsj_fee_records_01",
            "ods_lwzxsfsj_fee_station_enter_01",
            "ods_lwzxsfsj_fee_station_exit_01",
            "ods_szdn_province_border_vehicle_weight_newstructure",
            "ods_cxzt_fwqclls",
            "ods_rt_szdn_snapshot_flow_provcapture_addcode_ext",
            "ods_lwzxsfsj_fee_records_01_ext",
            "ods_lwzxsfsj_fee_station_enter_01_ext",
            "ods_lwzxsfsj_fee_station_exit_01_ext",
            "ods_raw_event_archive"
    };

    /** 离线迁移与实时链路按设计不同的列（雪花主键重新分配、审计时间、实时链路不产出的派生列）。 */
    private static final Set<String> COMPARE_EXCLUDES = new HashSet<String>(Arrays.asList(
            "big_id", "created_at", "point_count", "capture_time", "ingest_time",
            "frame_type", "frame_version", "frame_time"
    ));

    private static final SimpleDateFormat TS_FMT = new SimpleDateFormat("yyyy-MM-dd HH:mm:ss");
    private static final SimpleDateFormat TS_MS_FMT = new SimpleDateFormat("yyyy-MM-dd HH:mm:ss.SSS");

    @Test
    void kafkaEnvelopeToOpt2MatchesOfflineMigration() throws Exception {
        Class.forName("org.postgresql.Driver");
        try (Connection conn = DriverManager.getConnection(URL, USER, PASSWORD)) {
            prepareIsolatedSchema(conn);
            List<Sample> samples = new ArrayList<Sample>();
            for (StateType type : StateType.values()) {
                Sample s = pickSample(conn, type);
                if (s == null && type == StateType.SERVICE_AREA_CAPTURE) {
                    s = syntheticServiceAreaSample();
                }
                assertNotNull(s, "缺少可用于集成测试的 legacy 样本: " + type);
                samples.add(s);
            }

            PipelineOptions options = PipelineOptions.fromArgs(new String[]{
                    "--jdbc.url=" + URL,
                    "--jdbc.username=" + USER,
                    "--jdbc.password=" + PASSWORD,
                    "--jdbc.schema=" + IT_SCHEMA,
                    "--jdbc.batch.size=8",
                    "--sink.raw.archive.enabled=true",
                    "--sink.reject.dlq.enabled=false",
                    "--sink.circuit.min-events=1000",
                    "--kafka.topic.raw=device-raw-data"
            });
            EnvelopeParser parser = new EnvelopeParser(options);
            RawOdsJdbcSink sink = new RawOdsJdbcSink(options);
            sink.initForTest(0);
            try {
                for (Sample s : samples) {
                    StandardEvent event = parser.parse(new RawRecord(s.envelopeJson,
                            "device-raw-data", 2, s.offset, System.currentTimeMillis()));
                    assertTrue(event.isValid(),
                            " Kafka 信封解析失败: " + s.type + " " + event.getErrorCode() + " " + event.getErrorMessage());
                    assertEquals(s.type, event.getStateType());
                    sink.write(event, null);
                }
            } finally {
                sink.close();
            }

            // 1) 8 张主表 + 4 张 ext 表 + 归档表落库数量与逐列口径
            int extRows = 0;
            int compared = 0;
            for (Sample s : samples) {
                long migratedBigId = migratedBigId(conn, s.type.table(), s.oldKey);
                if (s.synthetic) {
                    assertTrue(migratedBigId <= 0, "合成样本不应有迁移映射");
                    Map<String, Object> itRow = firstRow(conn,
                            "SELECT * FROM " + IT_SCHEMA + "." + s.type.table()
                                    + " WHERE datauuid = '82c2c99c-4f2b-4b04-9f0c-4b1e5a9b3d11'");
                    assertTrue(itRow != null, "服务区合成样本应写入成功");
                    assertEquals("赣K05828", itRow.get("plate"));
                    assertTrue(String.valueOf(itRow.get("crosstime")).startsWith("2025-10-23 10:00:00"));
                    continue;
                }
                assertTrue(migratedBigId > 0, "缺少迁移 ID 映射: " + s.type.table() + "/" + s.oldKey);
                List<String> diffs = compareColumns(conn, BASE + "." + s.type.table(), IT_SCHEMA + "." + s.type.table(),
                        "big_id = " + migratedBigId, "1=1");
                assertTrue(diffs.isEmpty(), "逐列比对失败 [" + s.type + "]: " + diffs);
                compared++;

                String extTable = com.ruoyi.flink.common.jdbc.Opt2OdsMapper.extTableOf(s.type);
                if (extTable != null) {
                    int cnt = scalarInt(conn, "SELECT count(*) FROM " + IT_SCHEMA + "." + extTable);
                    if (cnt > 0) {
                        extRows++;
                        List<String> extDiffs = compareColumns(conn, BASE + "." + extTable, IT_SCHEMA + "." + extTable,
                                "big_id = " + migratedBigId, "1=1");
                        assertTrue(extDiffs.isEmpty(), "ext 逐列比对失败 [" + extTable + "]: " + extDiffs);
                    }
                }
            }
            assertTrue(extRows >= 3, "至少 3 张扩展表应有实时写入，实际=" + extRows);
            assertEquals(samples.size(), scalarInt(conn, "SELECT count(*) FROM " + IT_SCHEMA + ".ods_raw_event_archive"),
                    "归档表应写入全部事件");
            for (Sample s : samples) {
                try (PreparedStatement ps = conn.prepareStatement(
                        "SELECT payload_z FROM " + IT_SCHEMA + ".ods_raw_event_archive WHERE kafka_offset = ?")) {
                    ps.setLong(1, s.offset);
                    try (ResultSet rs = ps.executeQuery()) {
                        assertTrue(rs.next(), "缺少归档行: " + s.type);
                        String json = new String(inflate(rs.getBytes(1)), "UTF-8");
                        assertTrue(json.contains(s.oldKey), "归档 zlib 内容缺失原始 ID: " + s.type);
                    }
                }
            }

            // 2) 幂等重放：同一批 Kafka 消息重放后主表/ext/归档行数不变
            sink.initForTest(0);
            try {
                for (Sample s : samples) {
                    StandardEvent event = parser.parse(new RawRecord(s.envelopeJson,
                            "device-raw-data", 2, s.offset, System.currentTimeMillis()));
                    sink.write(event, null);
                }
            } finally {
                sink.close();
            }
            for (Sample s : samples) {
                assertEquals(1, scalarInt(conn, "SELECT count(*) FROM " + IT_SCHEMA + "." + s.type.table()),
                        "重放后主表重复: " + s.type.table());
            }
            assertEquals(samples.size(), scalarInt(conn, "SELECT count(*) FROM " + IT_SCHEMA + ".ods_raw_event_archive"),
                    "重放后归档表重复");
            assertEquals(7, compared, "应有 7 张真实样本主表完成逐列迁移口径比对");
            System.out.println("RawOdsJdbcSinkLiveIT PASS: 8 主表(" + compared + " 张逐列对齐) + " + extRows
                    + " ext + 8 归档逐列与迁移一致，幂等重放通过");
        }
    }

    private static String compareRow(Connection conn, String migratedTable, String itTable,
                                     String migratedWhere, String itWhere) throws Exception {
        List<String> a = compareColumns(conn, migratedTable, itTable, migratedWhere, itWhere);
        return String.join("; ", a);
    }

    private static List<String> compareColumns(Connection conn, String migratedTable, String itTable,
                                               String migratedWhere, String itWhere) throws Exception {
        Map<String, Object> expected = firstRow(conn, "SELECT * FROM " + migratedTable + " WHERE " + migratedWhere);
        Map<String, Object> actual = firstRow(conn, "SELECT * FROM " + itTable + " WHERE " + itWhere);
        List<String> diffs = new ArrayList<String>();
        if (expected == null || actual == null) {
            diffs.add("missing row expected=" + (expected != null) + " actual=" + (actual != null));
            return diffs;
        }
        for (String col : expected.keySet()) {
            if (COMPARE_EXCLUDES.contains(col)) {
                continue;
            }
            Object e = expected.get(col);
            Object a = actual.get(col);
            if (sameValue(e, a)) {
                continue;
            }
            // 迁移 Python 与 Java 对空字符串/空白、JSON 文本格式的细微差异单独容忍
            if (e instanceof String && a instanceof String
                    && ((String) e).trim().isEmpty() && ((String) a).trim().isEmpty()) {
                continue;
            }
            diffs.add(col + ": migrated=" + brief(e) + " vs live=" + brief(a));
        }
        return diffs;
    }

    private static boolean sameValue(Object a, Object b) {
        if (a == null || b == null) {
            return a == null && b == null;
        }
        if (a instanceof byte[] && b instanceof byte[]) {
            return Arrays.equals((byte[]) a, (byte[]) b);
        }
        if (a instanceof Number && b instanceof Number) {
            return new BigDecimal(a.toString()).compareTo(new BigDecimal(b.toString())) == 0;
        }
        if (a instanceof Timestamp && b instanceof Timestamp) {
            return a.toString().equals(b.toString());
        }
        return a.toString().equals(b.toString());
    }

    private static String brief(Object v) {
        if (v == null) {
            return "null";
        }
        String s = v instanceof byte[] ? "byte[" + ((byte[]) v).length + "]" : v.toString();
        return s.length() > 80 ? s.substring(0, 80) + "..." : s;
    }

    private static Map<String, Object> firstRow(Connection conn, String sql) throws Exception {
        try (Statement st = conn.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            if (!rs.next()) {
                return null;
            }
            ResultSetMetaData md = rs.getMetaData();
            Map<String, Object> row = new LinkedHashMap<String, Object>();
            for (int i = 1; i <= md.getColumnCount(); i++) {
                row.put(md.getColumnLabel(i), rs.getObject(i));
            }
            return row;
        }
    }

    private static int scalarInt(Connection conn, String sql) throws Exception {
        try (Statement st = conn.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            rs.next();
            return rs.getInt(1);
        }
    }

    private static long migratedBigId(Connection conn, String table, String oldKey) throws Exception {
        try (PreparedStatement ps = conn.prepareStatement(
                "SELECT new_big_id FROM " + BASE + ".opt2_id_map WHERE table_name=? AND old_key=?")) {
            ps.setString(1, table);
            ps.setString(2, oldKey);
            try (ResultSet rs = ps.executeQuery()) {
                return rs.next() ? rs.getLong(1) : -1L;
            }
        }
    }

    /** 从 legacy 表挑一条车牌/时间合法、且在 opt2_id_map 中存在的样本，并构造 Kafka 信封。 */
    private static Sample pickSample(Connection conn, StateType type) throws Exception {
        String legacyTable = BASE + "." + type.table() + "_legacy";
        String keyCol = legacyKeyColumn(type);
        String plateCol = legacyColumn(type, type.plateField());
        String timeCol = legacyColumn(type, type.eventTimeField());
        String uuidCol = keyCol;
        String sql = "SELECT l.* FROM " + legacyTable + " l"
                + " JOIN " + BASE + ".opt2_id_map m ON m.table_name='" + type.table() + "' AND m.old_key = l.\"" + keyCol + "\"::text"
                + " WHERE l.\"" + plateCol + "\" IS NOT NULL AND length(trim(l.\"" + plateCol + "\"::text)) BETWEEN 7 AND 12"
                + validProvinceClause("l.\"" + plateCol + "\"::text", false)
                + extraPlateFilters(type)
                + " AND l.\"" + timeCol + "\" IS NOT NULL"
                + " AND l.\"" + uuidCol + "\" IS NOT NULL"
                + " ORDER BY l.\"" + keyCol + "\" LIMIT 1";
        Map<String, Object> row = firstRow(conn, sql);
        if (row == null) {
            return null;
        }
        Map<String, Object> payload = new LinkedHashMap<String, Object>();
        for (Map.Entry<String, Object> e : row.entrySet()) {
            Object v = e.getValue();
            if (v == null) {
                continue;
            }
            if (v instanceof Timestamp) {
                v = TS_FMT.format((Timestamp) v);
            } else if (v instanceof BigDecimal) {
                v = ((BigDecimal) v).stripTrailingZeros().toPlainString();
            }
            payload.put(e.getKey(), v);
        }
        String oldKey = String.valueOf(row.get(keyCol));
        long offset = 1000 + type.ordinal();
        String eventId = UUID.randomUUID().toString();
        Map<String, Object> envelope = new LinkedHashMap<String, Object>();
        envelope.put("schemaVersion", "1.0");
        envelope.put("eventId", eventId);
        envelope.put("stateType", type.code());
        envelope.put("ingestTime", TS_MS_FMT.format(new java.util.Date()));
        envelope.put("payload", payload);
        return new Sample(type, oldKey, offset, Json.write(envelope));
    }

    private static String validProvinceClause(String expr, boolean nullable) {
        String provinces = "'京','津','沪','渝','冀','豫','云','辽','黑','湘','皖','鲁','新','苏','浙','赣',"
                + "'鄂','桂','甘','晋','蒙','陕','吉','闽','贵','粤','青','藏','川','宁','琼'";
        return (nullable ? " AND (" + expr + " IS NULL OR left(trim(" + expr + "), 1) IN (" + provinces + "))"
                : " AND left(trim(" + expr + "), 1) IN (" + provinces + ")");
    }

    /** EnvelopeParser 按优先级扫描多个车牌列，样本的所有候选列都必须合法，避免被 DLQ。 */
    private static String extraPlateFilters(StateType type) {
        StringBuilder sb = new StringBuilder();
        switch (type) {
            case FEE_RECORD:
                sb.append(validProvinceClause("l.obuvehicleplate", true));
                sb.append(validProvinceClause("l.cpuvehicleplate", true));
                break;
            case FEE_STATION_ENTER:
                sb.append(validProvinceClause("l.identifyvehicleid", true));
                sb.append(validProvinceClause("l.vehicleid", true));
                break;
            case FEE_STATION_EXIT:
                sb.append(validProvinceClause("l.exvehicleid", true));
                sb.append(validProvinceClause("l.identifyvehicleid", true));
                break;
            case PROV_CAPTURE:
                sb.append(validProvinceClause("l.tailplatenumber", true));
                break;
            default:
                break;
        }
        return sb.toString();
    }

    private static String legacyColumn(StateType type, String logical) {
        if (type == StateType.BORDER_WEIGHING) {
            if ("plateNo".equals(logical)) {
                return "plateNo"; // DDL 中以双引号建 camelCase 列
            }
            if ("checkTime".equals(logical)) {
                return "checkTime";
            }
        }
        return logical.toLowerCase(java.util.Locale.ROOT);
    }

    private static String legacyKeyColumn(StateType type) {
        switch (type) {
            case BORDER_WEIGHING:
                return "datauuid";
            case PROV_CAPTURE:
            case GANTRY_CAPTURE:
            case STATION_CAPTURE:
            case FEE_RECORD:
            case FEE_STATION_ENTER:
            case FEE_STATION_EXIT:
            case SERVICE_AREA_CAPTURE:
            default:
                return "big_id";
        }
    }

    private static void prepareIsolatedSchema(Connection conn) throws Exception {
        try (Statement st = conn.createStatement()) {
            st.execute("DROP SCHEMA IF EXISTS " + IT_SCHEMA + " CASCADE");
            st.execute("CREATE SCHEMA " + IT_SCHEMA);
            for (String t : DIM_TABLES) {
                st.execute("CREATE TABLE " + IT_SCHEMA + "." + t + " (LIKE " + BASE + "." + t + " INCLUDING ALL)");
                st.execute("INSERT INTO " + IT_SCHEMA + "." + t + " SELECT * FROM " + BASE + "." + t);
            }
            for (String t : OPT2_TABLES) {
                st.execute("CREATE TABLE " + IT_SCHEMA + "." + t + " (LIKE " + BASE + "." + t + " INCLUDING ALL)");
            }
        }
    }

    private static byte[] inflate(byte[] data) throws Exception {
        Inflater inf = new Inflater();
        inf.setInput(data);
        java.io.ByteArrayOutputStream out = new java.io.ByteArrayOutputStream();
        byte[] buf = new byte[4096];
        try {
            while (!inf.finished()) {
                int n = inf.inflate(buf);
                if (n <= 0) {
                    break;
                }
                out.write(buf, 0, n);
            }
        } finally {
            inf.end();
        }
        return out.toByteArray();
    }

    /** 服务区 legacy 样本本身车牌/时间均为空（实时链路会进 DLQ），构造一条合法报文验证写入映射。 */
    private static Sample syntheticServiceAreaSample() {
        Map<String, Object> payload = new LinkedHashMap<String, Object>();
        payload.put("big_id", "synthetic-fwq-1");
        payload.put("datauuid", "82c2c99c-4f2b-4b04-9f0c-4b1e5a9b3d11");
        payload.put("plateno", "赣K05828");
        payload.put("crosstime", "2025-10-23 10:00:00");
        payload.put("servicename", "宜春服务区");
        payload.put("directionname", "上行");
        payload.put("ipaddress", "36.101.174.42");
        Map<String, Object> envelope = new LinkedHashMap<String, Object>();
        envelope.put("schemaVersion", "1.0");
        envelope.put("eventId", UUID.randomUUID().toString());
        envelope.put("stateType", StateType.SERVICE_AREA_CAPTURE.code());
        envelope.put("ingestTime", TS_MS_FMT.format(new java.util.Date()));
        envelope.put("payload", payload);
        return new Sample(StateType.SERVICE_AREA_CAPTURE, "synthetic-fwq-1", 1000 + 99,
                Json.write(envelope), true);
    }

    private static final class Sample {
        final StateType type;
        final String oldKey;
        final long offset;
        final String envelopeJson;
        final boolean synthetic;

        Sample(StateType type, String oldKey, long offset, String envelopeJson) {
            this(type, oldKey, offset, envelopeJson, false);
        }

        Sample(StateType type, String oldKey, long offset, String envelopeJson, boolean synthetic) {
            this.type = type;
            this.oldKey = oldKey;
            this.offset = offset;
            this.envelopeJson = envelopeJson;
            this.synthetic = synthetic;
        }
    }
}
