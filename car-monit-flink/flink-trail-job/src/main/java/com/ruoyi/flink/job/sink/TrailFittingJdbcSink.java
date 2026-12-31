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

    private static final String INSERT_TUPLE =
            "(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)";

    private static final String INSERT_COLUMN_LIST =
            " (big_id, extime, entime, en_station_id, ex_station_id, en_lane_id, ex_lane_id,"
                    + " en_axle_count, en_vehicle_class, ex_vehicle_class, en_vehicle_type, ex_vehicle_type,"
                    + " en_weight, ex_weight, trail_type, point_count, plate, trailpoints_bin, cid,"
                    + " version_no, updated_at)";

    private static final String INSERT_SQL_COLUMNS = INSERT_COLUMN_LIST + " VALUES " + INSERT_TUPLE;

    private static final String PATCH_SQL_COLUMNS =
            " (cid, version_no, created_at, reason, added_points, removed_count, added_count)"
                    + " VALUES (?,?,?,?,?,?,?)";

    private static final String ANCHOR_INSERT_HEAD =
            "INSERT INTO %s.zdata_trail_cid_anchor (cid, extime_anchor, entime, plate, updated_at) VALUES ";
    private static final String ANCHOR_TUPLE = "(?,?,?,?,?)";
    private static final String ANCHOR_UPSERT_TAIL =
            " ON CONFLICT (cid) DO UPDATE SET extime_anchor = EXCLUDED.extime_anchor,"
                    + " entime = EXCLUDED.entime, plate = EXCLUDED.plate, updated_at = EXCLUDED.updated_at";

    private static final String OUTBOX_INSERT_HEAD =
            "INSERT INTO %s.search_sync_outbox (id, event_time, created_at, table_name, op, schema_version,"
                    + " status, retry_count, event_id, pk, last_error, payload) VALUES ";
    private static final String OUTBOX_TUPLE = "(?,?,?,?,?,?,?,0,?,?,NULL,?)";
    private static final String OUTBOX_CONFLICT_TAIL = " ON CONFLICT (event_id) DO NOTHING";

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
    private transient PreparedStatement insertPatchStmt;
    private transient PreparedStatement selectCurrentBatchStmt;
    private transient PreparedStatement selectAnchorBatchStmt;
    private transient PreparedStatement deleteByCidsStmt;
    private transient PreparedStatement v3DeleteByCidsStmt;
    /** 批量 SQL 分块大小（cid = ANY(?) 与多值 VALUES 共用一个上限，兼顾绑定参数数与往返次数）。 */
    private final int sqlChunkSize;
    /** 可选：当前态批量反查 cid=ANY(?) 时附加 entime 宽窗口（天），用于分区裁剪减少 Append 子分区数；<=0 不附加。 */
    private final long lookupEntimeWindowMs;
    private transient Map<Integer, PreparedStatement> insertBatchStmts;
    private transient Map<Integer, PreparedStatement> v3InsertBatchStmts;
    private transient Map<Integer, PreparedStatement> anchorUpsertBatchStmts;
    private transient Map<Integer, PreparedStatement> outboxBatchStmts;
    private transient Map<String, PreparedStatement> singleRowInsertPs;
    /** 已确认存在的 v3 月分区（YYYYMM），避免每行一次 DDL 探测。 */
    private transient java.util.Set<String> v3EnsuredMonths;
    private transient List<TrailFittingRow> buffer;
    private transient long lastFlushAt;
    private transient Counter writtenCounter;
    private transient Counter failedCounter;
    private transient Counter replayCounter;
    private transient long skippedIncompleteTrails;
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
        this.sqlChunkSize = Math.max(10, Math.min(2000,
                Integer.parseInt(options.get("sink.trail.sql.chunk.size", "500"))));
        double lookupWinDays = Double.parseDouble(options.get("trail.lookup.entime.window.days", "0"));
        this.lookupEntimeWindowMs = lookupWinDays > 0 ? (long) (lookupWinDays * 86400000D) : 0L;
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
                    "SELECT standard_code, raw_code, name, id AS location_id, longitude * 1000000 AS lon, latitude * 1000000 AS lat FROM " + schema + ".zdata_location_dict")) {
                while (rs.next()) {
                    String standardCode = rs.getString(1);
                    String rawCode = rs.getString(2);
                    String name = rs.getString(3);
                    int lid = rs.getInt(4);
                    Integer lon = rs.getObject(5) == null ? null : (int) Math.round(rs.getDouble(5));
                    Integer lat = rs.getObject(6) == null ? null : (int) Math.round(rs.getDouble(6));
                    TrailPointBinaryCodec.ResolvedLocation loc =
                            new TrailPointBinaryCodec.ResolvedLocation(lid, lon, lat);
                    // standard_code（如门架编码 S006...）与 raw_code（如 gantryip:36.x）都必须入索引：
                    // 上游未解析 IP 时 locationCode=raw_code、locationId=裸 IP，漏掉任一键都会让 codec 丢点。
                    for (String key : new String[]{standardCode, rawCode}) {
                        if (key != null && !key.trim().isEmpty() && !locByCode.containsKey(key)) {
                            locByCode.put(key, loc);
                        }
                    }
                    if (rawCode != null) {
                        int colon = rawCode.indexOf(':');
                        if (colon > 0 && colon + 1 < rawCode.length()) {
                            String bare = rawCode.substring(colon + 1);
                            if (!locByCode.containsKey(bare)) {
                                locByCode.put(bare, loc);
                            }
                        }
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
        selectCurrentBatchStmt = connection.prepareStatement(
                "SELECT cid, version_no, trailpoints_bin FROM " + schema + ".zdata_trail_fitting"
                        + " WHERE cid = ANY(?)"
                        + (lookupEntimeWindowMs > 0 ? " AND entime >= ? AND entime < ?" : ""));
        selectAnchorBatchStmt = connection.prepareStatement(
                "SELECT cid, extime_anchor FROM " + schema + ".zdata_trail_cid_anchor WHERE cid = ANY(?)");
        deleteByCidsStmt = connection.prepareStatement(
                "DELETE FROM " + schema + ".zdata_trail_fitting WHERE cid = ANY(?)");
        insertPatchStmt = connection.prepareStatement(
                "INSERT INTO " + schema + ".zdata_trail_fitting_patch" + PATCH_SQL_COLUMNS);
        if (v3DualWrite) {
            v3DeleteByCidsStmt = connection.prepareStatement(
                    "DELETE FROM " + schema + "." + v3Table + " WHERE cid = ANY(?)");
        }
        insertBatchStmts = new HashMap<Integer, PreparedStatement>();
        v3InsertBatchStmts = new HashMap<Integer, PreparedStatement>();
        anchorUpsertBatchStmts = new HashMap<Integer, PreparedStatement>();
        outboxBatchStmts = new HashMap<Integer, PreparedStatement>();
        singleRowInsertPs = new HashMap<String, PreparedStatement>();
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
        List<TrailFittingRow> validRows = new ArrayList<TrailFittingRow>(latest.size());
        List<UUID> allCids = new ArrayList<UUID>(latest.size());
        for (TrailFittingRow row : latest.values()) {
            if (row.getEntime() == null || row.getExtime() == null) {
                skippedIncompleteTrails++;
                if (skippedIncompleteTrails <= 10 || skippedIncompleteTrails % 10000L == 0) {
                    LOG.warn("跳过 entime/extime 为空的残缺轨迹片段(累计 {}): cid={}",
                            skippedIncompleteTrails, row.getCid());
                }
                continue;
            }
            byte[] cidBytes = TrailPointBinaryCodec.parseUuid16(row.getCid());
            if (cidBytes == null) {
                throw new SQLException("非法 cid（需 32 位 hex）: " + row.getCid());
            }
            validRows.add(row);
            allCids.add(toUuid(cidBytes));
        }
        if (validRows.isEmpty()) {
            connection.commit();
            return;
        }

        // 批量预取锚点与当前态：把每行 2 次单条 SELECT 降为每 chunk 各 1 次 ANY(?) 查询。
        Map<UUID, Instant> anchors = batchLookupAnchors(allCids);
        // 当前态按 cid = ANY(?) 走各分区 cid_idx 精确查找：不加 entime 窗口过滤，
        // 避免大幅跨月漂移（如跨年跳变超过窗口）查不到旧行而误判为 version=1。
        Instant winMinEnt = null;
        Instant winMaxEnt = null;
        if (lookupEntimeWindowMs > 0L) {
            for (TrailFittingRow r : validRows) {
                Instant en = r.getEntime();
                if (en == null) {
                    continue;
                }
                if (winMinEnt == null || en.isBefore(winMinEnt)) {
                    winMinEnt = en;
                }
                if (winMaxEnt == null || en.isAfter(winMaxEnt)) {
                    winMaxEnt = en;
                }
            }
            if (winMinEnt != null) {
                winMinEnt = winMinEnt.minusMillis(lookupEntimeWindowMs);
                winMaxEnt = winMaxEnt.plusMillis(lookupEntimeWindowMs);
            }
        }
        Map<UUID, Object[]> currents = batchLookupCurrents(allCids, winMinEnt, winMaxEnt);

        List<UUID> deleteCids = new ArrayList<UUID>(validRows.size());
        List<Object[]> anchorTuples = new ArrayList<Object[]>(validRows.size());
        List<Object[]> outboxDeleteTuples = new ArrayList<Object[]>();
        List<Object[]> outboxTuples = new ArrayList<Object[]>();
        List<Object[]> insertTuples = new ArrayList<Object[]>(validRows.size());
        List<Object[]> v3InsertTuples = v3DualWrite ? new ArrayList<Object[]>(validRows.size()) : null;

        for (TrailFittingRow row : validRows) {
            UUID cidUuid = toUuid(TrailPointBinaryCodec.parseUuid16(row.getCid()));
            Instant extime = row.getExtime();
            byte[] pointsBlob = encodePoints(row);
            int pointCount = pointsBlob.length > 1 ? (pointsBlob[1] & 0xFF) : 0;
            Instant anchor = anchors.containsKey(cidUuid) ? anchors.get(cidUuid) : extime;

            // 读当前态做重放判定与版本递增：点集完全一致 = REPLAY，不删不插不产版本
            Object[] cur = currents.get(cidUuid);
            Integer oldVersion = cur == null ? null : (Integer) cur[0];
            byte[] oldBlob = cur == null ? null : (byte[]) cur[1];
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

            // 按 cid 整批删除该轨迹全部旧行（带 cid_idx 索引），彻底覆盖跨日/跨月 extime 漂移旧行。
            deleteCids.add(cidUuid);

            if (v3DualWrite) {
                ensureV3Partition(extime);
            }
            long bigId = snowflake.nextId();
            String plate = normalizedPlate(row);
            insertTuples.add(insertTuple(row, extime, cidUuid, pointsBlob, pointCount, plate, version, bigId));
            if (v3DualWrite) {
                v3InsertTuples.add(
                        insertTuple(row, extime, cidUuid, pointsBlob, pointCount, plate, version, bigId));
            }

            anchorTuples.add(new Object[]{
                    cidUuid, Timestamp.from(anchor), Timestamp.from(row.getEntime()), plate,
                    new Timestamp(System.currentTimeMillis())
            });

            if (outboxEnabled) {
                String payload = outboxPayload(row, dictionary);
                String cidHex = row.getCid().replace("-", "").toLowerCase();
                Instant previous = row.getPreviousExtime();
                if (previous != null && !monthKey(previous).equals(monthKey(extime))) {
                    // 旧月先删、新月后写：outbox id 递增，sink 按序应用，最终只保留新月文档
                    outboxDeleteTuples.add(outboxTuple(cidHex, previous, "D", null,
                            OutboxEventId.of(row.getCid(), previous.toEpochMilli(), "D",
                                    String.valueOf(snowflake.nextId()))));
                }
                outboxTuples.add(outboxTuple(cidHex, extime, "U", payload,
                        OutboxEventId.of(row.getCid(), extime.toEpochMilli(), "U", payload)));
            }
        }

        batchDeleteByCids(deleteByCidsStmt, deleteCids);
        batchSingleRowRewrite("INSERT INTO " + schema + ".zdata_trail_fitting" + INSERT_COLUMN_LIST + " VALUES "
                + INSERT_TUPLE, insertTuples);
        if (v3DualWrite) {
            batchDeleteByCids(v3DeleteByCidsStmt, deleteCids);
            batchSingleRowRewrite("INSERT INTO " + schema + "." + v3Table + INSERT_COLUMN_LIST + " VALUES "
                    + INSERT_TUPLE, v3InsertTuples);
        }
        insertPatchStmt.executeBatch();
        batchSingleRowRewrite(String.format(ANCHOR_INSERT_HEAD, schema) + ANCHOR_TUPLE + ANCHOR_UPSERT_TAIL,
                anchorTuples);
        if (outboxEnabled) {
            String outboxSql = String.format(OUTBOX_INSERT_HEAD, schema) + OUTBOX_TUPLE + OUTBOX_CONFLICT_TAIL;
            batchSingleRowRewrite(outboxSql, outboxDeleteTuples);
            batchSingleRowRewrite(outboxSql, outboxTuples);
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

    private Map<UUID, Instant> batchLookupAnchors(List<UUID> cids) throws SQLException {
        Map<UUID, Instant> out = new HashMap<UUID, Instant>(cids.size() * 2);
        for (int from = 0; from < cids.size(); from += sqlChunkSize) {
            List<UUID> part = cids.subList(from, Math.min(cids.size(), from + sqlChunkSize));
            java.sql.Array arr = connection.createArrayOf("uuid", part.toArray(new UUID[0]));
            try {
                selectAnchorBatchStmt.setArray(1, arr);
                try (ResultSet rs = selectAnchorBatchStmt.executeQuery()) {
                    while (rs.next()) {
                        Object o = rs.getObject(1);
                        UUID id = o instanceof UUID ? (UUID) o : UUID.fromString(o.toString());
                        Timestamp ts = rs.getTimestamp(2);
                        if (ts != null) {
                            out.put(id, ts.toInstant());
                        }
                    }
                }
            } finally {
                arr.free();
            }
        }
        return out;
    }

    /** 批量预取当前态：value = [version_no(Integer), trailpoints_bin(byte[])]。同 cid 多行时取最大版本。 */
    private Map<UUID, Object[]> batchLookupCurrents(List<UUID> cids,
                                                    Instant winMinEnt, Instant winMaxEnt)
            throws SQLException {
        Map<UUID, Object[]> out = new HashMap<UUID, Object[]>(cids.size() * 2);
        boolean hasWindowParam = lookupEntimeWindowMs > 0L;
        for (int from = 0; from < cids.size(); from += sqlChunkSize) {
            List<UUID> part = cids.subList(from, Math.min(cids.size(), from + sqlChunkSize));
            java.sql.Array arr = connection.createArrayOf("uuid", part.toArray(new UUID[0]));
            try {
                selectCurrentBatchStmt.setArray(1, arr);
                if (hasWindowParam) {
                    selectCurrentBatchStmt.setTimestamp(2,
                            winMinEnt == null ? null : Timestamp.from(winMinEnt));
                    selectCurrentBatchStmt.setTimestamp(3,
                            winMaxEnt == null ? null : Timestamp.from(winMaxEnt));
                }
                try (ResultSet rs = selectCurrentBatchStmt.executeQuery()) {
                    while (rs.next()) {
                        Object o = rs.getObject(1);
                        UUID id = o instanceof UUID ? (UUID) o : UUID.fromString(o.toString());
                        Integer ver = rs.getInt(2);
                        Object[] prev = out.get(id);
                        if (prev == null || ver >= (Integer) prev[0]) {
                            out.put(id, new Object[]{ver, rs.getBytes(3)});
                        }
                    }
                }
            } finally {
                arr.free();
            }
        }
        return out;
    }

    private void batchDeleteByCids(PreparedStatement ps, List<UUID> cids) throws SQLException {
        for (int from = 0; from < cids.size(); from += sqlChunkSize) {
            List<UUID> part = cids.subList(from, Math.min(cids.size(), from + sqlChunkSize));
            java.sql.Array arr = connection.createArrayOf("uuid", part.toArray(new UUID[0]));
            try {
                ps.setArray(1, arr);
                ps.executeUpdate();
            } finally {
                arr.free();
            }
        }
    }

    /**
     * 单条模板 + addBatch()：由 pgjdbc reWriteBatchedInserts=true 在客户端重写成多值 INSERT，
     * 已实测支持 ON CONFLICT 及混合类型参数。相比手工拼 n 行 VALUES 多值 SQL：
     * 每个表只缓存 1 个极小服务端计划（不再因尾块尺寸变化反复 PREPARE 21×500=10,500 参数的大计划），
     * 也省去 Java 侧拼几十 KB SQL 字符串的开销。
     */
    private void batchSingleRowRewrite(String sql, List<Object[]> rows) throws SQLException {
        if (rows == null || rows.isEmpty()) {
            return;
        }
        PreparedStatement ps = singleRowInsertPs.get(sql);
        if (ps == null) {
            ps = connection.prepareStatement(sql);
            singleRowInsertPs.put(sql, ps);
        }
        try {
            for (Object[] row : rows) {
                int idx = 1;
                for (Object val : row) {
                    if (val == null) {
                        ps.setNull(idx, Types.NULL);
                    } else {
                        ps.setObject(idx, val);
                    }
                    idx++;
                }
                ps.addBatch();
            }
            ps.executeBatch();
        } finally {
            try {
                ps.clearBatch();
            } catch (SQLException ignored) {
                // 忽略清理异常
            }
        }
    }

    /** 多值批量 INSERT / UPSERT（保留兼容旧单测引用）。 */
    private void batchMultiInsert(String head, String tuple, String tail, List<Object[]> rows,
                                  Map<Integer, PreparedStatement> cache) throws SQLException {
        for (int from = 0; from < rows.size(); from += sqlChunkSize) {
            int to = Math.min(rows.size(), from + sqlChunkSize);
            int n = to - from;
            PreparedStatement ps = cache.get(n);
            if (ps == null) {
                if (cache.size() >= 32) {
                    closeStmtMap(cache);
                }
                StringBuilder sql = new StringBuilder(head);
                for (int i = 0; i < n; i++) {
                    if (i > 0) {
                        sql.append(',');
                    }
                    sql.append(tuple);
                }
                sql.append(tail);
                ps = connection.prepareStatement(sql.toString());
                cache.put(n, ps);
            }
            int idx = 1;
            for (int r = from; r < to; r++) {
                for (Object val : rows.get(r)) {
                    if (val == null) {
                        ps.setNull(idx, Types.NULL);
                    } else {
                        ps.setObject(idx, val);
                    }
                    idx++;
                }
            }
            ps.executeUpdate();
        }
    }

    /** 一行轨迹 21 列参数元组（列序与 INSERT_COLUMN_LIST 一致，smallint 用 Short 避免类型推导偏差）。 */
    private Object[] insertTuple(TrailFittingRow row, Instant extime, UUID cidUuid,
                                 byte[] pointsBlob, int pointCount, String plate, int version, long bigId) {
        return new Object[]{
                bigId,
                Timestamp.from(extime),
                row.getEntime() == null ? null : Timestamp.from(row.getEntime()),
                shortObj(tollByCode.get(row.getEntollstationid())),
                shortObj(tollByCode.get(row.getExtollstationid())),
                shortObj(laneId(row.getEntolllaneid())),
                shortObj(laneId(row.getExtolllaneid())),
                shortObj(row.getEnaxlecount()),
                shortObj(row.getEnvehicleclass()),
                shortObj(row.getExvehicleclass()),
                shortObj(row.getEnvehicletype()),
                shortObj(row.getExvehicletype()),
                row.getEnweight(),
                row.getExweight(),
                shortObj(row.getTrailtype()),
                (short) pointCount,
                plate,
                pointsBlob,
                cidUuid,
                (short) Math.min(version, Short.MAX_VALUE),
                new Timestamp(System.currentTimeMillis())
        };
    }

    private static Short shortObj(Integer v) {
        return v == null ? null : Short.valueOf(v.shortValue());
    }

    private static void closeStmtMap(Map<Integer, PreparedStatement> map) {
        if (map == null) {
            return;
        }
        for (PreparedStatement ps : map.values()) {
            closeOne(ps);
        }
        map.clear();
    }

    private static void closeOne(PreparedStatement ps) {
        if (ps != null) {
            try {
                ps.close();
            } catch (SQLException ignored) {
                // 关闭阶段忽略单语句异常
            }
        }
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

    /** opt2 search_sync_outbox 一行参数元组（10 个 ?；id 雪花、event_id 使用事件时间 UUIDv7）。 */
    private Object[] outboxTuple(String cidHex, Instant eventTime, String op,
                                 String payload, String eventIdSeed) {
        UUID eventId = com.ruoyi.flink.common.util.UuidV7.fromSeed(eventTime.toEpochMilli(), eventIdSeed);
        return new Object[]{
                snowflake.nextId(),
                Timestamp.from(eventTime),
                new Timestamp(System.currentTimeMillis()),
                (short) outboxTableTrailCode,
                (short) ("D".equals(op) ? outboxOpDeleteCode : outboxOpUpdateCode),
                (short) 2,
                (short) outboxStatusPendingCode,
                eventId,
                cidHex,
                payload
        };
    }

    /** 轨迹点 JSON 数组 → codec v3 字节流（8 态；无法定位的点按迁移口径跳过）。 */
    private byte[] encodePoints(TrailFittingRow row) {
        // 优先使用上游聚合算子直接传递的点对象列表，避免「编码 JSON → 再 readTree/parseTime 解码 → 再编码二进制」回环
        List<TrailPoint> direct = row.getTrailPointObjs();
        if (direct != null) {
            return encodeDecoded(direct);
        }
        return encodePoints(row.getTrailpoints());
    }

    private byte[] encodePoints(String[] points) {
        if (points == null || points.length == 0) {
            return new byte[]{TrailPointBinaryCodec.VERSION_V3, 0};
        }
        return encodeDecoded(TrailPointCodec.decodeAll(points));
    }

    private byte[] encodeDecoded(List<TrailPoint> decoded) {
        if (decoded == null || decoded.isEmpty()) {
            return new byte[]{TrailPointBinaryCodec.VERSION_V3, 0};
        }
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
                        // 位置码未入字典时回退 locationId=0 + 点自带经纬度编码（codec 优先用点自身 lon/lat），
                        // 绝不因位置别名缺失把轨迹点静默丢掉（否则会出现整条轨迹 point_count=0）。
                        return new TrailPointBinaryCodec.ResolvedLocation(0L, null, null);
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
        closeOne(insertPatchStmt);
        closeOne(selectCurrentBatchStmt);
        closeOne(selectAnchorBatchStmt);
        closeOne(deleteByCidsStmt);
        closeOne(v3DeleteByCidsStmt);
        closeStmtMap(insertBatchStmts);
        closeStmtMap(v3InsertBatchStmts);
        closeStmtMap(anchorUpsertBatchStmts);
        closeStmtMap(outboxBatchStmts);
        if (singleRowInsertPs != null) {
            for (PreparedStatement ps : singleRowInsertPs.values()) {
                closeOne(ps);
            }
            singleRowInsertPs.clear();
        }
        if (connection != null) {
            try {
                connection.close();
            } catch (SQLException e) {
                LOG.warn("关闭轨迹 Sink 连接失败: {}", e.getMessage());
            }
        }
    }
}
