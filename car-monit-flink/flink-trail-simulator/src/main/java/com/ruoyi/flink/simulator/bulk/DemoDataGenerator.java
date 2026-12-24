/*
 * @description 直连数据库的「实时频率」造数器：服务运行期间按可配置频率持续生成流水与轨迹，
 *              模拟真实高速公路车流到达节奏。
 *
 *              与 bulk 的区别：bulk 是一次性写入历史区间（时间右边界默认 now-12h），适合压测/基线；
 *              demo 演示模式按「行程/秒」持续生成新行程（业务时间落在最近一次真实行程区间内、出口时间贴近当前时刻），
 *              再把同一行程的事件按 captureTime 顺序在 --emit-window-ms 窗口内匀速落库；轨迹表随行程推进
 *              增量 upsert（open → closed），前端刷新即可看到新流水与新轨迹点，且不会产生晚于当前时间的未来时间戳。
 *
 *              与 produce 的区别：produce 写 Kafka，依赖 Flink 作业消费；demo 演示模式直接写 ODS/轨迹表，
 *              只要求 api/backend/PG 在运行，适合本机联调与演示。
 * @author WorkBuddy AI
 * @date 2026-12-24
 * @usage java -jar flink-trail-simulator.jar --mode=demo --jdbc-url=... --rate=1 --emit-window-ms=3000 --duration=600
 */
package com.ruoyi.flink.simulator.bulk;

import com.ruoyi.flink.common.codec.TrailPointCodec;
import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.jdbc.CopyRowWriter;
import com.ruoyi.flink.common.jdbc.TableSchema;
import com.ruoyi.flink.common.model.TrailPoint;
import com.ruoyi.flink.common.network.RoadNetwork;
import com.ruoyi.flink.common.time.FastTime;
import com.ruoyi.flink.common.util.Hashing;
import com.ruoyi.flink.simulator.gen.EventFactory;
import com.ruoyi.flink.simulator.gen.SimEvent;
import com.ruoyi.flink.simulator.gen.TripPlan;
import com.ruoyi.flink.simulator.gen.TripPlanner;
import com.ruoyi.flink.simulator.gen.TripPoint;
import com.ruoyi.flink.simulator.gen.VehicleProfile;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.sql.Array;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.Statement;
import java.sql.Timestamp;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.PriorityQueue;
import java.util.Random;

/**
 * 实时节奏造数器（直写 ODS + 轨迹表）。
 */
public final class DemoDataGenerator {

    private static final Logger LOG = LoggerFactory.getLogger(DemoDataGenerator.class);

    private final String jdbcUrl;
    private final String user;
    private final String password;
    private final String schema;
    private final RoadNetwork network;
    private final long seed;
    private final double tripsPerSecond;
    private final long emitWindowMs;
    private final long durationSeconds;
    private final int vehiclePoolSize;
    private final long trailUpdateIntervalMs;

    public DemoDataGenerator(String jdbcUrl, String user, String password, String schema, RoadNetwork network,
                             long seed, double tripsPerSecond, long emitWindowMs, long durationSeconds,
                             int vehiclePoolSize, long trailUpdateIntervalMs) {
        this.jdbcUrl = jdbcUrl;
        this.user = user;
        this.password = password;
        this.schema = schema == null || schema.trim().isEmpty() ? "jl_data01" : schema.trim();
        this.network = network;
        this.seed = seed;
        this.tripsPerSecond = Math.max(0.01D, tripsPerSecond);
        this.emitWindowMs = Math.max(100L, emitWindowMs);
        this.durationSeconds = durationSeconds;
        this.vehiclePoolSize = Math.max(10, vehiclePoolSize);
        this.trailUpdateIntervalMs = Math.max(200L, trailUpdateIntervalMs);
    }

    /** 单个表的直写通道：一条连接 + 常驻 COPY 流。 */
    private static final class TableSink implements AutoCloseable {
        final Connection conn;
        final CopyRowWriter writer;
        boolean dirty;

        TableSink(Connection conn, CopyRowWriter writer) {
            this.conn = conn;
            this.writer = writer;
        }

        void write(com.ruoyi.flink.common.jdbc.Payload payload) throws Exception {
            writer.write(payload);
            dirty = true;
        }

        void commitIfDirty() throws Exception {
            if (!dirty) {
                return;
            }
            writer.checkpoint();
            dirty = false;
        }

        @Override
        public void close() throws Exception {
            try {
                writer.close();
                conn.commit();
            } finally {
                conn.close();
            }
        }
    }

    private static final class TripState {
        final TripPlan plan;
        final int totalEvents;
        int emitted;
        long lastTrailWriteMs;

        TripState(TripPlan plan, int totalEvents) {
            this.plan = plan;
            this.totalEvents = totalEvents;
        }
    }

    private static final class Scheduled {
        final long dueMs;
        final long order;
        final SimEvent event;
        final TripState trip;

        Scheduled(long dueMs, long order, SimEvent event, TripState trip) {
            this.dueMs = dueMs;
            this.order = order;
            this.event = event;
            this.trip = trip;
        }
    }

    /**
     * 持续生成直至 duration 秒结束（<=0 表示直到进程被终止）。
     *
     * @return 各表实际写入行数
     */
    public Map<String, Long> run() throws Exception {
        Class.forName("org.postgresql.Driver");
        Map<String, TableSink> sinks = new HashMap<String, TableSink>();
        Map<String, TableSchema> schemas = new HashMap<String, TableSchema>();
        Connection trailConn = null;
        Connection meta = DriverManager.getConnection(jdbcUrl, user, password);
        try {
            for (StateType type : StateType.values()) {
                TableSchema tableSchema = TableSchema.load(meta, schema, type.table(),
                        BulkDataGenerator.PRIMARY_KEYS.get(type));
                schemas.put(type.table(), tableSchema);
                Connection conn = DriverManager.getConnection(jdbcUrl, user, password);
                conn.setAutoCommit(false);
                CopyRowWriter writer = new CopyRowWriter(conn, tableSchema, 0L, false, false);
                sinks.put(type.table(), new TableSink(conn, writer));
            }
            TableSchema trailSchema = TableSchema.load(meta, schema, "zdata_trail_fitting", "cid");
            schemas.put("zdata_trail_fitting", trailSchema);
            PartitionMaintenance.ensureAround(meta, Instant.now().minus(Duration.ofDays(2)),
                    Instant.now().plus(Duration.ofDays(2)));
            trailConn = DriverManager.getConnection(jdbcUrl, user, password);
            trailConn.setAutoCommit(false);

            Random random = new Random(seed);
            VehicleProfile[] pool = BulkDataGenerator.buildVehiclePool(new Random(seed ^ 0x5DEECE66DL), vehiclePoolSize);
            TripPlanner planner = new TripPlanner(network);
            EventFactory factory = new EventFactory();
            PriorityQueue<Scheduled> queue = new PriorityQueue<Scheduled>((a, b) -> {
                int cmp = Long.compare(a.dueMs, b.dueMs);
                return cmp != 0 ? cmp : Long.compare(a.order, b.order);
            });
            Map<String, Instant> vehicleBusyUntil = new HashMap<String, Instant>();
            Map<String, Long> counts = new HashMap<String, Long>();
            long order = 0L;
            double tripCarry = 0D;
            long realStart = System.currentTimeMillis();
            long lastLogMs = realStart;
            long lastTrips = 0L;
            long tripsCreated = 0L;
            long lastTick = realStart;

            LOG.info("demo 演示造数启动: rate={} trips/s, emitWindow={}ms, duration={}s, pool={}, schema={}",
                    tripsPerSecond, emitWindowMs, durationSeconds, pool.length, schema);
            while (true) {
                long nowMs = System.currentTimeMillis();
                long elapsedReal = nowMs - realStart;
                if (durationSeconds > 0 && elapsedReal >= durationSeconds * 1000L) {
                    break;
                }
                double deltaSeconds = Math.max(0D, (nowMs - lastTick) / 1000D);
                lastTick = nowMs;

                // 1) 按频率创建新行程：业务时间落在最近一段真实行程内，出口贴近当前时刻（不产生未来时间）
                tripCarry += deltaSeconds * tripsPerSecond;
                while (tripCarry >= 1D) {
                    tripCarry -= 1D;
                    TripPlan plan = null;
                    Instant nowInstant = Instant.ofEpochMilli(nowMs);
                    Instant entry = nowInstant.minusSeconds(random.nextInt(30));
                    for (int attempt = 0; attempt < 5 && plan == null; attempt++) {
                        VehicleProfile vehicle = pool[random.nextInt(pool.length)];
                        TripPlan candidate = planner.plan(random, entry, vehicle);
                        if (candidate == null) {
                            continue;
                        }
                        Instant busy = vehicleBusyUntil.get(vehicle.getPlateCore());
                        if (busy != null && candidate.getEntryTime().isBefore(busy)) {
                            continue;
                        }
                        // 把整趟行程整体平移到「最近结束」：最晚点 = 当前时间 - 0~5s
                        Instant latest = candidate.getEntryTime();
                        for (TripPoint p : candidate.getPoints()) {
                            if (p.getTime() != null && p.getTime().isAfter(latest)) {
                                latest = p.getTime();
                            }
                        }
                        long aheadSeconds = Duration.between(nowInstant, latest).getSeconds();
                        long shiftBack = Math.max(0L, aheadSeconds) + random.nextInt(6);
                        if (shiftBack > 0) {
                            candidate.shiftSeconds(-shiftBack);
                        }
                        plan = candidate;
                    }
                    if (plan == null) {
                        continue;
                    }
                    Instant exit = plan.getExitTime() == null ? plan.getEntryTime() : plan.getExitTime();
                    vehicleBusyUntil.put(plan.getVehicle().getPlateCore(), exit);
                    List<SimEvent> events = factory.build(plan, random, Instant.ofEpochMilli(nowMs));
                    if (events.isEmpty()) {
                        continue;
                    }
                    events.sort((a, b) -> a.getCaptureTime().compareTo(b.getCaptureTime()));
                    TripState state = new TripState(plan, events.size());
                    int n = events.size();
                    for (int i = 0; i < n; i++) {
                        SimEvent event = events.get(i);
                        if (event.getIngestTime() == null
                                || event.getIngestTime().isBefore(event.getCaptureTime())) {
                            event.setIngestTime(event.getCaptureTime().plusSeconds(1));
                        }
                        // 同一行程的事件在 emitWindow 内匀速释放，保证流水按业务顺序连续到达
                        long dueMs = nowMs + (long) ((i + 1) * (double) emitWindowMs / n);
                        queue.add(new Scheduled(dueMs, order++, event, state));
                    }
                    tripsCreated++;
                }

                // 2) 释放到期的流水并按行程更新轨迹
                int emittedThisTick = 0;
                while (!queue.isEmpty() && queue.peek().dueMs <= nowMs) {
                    Scheduled s = queue.poll();
                    SimEvent event = s.event;
                    TableSink sink = sinks.get(event.getStateType().table());
                    if (sink != null) {
                        sink.write((com.ruoyi.flink.common.jdbc.Payload) event.getPayload());
                        counts.merge(event.getStateType().table(), 1L, Long::sum);
                    }
                    TripState trip = s.trip;
                    trip.emitted++;
                    boolean finalEvent = trip.emitted >= trip.totalEvents;
                    boolean due = finalEvent || nowMs - trip.lastTrailWriteMs >= trailUpdateIntervalMs;
                    if (due) {
                        writeTrail(trailConn, trailSchema, trip.plan,
                                finalEvent ? null : event.getCaptureTime());
                        trip.lastTrailWriteMs = nowMs;
                        counts.merge("zdata_trail_fitting", 1L, Long::sum);
                    }
                    emittedThisTick++;
                }

                // 3) 提交本 tick 写入（COPY 批次 / 轨迹事务）
                if (emittedThisTick > 0) {
                    for (TableSink sink : sinks.values()) {
                        sink.commitIfDirty();
                    }
                    trailConn.commit();
                }

                if (nowMs - lastLogMs >= 5000L) {
                    long tripsDelta = tripsCreated - lastTrips;
                    LOG.info("demo 运行中: trips+{}(累计 {})，待调度事件 {}，本 5s 落库约 {} 条，各表累计 {}",
                            tripsDelta, tripsCreated, queue.size(),
                            counts.values().stream().mapToLong(Long::longValue).sum(),
                            counts);
                    lastLogMs = nowMs;
                    lastTrips = tripsCreated;
                }
                Thread.sleep(50L);
            }
            // 收尾：把已创建行程中仍在窗口内的事件按顺序落完（不等待未来时间，最多等 emitWindow）
            long drainDeadline = System.currentTimeMillis() + emitWindowMs + 500L;
            while (!queue.isEmpty() && System.currentTimeMillis() <= drainDeadline) {
                Scheduled s = queue.poll();
                TableSink sink = sinks.get(s.event.getStateType().table());
                if (sink != null) {
                    sink.write((com.ruoyi.flink.common.jdbc.Payload) s.event.getPayload());
                    counts.merge(s.event.getStateType().table(), 1L, Long::sum);
                }
                s.trip.emitted++;
                if (s.trip.emitted >= s.trip.totalEvents) {
                    writeTrail(trailConn, trailSchema, s.trip.plan, null);
                    counts.merge("zdata_trail_fitting", 1L, Long::sum);
                }
                Thread.sleep(Math.max(1L, emitWindowMs / Math.max(1, s.trip.totalEvents)));
            }
            for (TableSink sink : sinks.values()) {
                sink.commitIfDirty();
            }
            trailConn.commit();
            LOG.info("demo 演示造数结束: 行程 {}，写入行数 {}", tripsCreated, counts);
            return counts;
        } finally {
            Exception failure = null;
            for (TableSink sink : sinks.values()) {
                try {
                    sink.close();
                } catch (Exception e) {
                    if (failure == null) {
                        failure = e;
                    }
                }
            }
            if (trailConn != null) {
                try {
                    trailConn.close();
                } catch (Exception ignored) {
                    // ignore
                }
            }
            try {
                meta.close();
            } catch (Exception ignored) {
                // ignore
            }
            if (failure != null) {
                throw failure;
            }
        }
    }

    /** 把当前行程（按 cutoff 截断，null 表示完整行程）upsert 进轨迹表。 */
    private void writeTrail(Connection conn, TableSchema trailSchema, TripPlan plan, Instant cutoff)
            throws Exception {
        List<TrailPoint> points = new ArrayList<TrailPoint>();
        for (TripPoint point : plan.getPoints()) {
            if (!point.isCaptured() && point.getKind() != TripPoint.Kind.TOLL_ENTRY
                    && point.getKind() != TripPoint.Kind.TOLL_EXIT) {
                continue;
            }
            if (cutoff != null && point.getTime().isAfter(cutoff)) {
                continue;
            }
            TrailPoint tp = new TrailPoint();
            tp.setCaptureTime(point.getTime());
            tp.setPlateNumber(plan.getVehicle().getPlateNumber());
            tp.setStateType(stateTypeOf(point));
            tp.setPointUuid(Hashing.stableUuid(plan.getVehicle().getPlateCore() + "|" + plan.getSalt()
                    + "|" + point.getTime().toEpochMilli() + "|" + point.getKind()));
            tp.setLocationCode(locationCodeOf(point));
            tp.setLocationId(locationIdOf(point));
            tp.setSectionCode(sectionOf(point));
            tp.setOrgCode(orgOf(point));
            tp.setPileNo(pileOf(point));
            tp.setLon(lonOf(point));
            tp.setLat(latOf(point));
            tp.setSpeed(point.getSpeedKmh() > 0 ? point.getSpeedKmh() : null);
            points.add(tp);
        }
        if (points.size() < 2) {
            return;
        }
        String cid = Hashing.trailCid(plan.getVehicle().getPlateCore(), points.get(0).getPointUuid());
        boolean complete = points.get(points.size() - 1).getStateType() == StateType.FEE_STATION_EXIT;
        Instant extime = complete ? plan.getExitTime() : points.get(points.size() - 1).getCaptureTime();
        if (extime == null) {
            extime = plan.getEntryTime();
        }
        String[] encoded = TrailPointCodec.encodeAll(points);

        try (PreparedStatement del = conn.prepareStatement(
                "DELETE FROM " + schema + ".zdata_trail_fitting WHERE cid = ?")) {
            del.setString(1, cid);
            del.executeUpdate();
        }
        String sql = "INSERT INTO " + schema + ".zdata_trail_fitting (cid, enaxlecount, entime, entolllaneid,"
                + " entollstationid, entollstationname, envehicleclass, envehicleid, envehicletype, enweight,"
                + " extime, extolllaneid, extollstationid, extollstationname, exvehicleclass, exvehicleid,"
                + " exvehicletype, exweight, trailpoints, trailtype) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)";
        try (PreparedStatement ins = conn.prepareStatement(sql)) {
            ins.setString(1, cid);
            ins.setInt(2, plan.getVehicle().getAxleCount());
            ins.setTimestamp(3, Timestamp.from(plan.getEntryTime()));
            ins.setString(4, "L1");
            ins.setString(5, plan.getEntryToll().getCode());
            ins.setString(6, plan.getEntryToll().getName());
            ins.setInt(7, plan.getVehicle().getVehicleClass());
            ins.setString(8, plan.getVehicle().getPlateNumber());
            ins.setInt(9, plan.getVehicle().getVehicleTypeCode());
            ins.setInt(10, plan.getVehicle().getWeightKg());
            ins.setTimestamp(11, Timestamp.from(extime));
            if (complete) {
                ins.setString(12, "L2");
                ins.setString(13, plan.getExitToll().getCode());
                ins.setString(14, plan.getExitToll().getName());
                ins.setInt(15, plan.getVehicle().getVehicleClass());
                ins.setString(16, plan.getVehicle().getPlateNumber());
                ins.setInt(17, plan.getVehicle().getVehicleTypeCode());
                ins.setInt(18, plan.getVehicle().getWeightKg());
                ins.setInt(20, 1);
            } else {
                ins.setString(12, null);
                ins.setString(13, null);
                ins.setString(14, null);
                ins.setNull(15, java.sql.Types.SMALLINT);
                ins.setString(16, null);
                ins.setNull(17, java.sql.Types.SMALLINT);
                ins.setNull(18, java.sql.Types.INTEGER);
                ins.setInt(20, 0);
            }
            Array arr = conn.createArrayOf("text", encoded);
            ins.setArray(19, arr);
            ins.executeUpdate();
            arr.free();
        }
    }

    private static StateType stateTypeOf(TripPoint point) {
        switch (point.getKind()) {
            case TOLL_ENTRY:
                return StateType.FEE_STATION_ENTER;
            case TOLL_EXIT:
                return StateType.FEE_STATION_EXIT;
            case SERVICE:
                return StateType.SERVICE_AREA_CAPTURE;
            case BORDER:
                return StateType.PROV_CAPTURE;
            default:
                return StateType.GANTRY_CAPTURE;
        }
    }

    private static String locationCodeOf(TripPoint point) {
        switch (point.getKind()) {
            case TOLL_ENTRY:
            case TOLL_EXIT:
                return "station:" + point.getToll().getCode();
            case SERVICE: {
                String ip = point.getService().getIp();
                return ip != null && !ip.trim().isEmpty()
                        ? "serviceip:" + ip.trim() : "service:" + point.getService().getCode();
            }
            case BORDER:
                return "gantryid:" + point.getGantry().getCode();
            default: {
                String ip = point.getGantry().getIp();
                return ip != null && !ip.trim().isEmpty()
                        ? "gantryip:" + ip.trim() : "gantry:" + point.getGantry().getCode();
            }
        }
    }

    private static String locationIdOf(TripPoint point) {
        switch (point.getKind()) {
            case TOLL_ENTRY:
            case TOLL_EXIT:
                return point.getToll().getCode();
            case SERVICE:
                return point.getService().getCode();
            default:
                return point.getGantry().getCode();
        }
    }

    private static String sectionOf(TripPoint point) {
        switch (point.getKind()) {
            case TOLL_ENTRY:
            case TOLL_EXIT:
                return point.getToll().getSectionCode();
            case SERVICE:
                return null;
            default:
                return point.getGantry().getSectionCode();
        }
    }

    private static String orgOf(TripPoint point) {
        switch (point.getKind()) {
            case TOLL_ENTRY:
            case TOLL_EXIT:
                return point.getToll().getOrgCode();
            case SERVICE:
                return point.getService().getOrgCode();
            default:
                return point.getGantry().getOrgCode();
        }
    }

    private static String pileOf(TripPoint point) {
        switch (point.getKind()) {
            case TOLL_ENTRY:
            case TOLL_EXIT:
                return point.getToll().getPileNo();
            case SERVICE:
                return point.getService().getPileNo();
            default:
                return point.getGantry().getPileNo();
        }
    }

    private static Double lonOf(TripPoint point) {
        switch (point.getKind()) {
            case TOLL_ENTRY:
            case TOLL_EXIT:
                return point.getToll().getLon();
            case SERVICE:
                return point.getService().getLon();
            default:
                return point.getGantry().getLon();
        }
    }

    private static Double latOf(TripPoint point) {
        switch (point.getKind()) {
            case TOLL_ENTRY:
            case TOLL_EXIT:
                return point.getToll().getLat();
            case SERVICE:
                return point.getService().getLat();
            default:
                return point.getGantry().getLat();
        }
    }
}
