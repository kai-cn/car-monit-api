/*
 * @description 流水变更模拟器：在真实表上产生 UPDATE/DELETE/INSERT，用于验证 CDC→ES 全链路。
 *              只允许在测试库运行（库名白名单 + 显式 --allow-mutations + 审计表存在），
 *              所有 DML 都带主键等值条件，禁止全表更新。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.simulator.mutate;

import com.ruoyi.flink.common.cdc.OutboxEventId;
import com.ruoyi.flink.common.cdc.TrailOutboxPayload;
import com.ruoyi.flink.common.search.SearchDocumentMapper;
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
    private final boolean opt2;

    private final Random random;

    /** 路网字典单例：构建一次约几十毫秒，但变更模拟器是逐行调用，不能每行都建。 */
    private static volatile com.ruoyi.flink.common.dict.Dictionary DICTIONARY;
    private static volatile com.ruoyi.flink.common.dict.Dictionary DICTIONARY_OPT2;
    private final AtomicLong[] counters = new AtomicLong[6];
    private final AtomicLong journaled = new AtomicLong();

    public MutationSimulator(String jdbcUrl, String user, String password, String schema,
                             double rate, long total, long durationMs, int batch, int hotDays,
                             long seed, List<String> tables) {
        this(jdbcUrl, user, password, schema, rate, total, durationMs, batch, hotDays, seed, tables, false);
    }

    public MutationSimulator(String jdbcUrl, String user, String password, String schema,
                             double rate, long total, long durationMs, int batch, int hotDays,
                             long seed, List<String> tables, boolean opt2) {
        this.opt2 = opt2;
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
            List<String> allowed = opt2
                    ? Arrays.asList("traffic", "ruoyi", "gen10m2", "cdc_test", "cdctest")
                    : ALLOWED_DATABASES;
            if (!allowed.contains(db)) {
                throw new IllegalStateException("拒绝在库 " + db + " 上执行变更；允许: " + allowed);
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
        String plateCol = opt2 ? "plate" : (gantry ? "platenumber" : "vehicleplate");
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
            bindId(ps, 2, row[0]);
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
        if (opt2) {
            // opt2 金额列为 integer（分），增量按整数分调整，不产生小数
            int delta = random.nextInt(201) - 100;
            try (PreparedStatement ps = conn.prepareStatement("update " + schema + "." + table
                    + " set fee = coalesce(fee,0) + ?, pay_fee = coalesce(pay_fee,0) + ? where big_id = ?")) {
                ps.setInt(1, delta);
                ps.setInt(2, delta);
                ps.setLong(3, Long.parseLong(id));
                if (ps.executeUpdate() != 1) {
                    return false;
                }
            }
            journal(conn, table, id, "UPDATE", "fee delta " + delta + " fen");
            return true;
        }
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
                + ".zdata_trail_fitting set " + (opt2 ? "trail_type" : "trailtype")
                + " = 1 - coalesce(" + (opt2 ? "trail_type" : "trailtype") + ",0) where "
                + cidWhere() + " and extime = ?")) {
            ps.setString(1, (String) row[0]);
            ps.setTimestamp(2, (Timestamp) row[1]);
            if (ps.executeUpdate() < 1) {
                return false;
            }
        }
        outboxTrail(conn, (String) row[0], (Timestamp) row[1], "U");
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
        if (opt2) {
            String columns = "en_axle_count,entime,en_lane_id,en_station_id,en_vehicle_class,plate,"
                    + "en_vehicle_type,en_weight,extime,ex_lane_id,ex_station_id,ex_vehicle_class,"
                    + "ex_vehicle_type,ex_weight,trail_type,point_count,trailpoints_bin";
            long newBigId = com.ruoyi.flink.common.jdbc.Opt2OdsMapper.deterministicBigId(
                    extime.getTime(), "mutate-replan:" + newCid);
            String insert = "insert into " + schema + ".zdata_trail_fitting (big_id,cid," + columns + ") "
                    + "select ?, ?::uuid, " + columns + " from " + schema
                    + ".zdata_trail_fitting where cid = ?::uuid and extime = ?";
            try (PreparedStatement ps = conn.prepareStatement(insert)) {
                ps.setLong(1, newBigId);
                ps.setString(2, newCid);
                ps.setString(3, cid);
                ps.setTimestamp(4, extime);
                if (ps.executeUpdate() < 1) {
                    return false;
                }
            }
            try (PreparedStatement ps = conn.prepareStatement("delete from " + schema
                    + ".zdata_trail_fitting where cid = ?::uuid and extime = ?")) {
                ps.setString(1, cid);
                ps.setTimestamp(2, extime);
                ps.executeUpdate();
            }
        } else {
            String columns = "enaxlecount,entime,entolllaneid,entollstationid,entollstationname,envehicleclass,"
                    + "envehicleid,envehicletype,enweight,extime,extolllaneid,extollstationid,extollstationname,"
                    + "exvehicleclass,exvehicleid,exvehicletype,exweight,trailpoints,trailtype";
            String insert = "insert into " + schema + ".zdata_trail_fitting (cid," + columns + ") "
                    + "select ?, " + columns + " from " + schema
                    + ".zdata_trail_fitting where cid=? and extime=?";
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
        }
        // 轨迹是 Outbox-only：DML 不写 outbox，ES 永远看不到这次重算（v0.3 评审 B1）
        outboxTrail(conn, cid, extime, "D");
        outboxTrail(conn, newCid, extime, "U");
        journal(conn, "zdata_trail_fitting", cid, "DELETE", "replan -> " + newCid);
        journal(conn, "zdata_trail_fitting", newCid, "INSERT", "replan from " + cid);
        return true;
    }

    private boolean lateInsert(Connection conn) throws Exception {
        if (!tables.contains("gantry")) {
            return false;
        }
        Timestamp ts = Timestamp.from(Instant.now().minus(random.nextInt(hotDays * 24) + 1, ChronoUnit.HOURS));
        String plate = randomPlate();
        if (opt2) {
            long bigId = com.ruoyi.flink.common.jdbc.Opt2OdsMapper.deterministicBigId(
                    ts.getTime(), "mutate-late:" + plate + ":" + random.nextLong());
            String datauuid = com.ruoyi.flink.common.util.UuidV7.fromSeed(
                    ts.getTime(), "mutate-late:" + bigId).toString();
            try (PreparedStatement ps = conn.prepareStatement("insert into " + schema
                    + ".ods_rt_szdn_snapshot_flow_addcode (big_id,snapshottime,plate,plate_color,"
                    // datauuid 在 opt2 结构里是 uuid 列，String 参数必须显式 ::uuid，否则 PG 报
                    // "column datauuid is of type uuid but expression is of type character varying"
                    + "datauuid,datasource) values (?,?,?,?,?::uuid,?)")) {
                ps.setLong(1, bigId);
                ps.setTimestamp(2, ts);
                ps.setString(3, plate);
                ps.setShort(4, (short) random.nextInt(3));
                ps.setString(5, datauuid);
                ps.setShort(6, (short) 1);
                ps.executeUpdate();
            }
            journal(conn, "ods_rt_szdn_snapshot_flow_addcode", String.valueOf(bigId), "INSERT", "late insert " + plate);
            return true;
        }
        String bigId = "LATE" + System.currentTimeMillis() + String.format("%04d", random.nextInt(10000));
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
            bindId(ps, 1, id);
            if (ps.executeUpdate() != 1) {
                return false;
            }
        }
        journal(conn, "ods_rt_szdn_snapshot_flow_addcode", id, "DELETE", "purge");
        return true;
    }

    private Object[] pickTrail(Connection conn) throws Exception {
        Timestamp ts = randomHotTime();
        try (PreparedStatement ps = conn.prepareStatement("select " + (opt2 ? "replace(cid::text,'-','')" : "cid")
                + ",extime from " + schema + ".zdata_trail_fitting where extime >= ? order by extime limit 20")) {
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

    /**
     * 轨迹变更必须与 DML 同事务写 outbox：轨迹不走 CDC，缺这一行 ES 就永远看不到。
     * opt2 模式写 search_sync_outbox（smallint 码表 + 雪花 id + 确定性 UUIDv7 event_id）；
     * legacy 模式沿用 search_sync_outbox_v2（version_seq 由数据库分配）。
     */
    private void outboxTrail(Connection conn, String cid, Timestamp extime, String op) throws Exception {
        String payload = "D".equals(op) ? null : trailPayload(conn, cid, extime);
        if (!"D".equals(op) && payload == null) {
            LOG.warn("轨迹 {} 在 {} 不存在，跳过 outbox", cid, extime);
            return;
        }
        if (opt2) {
            long eventMillis = SearchDocumentMapper.toEpochMillis(extime);
            String eventIdSeed = OutboxEventId.of(cid, eventMillis, op, payload);
            java.util.UUID eventId = com.ruoyi.flink.common.util.UuidV7.fromSeed(eventMillis, eventIdSeed);
            long id = com.ruoyi.flink.common.jdbc.Opt2OdsMapper.deterministicBigId(
                    extime.getTime(), "mutate-outbox:" + eventIdSeed);
            try (PreparedStatement ps = conn.prepareStatement("insert into " + schema
                    + ".search_sync_outbox(id,event_time,created_at,table_name,op,schema_version,status,"
                    + "pk,payload,event_id) values (?,?,now(),"
                    + "(select code from " + schema + ".opt2_code_map where domain='outbox_table' and raw_value='zdata_trail_fitting'),"
                    + "(select code from " + schema + ".opt2_code_map where domain='outbox_op' and raw_value=?),"
                    + "2,(select code from " + schema + ".opt2_code_map where domain='outbox_status' and raw_value='PENDING'),"
                    + "?,?,?) on conflict (event_id) do nothing")) {
                ps.setLong(1, id);
                ps.setTimestamp(2, extime);
                ps.setString(3, op);
                ps.setString(4, cid);
                ps.setString(5, payload);
                ps.setObject(6, eventId);
                ps.executeUpdate();
            }
            return;
        }
        // 不写 version 列：由表 DEFAULT nextval(version_seq) 分配，与 Flink sink 走同一条路径，
        // 模拟器造的变更与真实写入的版本序一致（否则回放时会因版本偏小而 409 丢更新）。
        try (PreparedStatement ps = conn.prepareStatement("insert into " + schema
                + ".search_sync_outbox_v2(event_id,table_name,pk,op,event_time,payload,schema_version,status)"
                + " values (?,?,?,?,?,?,2,'PENDING') on conflict (event_id) do nothing")) {
            // extime 是 timestamp without time zone，Timestamp.getTime() 按 JVM 默认时区解释；
            // 换台机器（UTC 容器）会算出不同的 event_id，同一次变更就变成两条事件
            ps.setString(1, OutboxEventId.of(cid, SearchDocumentMapper.toEpochMillis(extime), op, payload));
            ps.setString(2, "zdata_trail_fitting");
            ps.setString(3, cid);
            ps.setString(4, op);
            ps.setTimestamp(5, extime);
            ps.setString(6, payload);
            ps.executeUpdate();
        }
    }

    /**
     * 取一行轨迹的 ES 摘要。列清单与 Flink sink 共用 {@link TrailOutboxPayload}，
     * 不再各写一份——否则模拟器造出来的文档会缺站 ID/重量/车道，检索时表现为「只有模拟变更的行查不到」。
     */
    private String trailPayload(Connection conn, String cid, Timestamp extime) throws Exception {
        StringBuilder cols = new StringBuilder();
        for (String column : TrailOutboxPayload.requiredColumns()) {
            if (cols.length() > 0) {
                cols.append(',');
            }
            cols.append(opt2 ? opt2TrailColumn(column) : '"' + column + '"');
        }
        String sql;
        if (opt2) {
            String json = "jl_data01.opt2_trailpoints_json(t.trailpoints_bin, t.plate)";
            sql = "select " + cols + ",t.point_count,"
                    + "((" + json + "::jsonb) -> 0) ->> 'captureTime' as first_time,"
                    + "((" + json + "::jsonb) -> (coalesce(t.point_count,0) - 1)) ->> 'captureTime' as last_time,"
                    + json + " as points_json from " + schema + ".zdata_trail_fitting t"
                    + " LEFT JOIN " + schema + ".dim_toll ent ON ent.toll_id = t.en_station_id"
                    + " LEFT JOIN " + schema + ".dim_toll ext ON ext.toll_id = t.ex_station_id"
                    + " where t.cid = ?::uuid and t.extime = ?";
        } else {
            sql = "select " + cols + ",coalesce(array_length(trailpoints,1),0) as point_count,"
                    + "(trailpoints[1]::json->>'captureTime') as first_time,"
                    + "(trailpoints[array_length(trailpoints,1)]::json->>'captureTime') as last_time,"
                    + "trailpoints"
                    + " from " + schema + ".zdata_trail_fitting where cid=? and extime=?";
        }
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setString(1, cid);
            ps.setTimestamp(2, extime);
            try (ResultSet rs = ps.executeQuery()) {
                if (!rs.next()) {
                    return null;
                }
                Map<String, Object> columns = new LinkedHashMap<String, Object>();
                for (String column : TrailOutboxPayload.requiredColumns()) {
                    Object value = rs.getObject(column);
                    // 时间列转成无时区字符串，下游按 Asia/Shanghai 还原（与 sink 的 toColumnMap 一致）
                    if (value instanceof Timestamp) {
                        value = dbTime((Timestamp) value);
                    }
                    columns.put(column, value);
                }
                java.util.List<com.ruoyi.flink.common.model.TrailPoint> points;
                if (opt2) {
                    points = new ArrayList<com.ruoyi.flink.common.model.TrailPoint>();
                    String pointsJson = rs.getString("points_json");
                    if (pointsJson != null) {
                        com.fasterxml.jackson.databind.JsonNode arr = Json.readTree(pointsJson);
                        if (arr != null && arr.isArray()) {
                            for (com.fasterxml.jackson.databind.JsonNode node : arr) {
                                com.ruoyi.flink.common.model.TrailPoint pt =
                                        com.ruoyi.flink.common.codec.TrailPointCodec.decode(node.toString());
                                if (pt != null) {
                                    points.add(pt);
                                }
                            }
                        }
                    }
                } else {
                    java.sql.Array pointArray = rs.getArray("trailpoints");
                    points = pointArray == null
                            ? java.util.Collections.<com.ruoyi.flink.common.model.TrailPoint>emptyList()
                            : com.ruoyi.flink.common.codec.TrailPointCodec.decodeAll(
                                    (String[]) pointArray.getArray());
                }
                com.ruoyi.flink.common.model.TrailRouteSummary route =
                        com.ruoyi.flink.common.model.TrailRouteSummary.of(points, dictionary());
                return TrailOutboxPayload.of(columns, rs.getInt("point_count"),
                        rs.getString("first_time"), rs.getString("last_time"),
                        route.gantries(), route.sections(), route.roads(), route.orgs(), route.truncated());
            }
        }
    }

    private static String cidWhere() {
        return "cid = ?::uuid";
    }

    private static String opt2TrailColumn(String logical) {
        if ("cid".equals(logical)) {
            return "replace(t.cid::text, '-', '') as cid";
        }
        switch (logical) {
            case "envehicleid":
            case "exvehicleid":
                return "t.plate as " + logical;
            case "extime":
            case "entime":
                return "t." + logical;
            case "enaxlecount":
                return "t.en_axle_count as enaxlecount";
            case "envehicleclass":
                return "t.en_vehicle_class as envehicleclass";
            case "exvehicleclass":
                return "t.ex_vehicle_class as exvehicleclass";
            case "enweight":
                return "t.en_weight as enweight";
            case "exweight":
                return "t.ex_weight as exweight";
            case "entolllaneid":
                return "t.en_lane_id as entolllaneid";
            case "extolllaneid":
                return "t.ex_lane_id as extolllaneid";
            case "entollstationid":
                return "ent.toll_code as entollstationid";
            case "extollstationid":
                return "ext.toll_code as extollstationid";
            case "entollstationname":
                return "ent.toll_name as entollstationname";
            case "extollstationname":
                return "ext.toll_name as extollstationname";
            case "trailtype":
                return "t.trail_type as trailtype";
            default:
                throw new IllegalArgumentException("未映射的轨迹列: " + logical);
        }
    }

    private void bindId(PreparedStatement ps, int index, String id) throws Exception {
        if (opt2) {
            ps.setLong(index, Long.parseLong(id));
        } else {
            ps.setString(index, id);
        }
    }

    /** 与 Flink 侧同源的路网字典：opt2 模式叠加 jl_data01 数据库字典以产出 route_gantries 等名称。 */
    private com.ruoyi.flink.common.dict.Dictionary dictionary() {
        if (opt2) {
            com.ruoyi.flink.common.dict.Dictionary cached = DICTIONARY_OPT2;
            if (cached == null) {
                com.ruoyi.flink.common.config.PipelineOptions opts =
                        com.ruoyi.flink.common.config.PipelineOptions.fromArgs(new String[]{
                                "--jdbc.url=" + jdbcUrl,
                                "--jdbc.username=" + user,
                                "--jdbc.password=" + password,
                                "--jdbc.schema=jl_data01",
                                "--dictionary.db.enabled=true"
                        });
                cached = com.ruoyi.flink.common.dict.DictionaryLoader.load(opts);
                DICTIONARY_OPT2 = cached;
            }
            return cached;
        }
        com.ruoyi.flink.common.dict.Dictionary cached = DICTIONARY;
        if (cached == null) {
            cached = com.ruoyi.flink.common.dict.DictionaryLoader.fromClasspath("/road-network.json");
            if (cached == null) {
                cached = new com.ruoyi.flink.common.dict.Dictionary(0);
            }
            DICTIONARY = cached;
        }
        return cached;
    }

    private static String dbTime(Timestamp value) {
        return value == null ? null : value.toLocalDateTime()
                .format(java.time.format.DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss.SSS"));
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
