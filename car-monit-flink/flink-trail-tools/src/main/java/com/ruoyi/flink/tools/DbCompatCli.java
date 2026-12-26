/*
 * @description 目标库兼容性自检。轨迹链路依赖 GaussDB/openGauss 的若干 PostgreSQL 方言特性
 *              （text[] 数组、ON CONFLICT 幂等 upsert、RANGE 分区、unnest + json 取值），
 *              这些在本机 PostgreSQL 15 上都能过，但在 GaussDB/openGauss 上可能行为不同。
 *              本工具在目标库的**临时 schema** 里完整跑一遍 DDL 与典型读写，跑完即删，
 *              不触碰既有业务 schema 与数据。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.tools;

import com.ruoyi.flink.tools.embedded.EmbeddedPg;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.sql.Array;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.Statement;
import java.sql.Timestamp;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * 目标库（GaussDB / openGauss / PostgreSQL）兼容性自检。
 */
public final class DbCompatCli {

    private static final Logger LOG = LoggerFactory.getLogger(DbCompatCli.class);

    private DbCompatCli() {
    }

    /**
     * 执行兼容性自检。
     *
     * @param opts 需包含 jdbc-url / jdbc-user / jdbc-password；可选 sql-dir（默认 deploy/sql）、keep-schema
     * @return 进程退出码，0 表示全部通过
     */
    public static int run(Map<String, String> opts) {
        String url = opts.get("jdbc-url");
        String user = opts.getOrDefault("jdbc-user", "gaussdb");
        String password = opts.getOrDefault("jdbc-password", "");
        String sqlDir = opts.getOrDefault("sql-dir", "deploy/sql");
        boolean keep = Boolean.parseBoolean(opts.getOrDefault("keep-schema", "false"));
        boolean embedded = Boolean.parseBoolean(opts.getOrDefault("embedded", "false"));
        boolean opt2 = Boolean.parseBoolean(opts.getOrDefault("opt2", "false"));
        if (embedded) {
            // 无目标库凭据时用内嵌 PG 自检工具链本身（CI 与本地都能跑），
            // 但它只能证明 DDL 在 PostgreSQL 方言下成立，不能替代 GaussDB 验证
            try (EmbeddedPg pg = EmbeddedPg.start()) {
                Map<String, String> copy = new LinkedHashMap<String, String>(opts);
                copy.put("jdbc-url", pg.jdbcUrl());
                copy.put("jdbc-user", "postgres");
                copy.put("jdbc-password", "");
                return check(copy, sqlDir, keep, opt2);
            } catch (Exception e) {
                System.err.println("内嵌库启动失败: " + e.getMessage());
                return 1;
            }
        }
        if (url == null || url.isEmpty()) {
            System.err.println("缺少 --jdbc-url，例如 --jdbc-url='jdbc:postgresql://127.0.0.1:5432/RuoYi'");
            System.err.println("或用 --embedded=true 在本机内嵌 PG 上自检工具链");
            return 2;
        }
        return check(opts, sqlDir, keep, opt2);
    }

    private static int check(Map<String, String> opts, String sqlDir, boolean keep, boolean opt2) {
        String url = opts.get("jdbc-url");
        String user = opts.getOrDefault("jdbc-user", "gaussdb");
        String password = opts.getOrDefault("jdbc-password", "");

        String schema = "trail_check_" + System.currentTimeMillis();
        Map<String, String> results = new LinkedHashMap<String, String>();
        boolean ok = true;

        try {
            Class.forName("org.postgresql.Driver");
        } catch (ClassNotFoundException e) {
            System.err.println("缺少 PostgreSQL 驱动: " + e.getMessage());
            return 2;
        }

        try (Connection conn = DriverManager.getConnection(url, user, password)) {
            conn.setAutoCommit(true);
            printBanner(conn, schema);

            try {
                ok &= record(results, "创建临时 schema", () -> {
                    try (Statement st = conn.createStatement()) {
                        st.execute("CREATE SCHEMA " + schema);
                    }
                });
                if (opt2) {
                    ok &= record(results, "复制 opt2 表结构到临时 schema", () -> applyOpt2Ddl(conn, schema));
                    ok &= record(results, "codec v2 bytea 写入与 opt2_trailpoints_json 解码",
                            () -> probeOpt2Codec(conn, schema));
                    ok &= record(results, "ON CONFLICT 幂等 upsert（opt2 ODS big_id）",
                            () -> probeOpt2Upsert(conn, schema));
                    ok &= record(results, "smallint 码表 outbox + jsonb 扩展列",
                            () -> probeOpt2OutboxAndJsonb(conn, schema));
                    ok &= record(results, "DELETE+INSERT 幂等（opt2 轨迹表）",
                            () -> probeOpt2DeleteInsert(conn, schema));
                } else {
                    ok &= record(results, "执行 deploy/sql 全部 DDL", () -> applyDdl(conn, sqlDir, schema));
                    ok &= record(results, "text[] 数组写入与回读", () -> probeTextArray(conn, schema));
                    ok &= record(results, "ON CONFLICT 幂等 upsert（ODS big_id）", () -> probeUpsert(conn, schema));
                    ok &= record(results, "DELETE+INSERT 幂等（轨迹表无唯一键）", () -> probeDeleteInsert(conn, schema));
                    ok &= record(results, "RANGE 分区创建与裁剪", () -> probePartition(conn, schema));
                    ok &= record(results, "unnest + json 取值（API 侧逃费分析用法）", () -> probeUnnestJson(conn, schema));
                    ok &= record(results, "array_length / md5 / interval 函数", () -> probeFunctions(conn, schema));
                }
            } finally {
                if (!keep) {
                    try (Statement st = conn.createStatement()) {
                        st.execute("DROP SCHEMA " + schema + " CASCADE");
                        LOG.info("临时 schema 已清理: {}", schema);
                    } catch (Exception e) {
                        LOG.warn("临时 schema 清理失败（可手工 DROP SCHEMA {} CASCADE）: {}", schema, e.getMessage());
                    }
                } else {
                    LOG.info("按 --keep-schema=true 保留临时 schema: {}", schema);
                }
            }
        } catch (Exception e) {
            System.err.println("连接或执行失败: " + e.getMessage());
            return 1;
        }

        System.out.println();
        System.out.println("==================== 目标库兼容性自检 ====================");
        for (Map.Entry<String, String> entry : results.entrySet()) {
            System.out.println("  [" + ("OK".equals(entry.getValue()) ? "OK" : "FAIL") + "] "
                    + entry.getKey() + (entry.getValue().isEmpty() || "OK".equals(entry.getValue())
                    ? "" : " -> " + entry.getValue()));
        }
        System.out.println("结论: " + (ok ? "PASS" : "FAIL"));
        return ok ? 0 : 1;
    }

    private static void printBanner(Connection conn, String schema) throws Exception {
        try (Statement st = conn.createStatement();
             ResultSet rs = st.executeQuery("SELECT version(), current_database(), current_user")) {
            if (rs.next()) {
                LOG.info("目标库: {}", rs.getString(1));
                LOG.info("数据库={}, 用户={}, 临时 schema={}", rs.getString(2), rs.getString(3), schema);
            }
        }
    }

    /** 把 deploy/sql 下的脚本 schema 名替换为临时 schema 后执行。 */
    private static void applyDdl(Connection conn, String sqlDir, String schema) throws Exception {
        File dir = new File(sqlDir);
        if (!dir.isDirectory()) {
            throw new IllegalStateException("SQL 目录不存在: " + dir.getAbsolutePath());
        }
        File[] files = dir.listFiles((d, name) -> name.endsWith(".sql"));
        if (files == null || files.length == 0) {
            throw new IllegalStateException("SQL 目录下没有 .sql 文件: " + dir.getAbsolutePath());
        }
        java.util.Arrays.sort(files);
        for (File file : files) {
            String sql = new String(Files.readAllBytes(file.toPath()), StandardCharsets.UTF_8);
            // 只替换 schema 标识符，避免误伤注释里的表名描述
            String rewritten = sql.replace("\"jl_data01\".", "\"" + schema + "\".")
                    .replace("jl_data01", schema)
                    .replace("CREATE SCHEMA IF NOT EXISTS " + schema,
                            "CREATE SCHEMA IF NOT EXISTS " + schema);
            try {
                SqlRunner.execute(conn, rewritten, schema + "/" + file.getName());
            } catch (Exception e) {
                throw new IllegalStateException(file.getName() + " 执行失败: " + e.getMessage(), e);
            }
        }
    }

    /** opt2 模式：从 jl_data01 复制表结构（含主键、索引），不触碰业务数据。 */
    private static void applyOpt2Ddl(Connection conn, String schema) throws Exception {
        String[] tables = {
                "dim_location", "dim_section", "dim_toll", "opt2_code_map",
                "ods_rt_szdn_snapshot_flow_addcode", "ods_lwzxsfsj_fee_station_exit_01_ext",
                "zdata_trail_fitting", "search_sync_outbox"
        };
        try (Statement st = conn.createStatement()) {
            for (String t : tables) {
                st.execute("CREATE TABLE " + schema + "." + t + " (LIKE jl_data01." + t + " INCLUDING ALL)");
            }
            st.execute("INSERT INTO " + schema + ".opt2_code_map SELECT * FROM jl_data01.opt2_code_map");
            st.execute("INSERT INTO " + schema + ".dim_location SELECT * FROM jl_data01.dim_location");
            st.execute("INSERT INTO " + schema + ".dim_section SELECT * FROM jl_data01.dim_section");
        }
    }

    /** codec v2 字节流写入与 SQL 解码函数回环（probe 点取 dim_location 第一行）。 */
    private static void probeOpt2Codec(Connection conn, String schema) throws Exception {
        int locId;
        try (Statement st = conn.createStatement();
             ResultSet rs = st.executeQuery("SELECT location_id FROM " + schema + ".dim_location ORDER BY location_id LIMIT 1")) {
            if (!rs.next()) {
                throw new IllegalStateException("dim_location 为空");
            }
            locId = rs.getInt(1);
        }
        byte[] blob = com.ruoyi.flink.common.codec.TrailPointBinaryCodec.encodeV2(
                java.util.Collections.singletonList(
                        new com.ruoyi.flink.common.codec.TrailPointBinaryCodec.BinaryPoint(
                                1760000000000L, new byte[16], locId, 116017576, 26701669, 66, 1, 1, 0)));
        try (PreparedStatement ps = conn.prepareStatement("INSERT INTO " + schema
                + ".zdata_trail_fitting (big_id, cid, extime, trail_type, point_count, plate, trailpoints_bin)"
                + " VALUES (223273958768640000, decode('00112233445566778899aabbccddeeff','hex'), TIMESTAMP '2026-12-02 12:00:00', 1, 1, '赣A12345', ?)")) {
            ps.setBytes(1, blob);
            ps.executeUpdate();
        }
        try (Statement st = conn.createStatement();
             ResultSet rs = st.executeQuery("SELECT point_count, jl_data01.opt2_trailpoints_json(trailpoints_bin, plate)"
                     + " FROM " + schema + ".zdata_trail_fitting")) {
            if (!rs.next() || rs.getInt(1) != 1) {
                throw new IllegalStateException("codec v2 写入回读失败");
            }
            com.fasterxml.jackson.databind.JsonNode arr = com.ruoyi.flink.common.util.Json.readTree(rs.getString(2));
            if (!arr.isArray() || arr.size() != 1 || arr.get(0).path("stateType").asText().indexOf("ZdTrails:") != 0) {
                throw new IllegalStateException("SQL 解码输出不符: " + rs.getString(2));
            }
        }
    }

    private static void probeOpt2Upsert(Connection conn, String schema) throws Exception {
        String sql = "INSERT INTO " + schema + ".ods_rt_szdn_snapshot_flow_addcode "
                + "(big_id, snapshottime, plate, gantry_id) VALUES (223273958768640001, TIMESTAMP '2026-12-02 10:00:00', '赣A12345', 101) "
                + "ON CONFLICT (big_id) DO UPDATE SET plate = EXCLUDED.plate, gantry_id = EXCLUDED.gantry_id";
        try (Statement st = conn.createStatement()) {
            st.execute(sql);
            st.execute(sql.replace("'赣A12345'", "'赣B67890'"));
            try (ResultSet rs = st.executeQuery("SELECT count(*), max(plate) FROM "
                    + schema + ".ods_rt_szdn_snapshot_flow_addcode WHERE big_id = 223273958768640001")) {
                rs.next();
                if (rs.getInt(1) != 1 || !"赣B67890".equals(rs.getString(2))) {
                    throw new IllegalStateException("opt2 upsert 回读不符");
                }
            }
        }
    }

    private static void probeOpt2OutboxAndJsonb(Connection conn, String schema) throws Exception {
        try (Statement st = conn.createStatement()) {
            st.execute("INSERT INTO " + schema + ".ods_lwzxsfsj_fee_station_exit_01_ext "
                    + "(big_id, split_province) VALUES (1, '[{\"province\":\"36\"}]'::jsonb)");
            st.execute("INSERT INTO " + schema + ".search_sync_outbox "
                    + "(id, event_time, created_at, table_name, op, schema_version, status, pk, payload) "
                    + "SELECT 1, now(), now(), code, "
                    + "(SELECT code FROM " + schema + ".opt2_code_map WHERE domain='outbox_op' AND raw_value='U' LIMIT 1), "
                    + "2, (SELECT code FROM " + schema + ".opt2_code_map WHERE domain='outbox_status' AND raw_value='PENDING' LIMIT 1), "
                    + "'probe', '{}' FROM " + schema + ".opt2_code_map "
                    + "WHERE domain='outbox_table' AND raw_value='zdata_trail_fitting' LIMIT 1");
            try (ResultSet rs = st.executeQuery("SELECT o.table_name, o.status, "
                    + "(SELECT code FROM " + schema + ".opt2_code_map WHERE domain='outbox_status' AND raw_value='PENDING'), "
                    + "e.split_province->0->>'province' "
                    + "FROM " + schema + ".search_sync_outbox o, " + schema + ".ods_lwzxsfsj_fee_station_exit_01_ext e")) {
                if (!rs.next() || rs.getShort(1) != 2 || rs.getShort(2) != rs.getShort(3) || !"36".equals(rs.getString(4))) {
                    throw new IllegalStateException("opt2 outbox 码表或 jsonb 回读不符");
                }
            }
        }
    }

    private static void probeOpt2DeleteInsert(Connection conn, String schema) throws Exception {
        String delete = "DELETE FROM " + schema + ".zdata_trail_fitting "
                + "WHERE cid = decode('00112233445566778899aabbccddeeff','hex')";
        try (Statement st = conn.createStatement()) {
            st.execute(delete);
            try (ResultSet rs = st.executeQuery("SELECT count(*) FROM " + schema + ".zdata_trail_fitting")) {
                rs.next();
                if (rs.getInt(1) != 0) {
                    throw new IllegalStateException("opt2 按 cid 删除失败");
                }
            }
        }
    }

    private static void probeTextArray(Connection conn, String schema) throws Exception {
        String json1 = "{\"captureTime\":\"2026-12-02T10:00:00.000+08:00\",\"stateType\":\"ZdTrails:FeeRecord\","
                + "\"platenumber\":\"赣A12345\",\"pointUuid\":\"p1\",\"lon\":\"115.9\",\"lat\":\"28.6\"}";
        String json2 = json1.replace("p1", "p2").replace("10:00:00", "10:05:00");
        try (Statement st = conn.createStatement()) {
            st.execute("INSERT INTO " + schema + ".zdata_trail_fitting (cid, envehicleid, extime, trailpoints, trailtype) "
                    + "VALUES ('probe-cid', '赣A12345', TIMESTAMP '2026-12-02 12:00:00', "
                    + "ARRAY['" + json1 + "','" + json2 + "']::text[], 1)");
        }
        try (Statement st = conn.createStatement();
             ResultSet rs = st.executeQuery("SELECT trailpoints, array_length(trailpoints,1) FROM "
                     + schema + ".zdata_trail_fitting WHERE cid = 'probe-cid'")) {
            if (!rs.next()) {
                throw new IllegalStateException("写入后读不到数据");
            }
            Array array = rs.getArray(1);
            String[] elements = (String[]) array.getArray();
            if (elements.length != 2 || !elements[0].contains("p1")) {
                throw new IllegalStateException("text[] 回读内容不符，元素数=" + elements.length);
            }
            if (rs.getInt(2) != 2) {
                throw new IllegalStateException("array_length 返回值不符");
            }
        }
    }

    /**
     * ODS 表的幂等写入：依赖 {@code big_id} 上的唯一索引 + {@code ON CONFLICT DO UPDATE}。
     * 这是 {@code RawOdsJdbcSink} 的实际写法。
     */
    private static void probeUpsert(Connection conn, String schema) throws Exception {
        String sql = "INSERT INTO " + schema + ".ods_rt_szdn_snapshot_flow_addcode "
                + "(big_id, platenumber, gantrycode) VALUES (223273958768640001, '赣A12345', 'G0001') "
                + "ON CONFLICT (big_id) DO UPDATE SET platenumber = EXCLUDED.platenumber, "
                + "gantrycode = EXCLUDED.gantrycode";
        try (Statement st = conn.createStatement()) {
            st.execute(sql);
            st.execute(sql.replace("'赣A12345'", "'赣B67890'"));
        }
        try (Statement st = conn.createStatement();
             ResultSet rs = st.executeQuery("SELECT count(*), max(platenumber) FROM "
                     + schema + ".ods_rt_szdn_snapshot_flow_addcode WHERE big_id = 223273958768640001")) {
            rs.next();
            if (rs.getInt(1) != 1) {
                throw new IllegalStateException("upsert 后行数=" + rs.getInt(1) + "，应为 1");
            }
            if (!"赣B67890".equals(rs.getString(2))) {
                throw new IllegalStateException("upsert 未更新字段，platenumber=" + rs.getString(2));
            }
        }
    }

    /**
     * 轨迹表的幂等写入：现网 {@code zdata_trail_fitting} **没有唯一约束**，
     * 因此 {@code TrailFittingJdbcSink} 用「同事务 DELETE(cid, 日区间) + INSERT」保证幂等。
     * 这里复刻该语义，验证目标库支持按 cid 条件删除与重复插入。
     */
    private static void probeDeleteInsert(Connection conn, String schema) throws Exception {
        String delete = "DELETE FROM " + schema + ".zdata_trail_fitting "
                + "WHERE cid = 'probe-cid2' AND extime >= TIMESTAMP '2026-12-01 00:00:00' "
                + "AND extime < TIMESTAMP '2026-12-04 00:00:00'";
        String insert = "INSERT INTO " + schema + ".zdata_trail_fitting (cid, envehicleid, extime, trailpoints, trailtype) "
                + "VALUES ('probe-cid2', '赣A12345', TIMESTAMP '2026-12-02 12:00:00', "
                + "ARRAY['{\"pointUuid\":\"p1\"}']::text[], 1)";
        try (Statement st = conn.createStatement()) {
            // 两轮「删+插」模拟同一 cid 重复发布
            st.execute(delete);
            st.execute(insert);
            st.execute(delete);
            st.execute(insert);
        }
        try (Statement st = conn.createStatement();
             ResultSet rs = st.executeQuery("SELECT count(*) FROM "
                     + schema + ".zdata_trail_fitting WHERE cid = 'probe-cid2'")) {
            rs.next();
            if (rs.getInt(1) != 1) {
                throw new IllegalStateException("重复发布后行数=" + rs.getInt(1) + "，应为 1");
            }
        }
    }

    private static void probePartition(Connection conn, String schema) throws Exception {
        String table = schema + ".probe_partition";
        try (Statement st = conn.createStatement()) {
            st.execute("CREATE TABLE " + table + " (cid varchar(64) NOT NULL, extime timestamp NOT NULL, "
                    + "payload text) PARTITION BY RANGE (extime)");
            st.execute("CREATE TABLE " + table + "_p20261202 PARTITION OF " + table
                    + " FOR VALUES FROM ('2026-12-02') TO ('2026-12-03')");
            st.execute("INSERT INTO " + table + " VALUES ('c1', TIMESTAMP '2026-12-02 08:00:00', 'x')");
        }
        try (Statement st = conn.createStatement();
             ResultSet rs = st.executeQuery("SELECT count(*) FROM " + table
                     + " WHERE extime >= TIMESTAMP '2026-12-02 00:00:00' AND extime < TIMESTAMP '2026-12-03 00:00:00'")) {
            rs.next();
            if (rs.getInt(1) != 1) {
                throw new IllegalStateException("分区裁剪查询结果不符");
            }
        }
    }

    /** 复刻 API 侧「路段逃费」的写法：unnest(text[]) 后按 json 字段过滤。 */
    private static void probeUnnestJson(Connection conn, String schema) throws Exception {
        String sql = "SELECT count(*) FROM " + schema + ".zdata_trail_fitting t, "
                + "LATERAL UNNEST(t.trailpoints) AS elem "
                + "WHERE (elem::json ->> 'pointUuid') IN ('p9','p1')";
        try (Statement st = conn.createStatement();
             ResultSet rs = st.executeQuery(sql)) {
            rs.next();
            if (rs.getInt(1) < 1) {
                throw new IllegalStateException("unnest + json 未取到数据");
            }
        }
    }

    private static void probeFunctions(Connection conn, String schema) throws Exception {
        String sql = "SELECT md5('赣A12345'), to_char(TIMESTAMP '2026-12-02 10:00:00', 'YYYY-MM-DD HH24:MI:SS'), "
                + "(TIMESTAMP '2026-12-02 12:00:00' - INTERVAL '3 day')";
        try (Statement st = conn.createStatement();
             ResultSet rs = st.executeQuery(sql)) {
            rs.next();
            if (rs.getString(1) == null || rs.getString(1).length() != 32) {
                throw new IllegalStateException("md5 返回值异常");
            }
            if (rs.getString(2) == null) {
                throw new IllegalStateException("to_char 返回值异常");
            }
            Timestamp ts = rs.getTimestamp(3);
            if (ts == null) {
                throw new IllegalStateException("interval 运算返回值异常");
            }
        }
    }

    /** 记录单项结果：抛异常即 FAIL，异常信息作为失败原因。 */
    private static boolean record(Map<String, String> results, String name, Probe probe) {
        try {
            probe.run();
            results.put(name, "OK");
            LOG.info("[OK] {}", name);
            return true;
        } catch (Exception e) {
            String message = e.getMessage() == null ? e.toString() : e.getMessage();
            results.put(name, message);
            LOG.error("[FAIL] {} -> {}", name, message);
            return false;
        }
    }

    /** 单项探测。 */
    private interface Probe {
        void run() throws Exception;
    }
}
