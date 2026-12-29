/*
 * @description 轨迹落库 Sink（opt2 表结构）。写入语义为「按 cid 幂等 upsert」：
 *              同一 cid 先删窗口内旧行再插入新行，checkpoint 重放、补点重发都不会产生重复轨迹。
 *              行落 opt2 zdata_trail_fitting：雪花 big_id、站点/车道/车种/车型数值码、
 *              trailpoints_bin（codec v2 二进制，与 Python 迁移逐字节一致）、cid bytea。
 *              与事实行同事务写 opt2 search_sync_outbox（smallint 码表：table_name/op/status），
 *              保证 GaussDB→ES 的一致性有据可依（ES 是派生索引，绝不能由 Flink 双写）。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02（2026-12-26 opt2 39 号设计落地改造）
 */
package com.ruoyi.flink.job.sink;

import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.cdc.OutboxEventId;
import com.ruoyi.flink.common.cdc.TrailOutboxPayload;
import com.ruoyi.flink.common.codec.TrailPointBinaryCodec;
import com.ruoyi.flink.common.codec.TrailPointCodec;
import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.id.SnowflakeIdGenerator;
import com.ruoyi.flink.common.model.TrailFittingRow;
import com.ruoyi.flink.common.model.TrailPoint;
import com.ruoyi.flink.common.util.Json;
import org.apache.flink.api.connector.sink2.Sink;
import org.apache.flink.api.connector.sink2.SinkWriter;
import org.apache.flink.api.connector.sink2.WriterInitContext;
import org.apache.flink.metrics.Counter;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.sql.Timestamp;
import java.sql.Types;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * zdata_trail_fitting（opt2）幂等写入。
 */
public class TrailFittingJdbcSink implements Sink<TrailFittingRow>, SinkWriter<TrailFittingRow> {

    private static final long serialVersionUID = 1L;
    private static final Logger LOG = LoggerFactory.getLogger(TrailFittingJdbcSink.class);

    private static final String INSERT_SQL_COLUMNS =
            " (big_id, extime, entime, en_station_id, ex_station_id, en_lane_id, ex_lane_id,"
                    + " en_axle_count, en_vehicle_class, ex_vehicle_class, en_vehicle_type, ex_vehicle_type,"
                    + " en_weight, ex_weight, trail_type, point_count, plate, trailpoints_bin, cid,"
                    + " version_no, updated_at)"
                    + " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)";

    private static final String PATCH_SQL_COLUMNS =
            " (cid, version_no, created_at, reason, added_points, removed_count, added_count)"
                    + " VALUES (?,?,?,?,?,?,?)";

    private static final String ANCHOR_UPSERT_SQL =
            "INSERT INTO %s.zdata_trail_cid_anchor (cid, extime_anchor, entime, plate, updated_at)"
                    + " VALUES (?,?,?,?,?)"
                    + " ON CONFLICT (cid) DO UPDATE SET extime_anchor = EXCLUDED.extime_anchor,"
                    + " entime = EXCLUDED.entime, plate = EXCLUDED.plate, updated_at = EXCLUDED.updated_at";

    private static final String OUTBOX_SQL_COLUMNS =
            " (id, event_time, created_at, table_name, op, schema_version, status, retry_count,"
                    + " event_id, pk, last_error, payload) VALUES (?,?,?,?,?,?,?,0,?,?,NULL,?)"
                    + " ON CONFLICT (event_id) DO NOTHING";

    private static final Pattern LANE_RE = Pattern.compile("(\\d{2})$");

    private final PipelineOptions options;
    private final int batchSize;
    private final long flushIntervalMs;
    /**
     * 幂等删除窗口。必须覆盖「一条轨迹从首次发布到最终闭合」的最大时间跨度，
     * 否则作业重启丢失 previousExtime 后，旧分区里的同 cid 行删不掉，会产生重复轨迹。
     * 生产按「最长 7 天轨迹 + 1 天」显式固化（sink.trail.delete.window.hours=192），
     * 未显式配置时回退 max-duration + 1 天且不小于 3 天（68 号 §6 P2-10）。
     */
    private final long deleteWindowMs;
    /** v3 新表（entime 月分区）双写开关；切读前与旧表同事务写入，保证两表一致。 */
    private final boolean v3DualWrite;
    private final String v3Table;

    private transient Connection connection;
    private transient PreparedStatement deleteStmt;
    private transient PreparedStatement insertStmt;
    private transient PreparedStatement outboxStmt;
    private transient PreparedStatement outboxDeleteStmt;
    private transient PreparedStatement selectCurrentStmt;
    private transient PreparedStatement selectAnchorStmt;
    private transient PreparedStatement insertPatchStmt;
    private transient PreparedStatement v3InsertStmt;
    private transient PreparedStatement v3DeleteStmt;
    /** 已确认存在的 v3 月分区（YYYYMM），避免每行一次 DDL 探测。 */
    private transient java.util.Set<String> v3EnsuredMonths;
    private transient PreparedStatement upsertAnchorStmt;
    private transient List<TrailFittingRow> buffer;
    private transient long lastFlushAt;
    private transient Counter writtenCounter;
    private transient Counter failedCounter;
    private transient Counter replayCounter;
    private transient boolean outboxEnabled;
    /** open() 里解析一次，flush() 里拼限定名用（序列名必须带 schema）。 */
    private transient String schema;

    /** opt2 维度映射：收费站编码 → dim_toll.toll_id。 */
    private transient Map<String, Integer> tollByCode;
    /** opt2 维度映射：dim_location 的 location_code / name → 位置 id 与回退坐标（×1e6）。 */
    private transient Map<String, TrailPointBinaryCodec.ResolvedLocation> locByCode;
    private transient Map<String, TrailPointBinaryCodec.ResolvedLocation> locByName;
    /** opt2 主键/outbox 主键雪花生成器（workerId = 当前 subtask）。 */
    private transient SnowflakeIdGenerator snowflake;
    /** opt2_code_map 码值（outbox_table/op/status）。 */
    private transient int outboxTableTrailCode;
    private transient int outboxOpUpdateCode;
    private transient int outboxOpDeleteCode;
    private transient int outboxStatusPendingCode;
    /**
     * 位置字典：把轨迹点编码折算成「途经门架/路段名称」。
     * <p>必须在这里加载而不是在聚合算子算好带下来：{@code TrailFittingRow} 要跨算子序列化，
     * 途经摘要若挂在 transient 字段上会在网络传输时被丢掉（实测 outbox 里 0 条带 route_gantries，
     * 但链路上没有任何报错）。sink 手上有 trailpoints，重算一次是最省事且不会丢的做法。</p>
     */
    private transient com.ruoyi.flink.common.dict.Dictionary dictionary;

    public TrailFittingJdbcSink(PipelineOptions options) {
        this.options = options;
        this.batchSize = options.getInt("jdbc.batch.size");
        this.flushIntervalMs = options.getLong("jdbc.flush.interval.ms");
        long windowHours = options.getLong("sink.trail.delete.window.hours");
        this.deleteWindowMs = windowHours > 0L
                ? windowHours * 3600000L
                : Math.max(3L * 86400000L, options.maxTripDurationMs() + 86400000L);
        this.v3DualWrite = options.getBoolean("sink.trail.v3.enabled");
        this.v3Table = options.get("sink.trail.v3.table", "zdata_trail_fitting_v3");
    }

    @Override
    public SinkWriter<TrailFittingRow> createWriter(WriterInitContext context) throws IOException {
        try {
            init(context);
        } catch (Exception e) {
            throw new IOException("轨迹 sink 初始化失败: " + e.getMessage(), e);
        }
        return this;
    }

    private void init(WriterInitContext context) throws Exception {
        int subtask = 0;
        try {
            subtask = context.getTaskInfo().getIndexOfThisSubtask();
        } catch (Exception e) {
            LOG.warn("获取 subtask 序号失败，雪花 workerId 回退 0: {}", e.getMessage());
        }
        initCore(subtask);
        writtenCounter = context.metricGroup().counter("trail.rows.written");
        failedCounter = context.metricGroup().counter("trail.rows.failed");
        replayCounter = context.metricGroup().counter("trail.rows.replay");
    }

    /** 集成测试入口：不走 Flink WriterInitContext，直接连接真实库初始化。 */
    void initForTest(int subtask) throws Exception {
        initCore(subtask);
    }

    private void initCore(int subtask) throws Exception {
        schema = options.schema();
        Class.forName("org.postgresql.Driver");
        connection = DriverManager.getConnection(options.jdbcUrl(), options.jdbcUser(), options.jdbcPassword());
        connection.setAutoCommit(false);
        snowflake = SnowflakeIdGenerator.fromConfig(subtask);
        loadOpt2Dictionaries();
        loadOutboxCodes();
        outboxEnabled = options.getBoolean("sink.outbox.enabled");
        prepareStatements();
        if (v3DualWrite) {
            v3EnsuredMonths = new java.util.HashSet<String>();
            ensureV3Partition(Instant.now());
        }
        if (outboxEnabled) {
            dictionary = com.ruoyi.flink.common.dict.DictionaryLoader.load(options);
            LOG.info("轨迹 Sink 启动: 字典条目={}", dictionary == null ? -1 : dictionary.size());
        }
        buffer = new ArrayList<TrailFittingRow>(batchSize);
        lastFlushAt = System.currentTimeMillis();
        LOG.info("轨迹 Sink 就绪（opt2）: 删除窗口={}h, 收费站映射={}, 位置映射={}/{}, workerId={}, outbox={}, v3双写={}",
                deleteWindowMs / 3600000L, tollByCode.size(), locByCode.size(), locByName.size(),
                snowflake.getWorkerId(), outboxEnabled, v3DualWrite ? v3Table : "off");
    }

    /** 加载 ods_szdn_toll / zdata_location_dict，把编码折算为 ODS 主键 id 与回退坐标。 */
    private void loadOpt2Dictionaries() {
        tollByCode = new HashMap<String, Integer>();
        locByCode = new HashMap<String, TrailPointBinaryCodec.ResolvedLocation>();
        locByName = new HashMap<String, TrailPointBinaryCodec.ResolvedLocation>();
        try (Statement st = connection.createStatement()) {
            try (ResultSet rs = st.executeQuery("SELECT toll_code, id FROM " + schema + ".ods_szdn_toll")) {
                while (rs.next()) {
                    String code = rs.getString(1);
                    if (code != null) {
                        tollByCode.put(code, rs.getInt(2));
                    }
                }
            }
            try (ResultSet rs = st.executeQuery(
                    "SELECT COALESCE(NULLIF(btrim(standard_code),''), raw_code) AS location_code, name, id AS location_id, longitude * 1000000 AS lon, latitude * 1000000 AS lat FROM " + schema + ".zdata_location_dict")) {
                while (rs.next()) {
                    String code = rs.getString(1);
                    String name = rs.getString(2);
                    int lid = rs.getInt(3);
                    Integer lon = rs.getObject(4) == null ? null : (int) Math.round(rs.getDouble(4));
                    Integer lat = rs.getObject(5) == null ? null : (int) Math.round(rs.getDouble(5));
                    TrailPointBinaryCodec.ResolvedLocation loc =
                            new TrailPointBinaryCodec.ResolvedLocation(lid, lon, lat);
                    if (code != null && !locByCode.containsKey(code)) {
                        locByCode.put(code, loc);
                    }
                    if (name != null && !locByName.containsKey(name)) {
                        locByName.put(name, loc);
                    }
                }
            }
        } catch (Exception e) {
            LOG.warn("加载 opt2 维度映射失败（站点/位置将退化为 NULL/跳点）: {}", e.getMessage());
        }
    }

    /** 加载 outbox 码表值（opt2_code_map），缺省 2/2/3/0 与 002_dict_seed.sql 一致。 */
    private void loadOutboxCodes() {
        outboxTableTrailCode = 2;
        outboxOpUpdateCode = 2;
        outboxOpDeleteCode = 3;
        outboxStatusPendingCode = 0;
        try (Statement st = connection.createStatement();
             ResultSet rs = st.executeQuery("SELECT domain, raw_value, code FROM " + schema
                     + ".opt2_code_map WHERE domain IN ('outbox_table','outbox_op','outbox_status')")) {
            while (rs.next()) {
                String domain = rs.getString(1);
                String raw = rs.getString(2);
                int code = rs.getInt(3);
                if ("outbox_table".equals(domain) && "zdata_trail_fitting".equals(raw)) {
                    outboxTableTrailCode = code;
                } else if ("outbox_op".equals(domain) && "U".equals(raw)) {
                    outboxOpUpdateCode = code;
                } else if ("outbox_op".equals(domain) && "D".equals(raw)) {
                    outboxOpDeleteCode = code;
                } else if ("outbox_status".equals(domain) && "PENDING".equals(raw)) {
                    outboxStatusPendingCode = code;
                }
            }
        } catch (Exception e) {
            LOG.warn("加载 opt2_code_map outbox 码值失败，使用默认码值: {}", e.getMessage());
        }
    }

    private void prepareStatements() throws SQLException {
        deleteStmt = connection.prepareStatement(
                "DELETE FROM " + schema + ".zdata_trail_fitting WHERE cid = ? AND extime >= ? AND extime < ?");
        insertStmt = connection.prepareStatement(
                "INSERT INTO " + schema + ".zdata_trail_fitting" + INSERT_SQL_COLUMNS);
        if (v3DualWrite) {
            v3InsertStmt = connection.prepareStatement(
                    "INSERT INTO " + schema + "." + v3Table + INSERT_SQL_COLUMNS);
            v3DeleteStmt = connection.prepareStatement(
                    "DELETE FROM " + schema + "." + v3Table + " WHERE cid = ? AND extime >= ? AND extime < ?");
        }
        selectCurrentStmt = connection.prepareStatement(
                "SELECT version_no, trailpoints_bin FROM " + schema + ".zdata_trail_fitting"
                        + " WHERE cid = ? AND extime >= ? AND extime < ? LIMIT 1");
        selectAnchorStmt = connection.prepareStatement(
                "SELECT extime_anchor FROM " + schema + ".zdata_trail_cid_anchor WHERE cid = ?");
        insertPatchStmt = connection.prepareStatement(
                "INSERT INTO " + schema + ".zdata_trail_fitting_patch" + PATCH_SQL_COLUMNS);
        upsertAnchorStmt = connection.prepareStatement(String.format(ANCHOR_UPSERT_SQL, schema));
        if (outboxEnabled) {
            outboxStmt = connection.prepareStatement(
                    "INSERT INTO " + schema + ".search_sync_outbox" + OUTBOX_SQL_COLUMNS);
            outboxDeleteStmt = connection.prepareStatement(
                    "INSERT INTO " + schema + ".search_sync_outbox" + OUTBOX_SQL_COLUMNS);
        }
    }

    @Override
    public void write(TrailFittingRow value, SinkWriter.Context context) throws IOException {
        try {
            buffer.add(value);
            long now = System.currentTimeMillis();
            if (buffer.size() >= batchSize || now - lastFlushAt >= flushIntervalMs) {
                flush();
            }
        } catch (Exception e) {
            throw new IOException("轨迹写入失败: " + e.getMessage(), e);
        }
    }

    /**
     * 尾批兜底：与 RawOdsJdbcSink 同源缺陷。invoke 的定时 flush 只有下一条轨迹到达时
     * 才会检查；低流量场景下最后一条轨迹（或同 cid 的最新版本）会一直留在内存，
     * 表现为「作业 RUNNING、ODS 可见、但轨迹表停在旧版本/1 个点」。
     * 在 checkpoint（默认 30s）时同步 flush，最迟一个周期内可见。
     */
    @Override
    public void flush(boolean endOfInput) throws IOException {
        try {
            flush();
        } catch (Exception e) {
            throw new IOException("轨迹 flush 失败: " + e.getMessage(), e);
        }
    }

    private synchronized void flush() throws Exception {
        if (buffer.isEmpty()) {
            return;
        }
        int attempt = 0;
        while (true) {
            try {
                writeBatch(buffer);
                if (writtenCounter != null) {
                    writtenCounter.inc(buffer.size());
                }
                buffer.clear();
                lastFlushAt = System.currentTimeMillis();
                return;
            } catch (SQLException e) {
                attempt++;
                if (failedCounter != null) {
                    failedCounter.inc();
                }
                LOG.error("轨迹批量写入失败（第 {} 次）: {}", attempt, e.getMessage());
                try {
                    connection.rollback();
                } catch (SQLException ignored) {
                    // 连接已损坏时由下一轮重连处理
                }
                if (attempt >= 3) {
                    throw new IllegalStateException("轨迹写入连续失败，作业将失败以触发 checkpoint 回放", e);
                }
                Thread.sleep(200L * attempt);
                reconnect();
            }
        }
    }

    private void writeBatch(List<TrailFittingRow> rows) throws SQLException {
        // 同一批次内可能包含同一条轨迹的多个版本（如先发布开区间、随后闭合发布）。
        // 批量执行时 DELETE 全部先于 INSERT，若不去重会把两个版本都插入，造成 cid 重复。
        Map<String, TrailFittingRow> latest = new LinkedHashMap<String, TrailFittingRow>();
        for (TrailFittingRow row : rows) {
            latest.put(row.getCid(), row);
        }
        for (TrailFittingRow row : latest.values()) {
            Instant extime = row.getExtime() == null ? Instant.now() : row.getExtime();
            byte[] cidBytes = TrailPointBinaryCodec.parseUuid16(row.getCid());
            if (cidBytes == null) {
                throw new SQLException("非法 cid（需 32 位 hex）: " + row.getCid());
            }
            UUID cidUuid = toUuid(cidBytes);
            byte[] pointsBlob = encodePoints(row.getTrailpoints());
            int pointCount = pointsBlob.length > 1 ? (pointsBlob[1] & 0xFF) : 0;

            // 删除窗口以锚点表为准：extime 漂移（补点/回填）时仍能命中旧当前态；
            // 无锚点（首次写入）时退回当前 extime。窗口仍覆盖 deleteWindowMs + 1 天。
            Instant anchor = lookupAnchor(cidUuid, extime);
            Instant lower = anchor.minusMillis(deleteWindowMs);
            Instant upper = anchor.plusMillis(deleteWindowMs + 86400000L);

            // 读当前态做重放判定与版本递增：点集完全一致 = REPLAY，不删不插不产版本
            Integer oldVersion = null;
            byte[] oldBlob = null;
            selectCurrentStmt.setObject(1, cidUuid);
            selectCurrentStmt.setTimestamp(2, Timestamp.from(lower));
            selectCurrentStmt.setTimestamp(3, Timestamp.from(upper));
            try (ResultSet rs = selectCurrentStmt.executeQuery()) {
                if (rs.next()) {
                    oldVersion = rs.getInt(1);
                    oldBlob = rs.getBytes(2);
                }
            }
            int version = 1;
            if (oldBlob != null) {
                List<TrailPointBinaryCodec.BinaryPoint> newPoints = TrailPointBinaryCodec.decodeAny(pointsBlob);
                Set<String> oldKeys = pointKeys(oldBlob);
                List<TrailPointBinaryCodec.BinaryPoint> added =
                        new ArrayList<TrailPointBinaryCodec.BinaryPoint>();
                for (TrailPointBinaryCodec.BinaryPoint point : newPoints) {
                    if (!oldKeys.contains(hexKey(point.getUuid16()))) {
                        added.add(point);
                    }
                }
                int addedCount = added.size();
                int removedCount = oldKeys.size() - (newPoints.size() - addedCount);
                if (addedCount == 0 && removedCount == 0) {
                    if (replayCounter != null) {
                        replayCounter.inc();
                    }
                    continue;
                }
                version = (oldVersion == null ? 1 : oldVersion) + 1;
                insertPatchStmt.setObject(1, cidUuid);
                insertPatchStmt.setInt(2, version);
                insertPatchStmt.setTimestamp(3, Timestamp.from(Instant.now()));
                insertPatchStmt.setString(4, removedCount == 0 ? "LATE_POINT" : "BACKFILL");
                insertPatchStmt.setBytes(5, TrailPointBinaryCodec.encodeV3(added));
                insertPatchStmt.setShort(6, (short) removedCount);
                insertPatchStmt.setShort(7, (short) addedCount);
                insertPatchStmt.addBatch();
            }

            bindDelete(deleteStmt, cidUuid, lower, upper);

            Instant previous = row.getPreviousExtime();
            Instant previousDay = null;
            if (previous != null && !startOfDay(previous).equals(startOfDay(anchor))) {
                previousDay = startOfDay(previous);
                bindDelete(deleteStmt, cidUuid, previousDay, previousDay.plusSeconds(86400));
            }

            if (v3DualWrite) {
                ensureV3Partition(extime);
            }
            long bigId = snowflake.nextId();
            String plate = normalizedPlate(row);
            bindInsert(insertStmt, row, extime, cidUuid, pointsBlob, pointCount, plate, version, bigId);
            if (v3DualWrite) {
                // v3 新表（entime 月分区）同事务双写：同一 big_id/cid/版本，切读前后两表一致
                bindInsert(v3InsertStmt, row, extime, cidUuid, pointsBlob, pointCount, plate, version, bigId);
            }

            // 锚点表：cid → (extime_anchor, entime)，供下次 DELETE 分区裁剪
            upsertAnchorStmt.setObject(1, cidUuid);
            upsertAnchorStmt.setTimestamp(2, Timestamp.from(anchor));
            setTimestamp(upsertAnchorStmt, 3, row.getEntime());
            if (plate == null) {
                upsertAnchorStmt.setNull(4, Types.VARCHAR);
            } else {
                upsertAnchorStmt.setString(4, plate);
            }
            upsertAnchorStmt.setTimestamp(5, new Timestamp(System.currentTimeMillis()));
            upsertAnchorStmt.addBatch();

            if (outboxEnabled) {
                String payload = outboxPayload(row, dictionary);
                String cidHex = row.getCid().replace("-", "").toLowerCase();
                if (previous != null && !monthKey(previous).equals(monthKey(extime))) {
                    // 旧月先删、新月后写：outbox id 递增，sink 按序应用，最终只保留新月文档
                    // 带上雪花序号：同一 cid 的 extime 来回改时，内容相同的第二条 D 不会被去重吞掉
                    bindOutbox(outboxDeleteStmt, cidHex, previous, "D", null,
                            OutboxEventId.of(row.getCid(), previous.toEpochMilli(), "D",
                                    String.valueOf(snowflake.nextId())));
                    outboxDeleteStmt.addBatch();
                }
                bindOutbox(outboxStmt, cidHex, extime, "U", payload,
                        OutboxEventId.of(row.getCid(), extime.toEpochMilli(), "U", payload));
                outboxStmt.addBatch();
            }
        }
        deleteStmt.executeBatch();
        insertStmt.executeBatch();
        if (v3DualWrite) {
            v3DeleteStmt.executeBatch();
            v3InsertStmt.executeBatch();
        }
        insertPatchStmt.executeBatch();
        upsertAnchorStmt.executeBatch();
        if (outboxEnabled) {
            outboxDeleteStmt.executeBatch();
            outboxStmt.executeBatch();
        }
        connection.commit();
    }

    /**
     * 确保 v3 表当月分区存在：按 UTC 与 +08 两个口径各探一次（分区键为 timestamp without time zone，
     * 批量造数按 UTC 写入、实时链路按本地时区写入，两个口径都建分区可避免行落进 DEFAULT 分区）。
     */
    private void ensureV3Partition(Instant t) throws SQLException {
        if (t == null || v3EnsuredMonths == null) {
            return;
        }
        java.time.ZoneId[] zones = {java.time.ZoneOffset.UTC, ZoneId.of("Asia/Shanghai")};
        for (java.time.ZoneId zone : zones) {
            String month = t.atZone(zone).format(java.time.format.DateTimeFormatter.ofPattern("yyyyMM"));
            if (v3EnsuredMonths.contains(month)) {
                continue;
            }
            try (PreparedStatement ps = connection.prepareStatement(
                    "SELECT " + schema + ".ensure_trail_v3_partition_month(to_date(?, 'YYYYMM'))")) {
                ps.setString(1, month);
                ps.execute();
            }
            v3EnsuredMonths.add(month);
        }
    }

    /** 绑定 DELETE 窗口（旧表与 v3 表共用同一绑定顺序）。 */
    private void bindDelete(PreparedStatement ps, UUID cidUuid, Instant from, Instant to) throws SQLException {
        ps.setObject(1, cidUuid);
        ps.setTimestamp(2, Timestamp.from(from));
        ps.setTimestamp(3, Timestamp.from(to));
        ps.addBatch();
        if (ps == deleteStmt && v3DualWrite) {
            v3DeleteStmt.setObject(1, cidUuid);
            v3DeleteStmt.setTimestamp(2, Timestamp.from(from));
            v3DeleteStmt.setTimestamp(3, Timestamp.from(to));
            v3DeleteStmt.addBatch();
        }
    }

    /** 绑定一行轨迹插入（21 列，旧表与 v3 表列序完全一致）。 */
    private void bindInsert(PreparedStatement ps, TrailFittingRow row, Instant extime, UUID cidUuid,
                            byte[] pointsBlob, int pointCount, String plate, int version, long bigId)
            throws SQLException {
        ps.setLong(1, bigId);
        ps.setTimestamp(2, Timestamp.from(extime));
        setTimestamp(ps, 3, row.getEntime());
        setSmallInt(ps, 4, tollByCode.get(row.getEntollstationid()));
        setSmallInt(ps, 5, tollByCode.get(row.getExtollstationid()));
        setSmallInt(ps, 6, laneId(row.getEntolllaneid()));
        setSmallInt(ps, 7, laneId(row.getExtolllaneid()));
        setSmallInt(ps, 8, row.getEnaxlecount());
        setSmallInt(ps, 9, row.getEnvehicleclass());
        setSmallInt(ps, 10, row.getExvehicleclass());
        setSmallInt(ps, 11, row.getEnvehicletype());
        setSmallInt(ps, 12, row.getExvehicletype());
        setInt(ps, 13, row.getEnweight());
        setInt(ps, 14, row.getExweight());
        setSmallInt(ps, 15, row.getTrailtype());
        ps.setShort(16, (short) pointCount);
        if (plate == null) {
            ps.setNull(17, Types.VARCHAR);
        } else {
            ps.setString(17, plate);
        }
        ps.setBytes(18, pointsBlob);
        ps.setObject(19, cidUuid);
        ps.setShort(20, (short) Math.min(version, Short.MAX_VALUE));
        ps.setTimestamp(21, new Timestamp(System.currentTimeMillis()));
        ps.addBatch();
    }

    private Instant lookupAnchor(UUID cid, Instant fallback) throws SQLException {
        selectAnchorStmt.setObject(1, cid);
        try (ResultSet rs = selectAnchorStmt.executeQuery()) {
            if (rs.next()) {
                Timestamp ts = rs.getTimestamp(1);
                if (ts != null) {
                    return ts.toInstant();
                }
            }
        }
        return fallback;
    }

    /** 16 字节原始 cid → java.util.UUID（patch/anchor 表 cid 列为 uuid）。 */
    private static UUID toUuid(byte[] bytes) {
        long msb = 0L;
        long lsb = 0L;
        for (int i = 0; i < 8; i++) {
            msb = (msb << 8) | (bytes[i] & 0xffL);
        }
        for (int i = 8; i < 16; i++) {
            lsb = (lsb << 8) | (bytes[i] & 0xffL);
        }
        return new UUID(msb, lsb);
    }

    private static String hexKey(byte[] uuid16) {
        if (uuid16 == null) {
            return "";
        }
        char[] out = new char[uuid16.length * 2];
        final char[] hex = "0123456789abcdef".toCharArray();
        for (int i = 0; i < uuid16.length; i++) {
            int v = uuid16[i] & 0xFF;
            out[i * 2] = hex[v >>> 4];
            out[i * 2 + 1] = hex[v & 0x0F];
        }
        return new String(out);
    }

    /** 当前态点集 → sourceKey 集合（v1/v2/v3 均可读）。 */
    private static Set<String> pointKeys(byte[] blob) {
        Set<String> keys = new java.util.HashSet<String>();
        for (TrailPointBinaryCodec.BinaryPoint point : TrailPointBinaryCodec.decodeAny(blob)) {
            keys.add(hexKey(point.getUuid16()));
        }
        return keys;
    }

    /** 绑定 opt2 search_sync_outbox 一行（id 雪花、event_id 使用事件时间 UUIDv7）。 */
    private void bindOutbox(PreparedStatement ps, String cidHex, Instant eventTime, String op,
                            String payload, String eventIdSeed) throws SQLException {
        ps.setLong(1, snowflake.nextId());
        ps.setTimestamp(2, Timestamp.from(eventTime));
        ps.setTimestamp(3, new Timestamp(System.currentTimeMillis()));
        ps.setShort(4, (short) outboxTableTrailCode);
        ps.setShort(5, (short) ("D".equals(op) ? outboxOpDeleteCode : outboxOpUpdateCode));
        ps.setShort(6, (short) 2);
        ps.setShort(7, (short) outboxStatusPendingCode);
        UUID eventId = com.ruoyi.flink.common.util.UuidV7.fromSeed(eventTime.toEpochMilli(), eventIdSeed);
        ps.setObject(8, eventId);
        ps.setString(9, cidHex);
        if (payload == null) {
            ps.setNull(10, Types.VARCHAR);
        } else {
            ps.setString(10, payload);
        }
    }

    /** 轨迹点 JSON 数组 → codec v3 字节流（8 态；无法定位的点按迁移口径跳过）。 */
    private byte[] encodePoints(String[] points) {
        if (points == null || points.length == 0) {
            return new byte[]{TrailPointBinaryCodec.VERSION_V3, 0};
        }
        List<TrailPoint> decoded = TrailPointCodec.decodeAll(points);
        return TrailPointBinaryCodec.encodeTrailPointsV3(decoded,
                new TrailPointBinaryCodec.LocationResolver() {
                    @Override
                    public TrailPointBinaryCodec.ResolvedLocation resolve(TrailPoint point) {
                        String lid = point.getLocationId();
                        String code = point.getLocationCode();
                        if (lid != null && locByCode.containsKey(lid)) {
                            return locByCode.get(lid);
                        }
                        if (code != null && locByCode.containsKey(code)) {
                            return locByCode.get(code);
                        }
                        if (lid != null && locByName.containsKey(lid)) {
                            return locByName.get(lid);
                        }
                        if (code != null && locByName.containsKey(code)) {
                            return locByName.get(code);
                        }
                        return null;
                    }
                });
    }

    /** 车牌：优先出口车牌，去掉 `_颜色` 后缀并截断 16 字符。 */
    private static String normalizedPlate(TrailFittingRow row) {
        String raw = row.getExvehicleid();
        if (raw == null || raw.trim().isEmpty()) {
            raw = row.getEnvehicleid();
        }
        if (raw == null) {
            return null;
        }
        int sep = raw.indexOf('_');
        if (sep >= 0) {
            raw = raw.substring(0, sep);
        }
        raw = raw.trim();
        if (raw.isEmpty()) {
            return null;
        }
        return raw.length() > 16 ? raw.substring(0, 16) : raw;
    }

    /** 车道 id：取车道编码末尾两位数字（与 migrate_opt2.transform_trail 一致）。 */
    private static Integer laneId(String lane) {
        if (lane == null || lane.trim().isEmpty()) {
            return null;
        }
        Matcher m = LANE_RE.matcher(lane.trim());
        return m.find() ? Integer.valueOf(m.group(1)) : null;
    }

    private static String monthKey(Instant instant) {
        return instant.atZone(ZoneId.of("Asia/Shanghai"))
                .format(java.time.format.DateTimeFormatter.ofPattern("yyyyMM"));
    }

    /**
     * 生成 ES 用的检索摘要（ES 不存 trailpoints 大字段）。
     * <p>字段清单由 {@link TrailOutboxPayload} 统一给出，不在本类手写——之前手写 9 个字段，
     * 结果 entollstationid/轴数/车型/重量/车道 全都没进 ES，按入口站 ID 或重量检索轨迹永远查不到，
     * 而链路上没有任何报错（strict 模板只拒绝「多字段」，不拒绝「少字段」）。
     */
    static String outboxPayload(TrailFittingRow row) {
        return outboxPayload(row, null);
    }

    /**
     * @param dictionary 位置字典；为 null 时跳过途经摘要（单测里不需要，也不该因此失败）
     */
    static String outboxPayload(TrailFittingRow row, com.ruoyi.flink.common.dict.Dictionary dictionary) {
        String[] points = row.getTrailpoints();
        com.ruoyi.flink.common.model.TrailRouteSummary route = dictionary == null || points == null
                ? com.ruoyi.flink.common.model.TrailRouteSummary.empty()
                : com.ruoyi.flink.common.model.TrailRouteSummary.of(
                        com.ruoyi.flink.common.codec.TrailPointCodec.decodeAll(points), dictionary);
        return TrailOutboxPayload.of(row.toColumnMap(),
                points == null ? 0 : points.length,
                edgePointTime(points, true),
                edgePointTime(points, false),
                route.gantries(),
                route.sections(),
                route.roads(),
                route.orgs(),
                route.truncated());
    }

    private static String edgePointTime(String[] points, boolean first) {
        if (points == null || points.length == 0) {
            return null;
        }
        String raw = points[first ? 0 : points.length - 1];
        try {
            JsonNode node = Json.readTree(raw);
            return node.hasNonNull("captureTime") ? node.get("captureTime").asText() : null;
        } catch (Exception e) {
            // 单个点坏掉不该让整条 outbox 事件失败；verifier 会以 BAD_POINT_JSON 报出来
            LOG.debug("解析轨迹点时间失败，跳过首末点时间: {}", e.getMessage());
            return null;
        }
    }

    private void setSmallInt(PreparedStatement ps, int index, Integer value) throws SQLException {
        if (value == null) {
            ps.setNull(index, Types.SMALLINT);
        } else {
            ps.setShort(index, value.shortValue());
        }
    }

    private void setInt(PreparedStatement ps, int index, Integer value) throws SQLException {
        if (value == null) {
            ps.setNull(index, Types.INTEGER);
        } else {
            ps.setInt(index, value);
        }
    }

    private void setTimestamp(PreparedStatement ps, int index, Instant value) throws SQLException {
        if (value == null) {
            ps.setNull(index, Types.TIMESTAMP);
        } else {
            ps.setTimestamp(index, Timestamp.from(value));
        }
    }

    private Instant startOfDay(Instant instant) {
        LocalDate date = instant.atZone(ZoneId.of("Asia/Shanghai")).toLocalDate();
        return date.atStartOfDay(ZoneId.of("Asia/Shanghai")).toInstant();
    }

    private void reconnect() throws SQLException {
        closeQuietly();
        connection = DriverManager.getConnection(options.jdbcUrl(), options.jdbcUser(), options.jdbcPassword());
        connection.setAutoCommit(false);
        prepareStatements();
    }

    private static final java.util.concurrent.ExecutorService FLUSH_POOL =
            java.util.concurrent.Executors.newCachedThreadPool(r -> {
                Thread t = new Thread(r, "trail-sink-close-flush");
                t.setDaemon(true);
                return t;
            });
    private static final long FLUSH_TIMEOUT_MS = 15_000L;

    @Override
    public void close() throws Exception {
        try {
            // 同 RawOdsJdbcSink：cancel 阶段限时 flush，防止 DB 慢/连接僵死卡住 task 关闭线程，
            // 导致 slot 不释放、后续作业停摆（实测 BUG）。
            if (!buffer.isEmpty()) {
                java.util.concurrent.Future<?> f = FLUSH_POOL.submit(
                        (java.util.concurrent.Callable<Void>) () -> { flush(); return null; });
                try {
                    f.get(FLUSH_TIMEOUT_MS, java.util.concurrent.TimeUnit.MILLISECONDS);
                } catch (java.util.concurrent.TimeoutException te) {
                    LOG.warn("close 阶段 flush 超时 {}ms，放弃在途批次 {} 条（由 checkpoint 恢复兜底）",
                            FLUSH_TIMEOUT_MS, buffer.size());
                    f.cancel(true);
                } catch (java.util.concurrent.ExecutionException ee) {
                    throw new Exception(ee.getCause());
                }
            }
        } finally {
            closeQuietly();
        }
    }

    private void closeQuietly() {
        try {
            if (deleteStmt != null) {
                deleteStmt.close();
            }
            if (insertStmt != null) {
                insertStmt.close();
            }
            if (outboxStmt != null) {
                outboxStmt.close();
            }
            if (outboxDeleteStmt != null) {
                outboxDeleteStmt.close();
            }
            if (selectCurrentStmt != null) {
                selectCurrentStmt.close();
            }
            if (selectAnchorStmt != null) {
                selectAnchorStmt.close();
            }
            if (insertPatchStmt != null) {
                insertPatchStmt.close();
            }
            if (v3InsertStmt != null) {
                v3InsertStmt.close();
            }
            if (v3DeleteStmt != null) {
                v3DeleteStmt.close();
            }
            if (upsertAnchorStmt != null) {
                upsertAnchorStmt.close();
            }
            if (connection != null) {
                connection.close();
            }
        } catch (SQLException e) {
            LOG.warn("关闭轨迹 Sink 连接失败: {}", e.getMessage());
        }
    }
}
