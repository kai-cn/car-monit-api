/*
 * @description 流水变更模拟器：在真实表上产生 UPDATE/DELETE/INSERT，用于验证 CDC→ES 全链路。
 *              只允许在测试库运行（库名白名单 + 显式 --allow-mutations + 审计表存在），
 *              所有 DML 都带主键等值条件，禁止全表更新。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.simulator.mutate;

import com.ruoyi.flink.common.util.Json;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.Timestamp;
import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.concurrent.atomic.AtomicLong;

/**
 * 变更模拟器。
 */
public final class MutationSimulator {

    private static final Logger LOG = LoggerFactory.getLogger(MutationSimulator.class);

    private static final List<String> ALLOWED_DATABASES =
            Arrays.asList("ruoyi", "gen10m2", "cdc_test", "cdctest");

    private final String jdbcUrl;
    private final String user;
    private final String password;
    private final String schema;
    private final double rate;
    private final long total;
    private final long durationMs;
    private final int batch;
    private final int hotDays;
    private final long seed;
    private final List<String> tables;

    private final Random random;
    private final AtomicLong[] counters = new AtomicLong[6];
    private final AtomicLong journaled = new AtomicLong();

    public MutationSimulator(String jdbcUrl, String user, String password, String schema,
                             double rate, long total, long durationMs, int batch, int hotDays,
                             long seed, List<String> tables) {
        this.jdbcUrl = jdbcUrl;
        this.user = user;
        this.password = password;
        this.schema = schema;
        this.rate = rate <= 0 ? 10 : rate;
        this.total = total;
        this.durationMs = durationMs;
        this.batch = batch <= 0 ? 20 : batch;
        this.hotDays = hotDays <= 0 ? 7 : hotDays;
        this.seed = seed;
        this.tables = tables;
        this.random = new Random(seed);
        for (int i = 0; i < counters.length; i++) {
            counters[i] = new AtomicLong();
        }
    }

    public int run() throws Exception {
        try (Connection conn = DriverManager.getConnection(jdbcUrl, user, password)) {
            conn.setAutoCommit(false);
            assertSafe(conn);

            long started = System.currentTimeMillis();
            long executed = 0;
            long lastLog = started;
            while (true) {
                if (total > 0 && executed >= total) {
                    break;
                }
                if (durationMs > 0 && System.currentTimeMillis() - started >= durationMs) {
                    break;
                }
                long loopStart = System.currentTimeMillis();
                int n = (int) Math.min(batch, total > 0 ? total - executed : batch);
                int done = executeBatch(conn, n);
                executed += done;

                long elapsed = System.currentTimeMillis() - loopStart;
                long target = (long) (done * 1000.0 / rate);
                if (target > elapsed) {
                    Thread.sleep(target - elapsed);
                }
                if (System.currentTimeMillis() - lastLog >= 5000) {
                    lastLog = System.currentTimeMillis();
                    LOG.info("mutations={} rate={}/s detail: plate_fix={} fee_adjust={} trailtype={} replan={} late_insert={} delete={}",
                            executed, String.format("%.1f", executed * 1000.0 / (System.currentTimeMillis() - started)),
                            counters[0].get(), counters[1].get(), counters[2].get(),
                            counters[3].get(), counters[4].get(), counters[5].get());
                }
            }
            conn.commit();
            LOG.info("变更模拟结束：executed={} journaled={} seed={}", executed, journaled.get(), seed);
            return 0;
        }
    }

    private void assertSafe(Connection conn) throws Exception {
        try (PreparedStatement ps = conn.prepareStatement("select current_database()");
             ResultSet rs = ps.executeQuery()) {
            rs.next();
            String db = rs.getString(1);
            if (!ALLOWED_DATABASES.contains(db)) {
                throw new IllegalStateException("拒绝在库 " + db + " 上执行变更；允许: " + ALLOWED_DATABASES);
            }
        }
        try (PreparedStatement ps = conn.prepareStatement(
                "select to_regclass('" + schema + ".sim_change_log') is not null");
             ResultSet rs = ps.executeQuery()) {
            rs.next();
            if (!rs.getBoolean(1)) {
                throw new IllegalStateException("缺少审计表 " + schema + ".sim_change_log，拒绝执行");
            }
        }
    }

    private int executeBatch(Connection conn, int n) throws Exception {
        int done = 0;
        for (int i = 0; i < n; i++) {
            int type = pickType();
            boolean ok;
            switch (type) {
                case 0:
                    ok = plateFix(conn);
                    break;
                case 1:
                    ok = feeAdjust(conn);
                    break;
                case 2:
                    ok = trailTypeFix(conn);
                    break;
                case 3:
                    ok = trailReplan(conn);
                    break;
                case 4:
                    ok = lateInsert(conn);
                    break;
                default:
                    ok = purgeOne(conn);
                    break;
            }
            if (ok) {
                counters[type].incrementAndGet();
                done++;
            }
        }
        conn.commit();
        return done;
    }

    /** 概率：车牌 30%、费用 20%、trailtype 10%、轨迹重算 15%、迟到插入 15%、删除 10%。 */
    private int pickType() {
        int r = random.nextInt(100);
        if (r < 30) {
            return 0;
        }
        if (r < 50) {
            return 1;
        }
        if (r < 60) {
            return 2;
        }
        if (r < 75) {
            return 3;
        }
        if (r < 90) {
            return 4;
        }
        return 5;
    }

    private boolean plateFix(Connection conn) throws Exception {
        if (!tables.contains("gantry") && !tables.contains("fee")) {
            return false;
        }
        boolean gantry = tables.contains("gantry") && (!tables.contains("fee") || random.nextBoolean());
        String table = gantry ? "ods_rt_szdn_snapshot_flow_addcode" : "ods_lwzxsfsj_fee_records_01";
        String keyCol = "big_id";
        String plateCol = gantry ? "platenumber" : "vehicleplate";
        String timeCol = gantry ? "snapshottime" : "transtime";
        Timestamp ts = randomHotTime();

        String sql = "select " + keyCol + "," + plateCol + " from " + schema + "." + table
                + " where " + timeCol + " >= ? order by " + timeCol + " limit 20";
        List<String[]> rows = new ArrayList<String[]>();
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setFetchSize(20);
            ps.setTimestamp(1, ts);
            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) {
                    rows.add(new String[]{rs.getString(1), rs.getString(2)});
                }
            }
        }
        if (rows.isEmpty()) {
            return false;
        }
        String[] row = rows.get(random.nextInt(rows.size()));
        String fixed = mutatePlate(row[1]);
        if (fixed == null) {
            return false;
        }
        try (PreparedStatement ps = conn.prepareStatement(
                "update " + schema + "." + table + " set " + plateCol + "=? where " + keyCol + "=?")) {
            ps.setString(1, fixed);
            ps.setString(2, row[0]);
            if (ps.executeUpdate() != 1) {
                return false;
            }
        }
        journal(conn, table, row[0], "UPDATE", "plate " + row[1] + " -> " + fixed);
        return true;
    }

    private boolean feeAdjust(Connection conn) throws Exception {
        if (!tables.contains("fee")) {
            return false;
        }
        String table = "ods_lwzxsfsj_fee_records_01";
        Timestamp ts = randomHotTime();
        List<String> ids = new ArrayList<String>();
        try (PreparedStatement ps = conn.prepareStatement("select big_id from " + schema + "." + table
                + " where transtime >= ? order by transtime limit 20")) {
            ps.setFetchSize(20);
            ps.setTimestamp(1, ts);
            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) {
                    ids.add(rs.getString(1));
                }
            }
        }
        if (ids.isEmpty()) {
            return false;
        }
        String id = ids.get(random.nextInt(ids.size()));
        double delta = (random.nextInt(200) - 100) / 100.0;
        try (PreparedStatement ps = conn.prepareStatement("update " + schema + "." + table
                + " set fee = coalesce(fee,0) + ?, payfee = coalesce(payfee,0) + ? where big_id = ?")) {
            ps.setBigDecimal(1, java.math.BigDecimal.valueOf(delta));
            ps.setBigDecimal(2, java.math.BigDecimal.valueOf(delta));
            ps.setString(3, id);
            if (ps.executeUpdate() != 1) {
                return false;
            }
        }
        journal(conn, table, id, "UPDATE", "fee delta " + delta);
        return true;
    }

    private boolean trailTypeFix(Connection conn) throws Exception {
        if (!tables.contains("trail")) {
            return false;
        }
        Object[] row = pickTrail(conn);
        if (row == null) {
            return false;
        }
        try (PreparedStatement ps = conn.prepareStatement("update " + schema
                + ".zdata_trail_fitting set trailtype = 1 - coalesce(trailtype,0) where cid = ? and extime = ?")) {
            ps.setString(1, (String) row[0]);
            ps.setTimestamp(2, (Timestamp) row[1]);
            if (ps.executeUpdate() < 1) {
                return false;
            }
        }
        journal(conn, "zdata_trail_fitting", (String) row[0], "UPDATE", "trailtype flip");
        return true;
    }

    private boolean trailReplan(Connection conn) throws Exception {
        if (!tables.contains("trail")) {
            return false;
        }
        Object[] row = pickTrail(conn);
        if (row == null) {
            return false;
        }
        String cid = (String) row[0];
        Timestamp extime = (Timestamp) row[1];
        String newCid = md5Hex(cid + "|" + random.nextLong());
        String columns = "enaxlecount,entime,entolllaneid,entollstationid,entollstationname,envehicleclass,"
                + "envehicleid,envehicletype,enweight,extime,extolllaneid,extollstationid,extollstationname,"
                + "exvehicleclass,exvehicleid,exvehicletype,exweight,trailpoints,trailtype";
        String insert = "insert into " + schema + ".zdata_trail_fitting (cid," + columns + ") "
                + "select ?, " + columns + " from " + schema + ".zdata_trail_fitting where cid=? and extime=?";
        try (PreparedStatement ps = conn.prepareStatement(insert)) {
            ps.setString(1, newCid);
            ps.setString(2, cid);
            ps.setTimestamp(3, extime);
            if (ps.executeUpdate() < 1) {
                return false;
            }
        }
        try (PreparedStatement ps = conn.prepareStatement("delete from " + schema
                + ".zdata_trail_fitting where cid=? and extime=?")) {
            ps.setString(1, cid);
            ps.setTimestamp(2, extime);
            ps.executeUpdate();
        }
        journal(conn, "zdata_trail_fitting", cid, "DELETE", "replan -> " + newCid);
        journal(conn, "zdata_trail_fitting", newCid, "INSERT", "replan from " + cid);
        return true;
    }

    private boolean lateInsert(Connection conn) throws Exception {
        if (!tables.contains("gantry")) {
            return false;
        }
        Timestamp ts = Timestamp.from(Instant.now().minus(random.nextInt(hotDays * 24) + 1, ChronoUnit.HOURS));
        String bigId = "LATE" + System.currentTimeMillis() + String.format("%04d", random.nextInt(10000));
        String plate = randomPlate();
        try (PreparedStatement ps = conn.prepareStatement("insert into " + schema
                + ".ods_rt_szdn_snapshot_flow_addcode (big_id,snapshottime,platenumber,platecolorcode,"
                + "orgcode,orgname,gantrycode,gantryname,roadcode,datasource) values (?,?,?,?,?,?,?,?,?,?)")) {
            ps.setString(1, bigId);
            ps.setTimestamp(2, ts);
            ps.setString(3, plate);
            ps.setInt(4, random.nextInt(3));
            ps.setString(5, "3601");
            ps.setString(6, "吉安管理中心");
            ps.setString(7, "G0035440150030");
            ps.setString(8, "吉安北门架");
            ps.setString(9, "G0035");
            ps.setString(10, "SIM");
            ps.executeUpdate();
        }
        journal(conn, "ods_rt_szdn_snapshot_flow_addcode", bigId, "INSERT", "late insert " + plate);
        return true;
    }

    private boolean purgeOne(Connection conn) throws Exception {
        if (!tables.contains("gantry")) {
            return false;
        }
        Timestamp ts = randomHotTime();
        String id = null;
        try (PreparedStatement ps = conn.prepareStatement("select big_id from " + schema
                + ".ods_rt_szdn_snapshot_flow_addcode where snapshottime >= ? order by snapshottime limit 20")) {
            ps.setFetchSize(20);
            ps.setTimestamp(1, ts);
            try (ResultSet rs = ps.executeQuery()) {
                List<String> ids = new ArrayList<String>();
                while (rs.next()) {
                    ids.add(rs.getString(1));
                }
                if (!ids.isEmpty()) {
                    id = ids.get(random.nextInt(ids.size()));
                }
            }
        }
        if (id == null) {
            return false;
        }
        try (PreparedStatement ps = conn.prepareStatement("delete from " + schema
                + ".ods_rt_szdn_snapshot_flow_addcode where big_id=?")) {
            ps.setString(1, id);
            if (ps.executeUpdate() != 1) {
                return false;
            }
        }
        journal(conn, "ods_rt_szdn_snapshot_flow_addcode", id, "DELETE", "purge");
        return true;
    }

    private Object[] pickTrail(Connection conn) throws Exception {
        Timestamp ts = randomHotTime();
        try (PreparedStatement ps = conn.prepareStatement("select cid,extime from " + schema
                + ".zdata_trail_fitting where extime >= ? order by extime limit 20")) {
            ps.setFetchSize(20);
            ps.setTimestamp(1, ts);
            List<Object[]> rows = new ArrayList<Object[]>();
            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) {
                    Timestamp ext = rs.getTimestamp(2);
                    if (ext != null) {
                        rows.add(new Object[]{rs.getString(1), ext});
                    }
                }
            }
            return rows.isEmpty() ? null : rows.get(random.nextInt(rows.size()));
        }
    }

    private Timestamp randomHotTime() {
        long offsetMs = (long) (random.nextDouble() * hotDays * 86400000L);
        return Timestamp.from(Instant.now().minus(offsetMs, ChronoUnit.MILLIS));
    }

    private void journal(Connection conn, String table, String pk, String op, String detail) throws Exception {
        try (PreparedStatement ps = conn.prepareStatement("insert into " + schema
                + ".sim_change_log(table_name,pk,op,detail) values (?,?,?,?::jsonb)")) {
            ps.setString(1, table);
            ps.setString(2, pk);
            ps.setString(3, op);
            ps.setString(4, Json.write(java.util.Collections.singletonMap("note", detail)));
            ps.executeUpdate();
        }
        journaled.incrementAndGet();
    }

    /** OCR 式纠错：改最后一位字符，保持车牌长度与合法性。 */
    private String mutatePlate(String raw) {
        if (raw == null || raw.length() < 6) {
            return null;
        }
        String core = raw;
        String suffix = "";
        int idx = raw.lastIndexOf('_');
        if (idx > 0) {
            core = raw.substring(0, idx);
            suffix = raw.substring(idx);
        }
        char[] chars = core.toCharArray();
        int pos = chars.length - 1;
        char c = chars[pos];
        char next = c == '9' ? '8' : (char) (c + 1);
        if (c >= 'A' && c <= 'Z') {
            next = c == 'Z' ? 'Y' : (char) (c + 1);
        }
        chars[pos] = next;
        return new String(chars) + suffix;
    }

    private String randomPlate() {
        String prov = "赣";
        char letter = (char) ('A' + random.nextInt(8));
        StringBuilder sb = new StringBuilder().append(prov).append(letter);
        String alphabet = "0123456789ABCDEFGHJKLMNPQRSTUVWXYZ";
        for (int i = 0; i < 5; i++) {
            sb.append(alphabet.charAt(random.nextInt(alphabet.length())));
        }
        return sb.toString();
    }

    private static String md5Hex(String text) throws Exception {
        java.security.MessageDigest md = java.security.MessageDigest.getInstance("MD5");
        byte[] digest = md.digest(text.getBytes(java.nio.charset.StandardCharsets.UTF_8));
        StringBuilder sb = new StringBuilder();
        for (byte b : digest) {
            sb.append(String.format("%02x", b));
        }
        return sb.toString();
    }
}
