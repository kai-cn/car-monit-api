/*
 * @description 轨迹落库 Sink。写入语义为「按 cid 幂等 upsert」：
 *              同一 cid 先删当天分区旧行再插入新行，checkpoint 重放、补点重发都不会产生重复轨迹。
 *              与事实行同事务写 search_sync_outbox_v2，保证 GaussDB→ES 的一致性有据可依
 *              （ES 是派生索引，绝不能由 Flink 双写）。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.job.sink;

import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.cdc.OutboxEventId;
import com.ruoyi.flink.common.cdc.TrailOutboxPayload;
import com.ruoyi.flink.common.model.TrailFittingRow;
import com.ruoyi.flink.common.util.Json;
import org.apache.flink.api.connector.sink2.Sink;
import org.apache.flink.api.connector.sink2.SinkWriter;
import org.apache.flink.api.connector.sink2.WriterInitContext;
import org.apache.flink.metrics.Counter;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.IOException;
import java.sql.Array;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * zdata_trail_fitting 幂等写入。
 */
public class TrailFittingJdbcSink implements Sink<TrailFittingRow>, SinkWriter<TrailFittingRow> {

    private static final long serialVersionUID = 1L;
    private static final Logger LOG = LoggerFactory.getLogger(TrailFittingJdbcSink.class);

    private final PipelineOptions options;
    private final int batchSize;
    private final long flushIntervalMs;
    /**
     * 幂等删除窗口。必须覆盖「一条轨迹从首次发布到最终闭合」的最大时间跨度，
     * 否则作业重启丢失 previousExtime 后，旧分区里的同 cid 行删不掉，会产生重复轨迹。
     * 取 max-duration + 1 天（分区按天），且不小于 3 天。
     */
    private final long deleteWindowMs;

    /**
     * 冷热分界：最早一个 heap 日分区的零点。DELETE 下界不得早于它。
     * <p>历史分区用 Citus columnar（压缩比约 5:1，200 亿行级别必须靠它压住存储），
     * 而 columnar 不支持 DELETE/UPDATE（只支持 INSERT/TRUNCATE）。若 DELETE 窗口
     * 按「最大轨迹时长 7 天 + 1 天」一路向前扫，必然跨进 columnar 分区，
     * 结果是一条 SQL 直接报错、整批回滚、作业反复重启——实测轨迹行数为 0。
     * 因此下界取 {@code max(dayStart - deleteWindow, 冷热分界)}：热区照常幂等删除，
     * 冷区跳过（轨迹一旦超过 reopen 窗口即已闭合，不会再有新版本，无需删旧行）。
     */
    private transient Instant coldBoundary;
    /**
     * 热区上界：最晚一个 heap 日分区的次日零点。DELETE 上界不得晚于它。
     * <p>比最晚分区更晚的时间会落到 DEFAULT 分区。默认分区为了兼容历史数据也是 columnar，
     * 同样删不了——DELETE 窗口上界必须一起裁剪，否则「下界裁了、上界没裁」照样整批报错。
     */
    private transient Instant hotUpper;

    private transient Connection connection;
    private transient PreparedStatement deleteStmt;
    private transient PreparedStatement insertStmt;
    private transient PreparedStatement outboxStmt;
    private transient PreparedStatement outboxDeleteStmt;
    private transient List<TrailFittingRow> buffer;
    private transient long lastFlushAt;
    private transient Counter writtenCounter;
    private transient Counter failedCounter;
    private transient boolean outboxEnabled;
    /** open() 里解析一次，flush() 里拼限定名用（序列名必须带 schema）。 */
    private transient String schema;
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
        this.deleteWindowMs = Math.max(3L * 86400000L, options.maxTripDurationMs() + 86400000L);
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
        schema = options.schema();
        Class.forName("org.postgresql.Driver");
        connection = DriverManager.getConnection(options.jdbcUrl(), options.jdbcUser(), options.jdbcPassword());
        connection.setAutoCommit(false);
        deleteStmt = connection.prepareStatement(
                "DELETE FROM " + schema + ".zdata_trail_fitting WHERE cid = ? AND extime >= ? AND extime < ?");
        insertStmt = connection.prepareStatement(
                "INSERT INTO " + schema + ".zdata_trail_fitting (cid, enaxlecount, entime, entolllaneid,"
                        + " entollstationid, entollstationname, envehicleclass, envehicleid, envehicletype, enweight,"
                        + " extime, extolllaneid, extollstationid, extollstationname, exvehicleclass, exvehicleid,"
                        + " exvehicletype, exweight, trailpoints, trailtype)"
                        + " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)");
        outboxEnabled = options.getBoolean("sink.outbox.enabled");
        if (outboxEnabled) {
            dictionary = com.ruoyi.flink.common.dict.DictionaryLoader.load(options);
            LOG.info("轨迹 Sink 启动: 字典条目={}", dictionary == null ? -1 : dictionary.size());
        }
        if (outboxEnabled) {
            // 列清单里**故意没有 version**：版本号由表定义 DEFAULT nextval(version_seq) 在写入侧分配，
            // 这样版本序 == 事务提交序，且序列不随 outbox 表重建而回退（relay 只读不改）。
            String outboxSql = "INSERT INTO " + schema + ".search_sync_outbox_v2 (event_id, table_name, pk, op,"
                    + " event_time, payload, schema_version, status) VALUES (?,?,?,?,?,?,2,'PENDING')"
                    + " ON CONFLICT (event_id) DO NOTHING";
            outboxStmt = connection.prepareStatement(outboxSql);
            // 跨月修订时旧月索引里的同一 _id 不会被新写入覆盖（_id 只在单索引内唯一），
            // 必须补一条 op=D 的事件，让 sink 对该表所有月索引做有界删除。
            outboxDeleteStmt = connection.prepareStatement(outboxSql);
        }
        buffer = new ArrayList<TrailFittingRow>(batchSize);
        lastFlushAt = System.currentTimeMillis();
        coldBoundary = resolveColdBoundary();
        LOG.info("轨迹 Sink 就绪: 删除窗口={}h, 冷热分界={}（null=全热区）, 热区上界={}",
                deleteWindowMs / 3600000L, coldBoundary, hotUpper);
        writtenCounter = context.metricGroup().counter("trail.rows.written");
        failedCounter = context.metricGroup().counter("trail.rows.failed");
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
                writtenCounter.inc(buffer.size());
                buffer.clear();
                lastFlushAt = System.currentTimeMillis();
                return;
            } catch (SQLException e) {
                attempt++;
                failedCounter.inc();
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

    /**
     * 解析最早的 heap 日分区，作为可删除区间的下界。
     * <p>查询失败返回 null（退回原窗口）并打 warn：宁可暴露问题，也不要静默改变删除语义。
     */
    private Instant resolveColdBoundary() {
        String sql = "SELECT min(to_date(substring(c.relname from 'p([0-9]{8})$'), 'YYYYMMDD')) AS lo,"
                + "       max(to_date(substring(c.relname from 'p([0-9]{8})$'), 'YYYYMMDD')) + 1 AS hi"
                + "  FROM pg_inherits i"
                + "  JOIN pg_class c ON c.oid = i.inhrelid"
                + "  JOIN pg_class p ON p.oid = i.inhparent"
                + "  JOIN pg_namespace n ON n.oid = p.relnamespace"
                + " WHERE p.relname = 'zdata_trail_fitting' AND n.nspname = ?"
                + "   AND c.relname ~ 'p[0-9]{8}$'"
                + "   AND c.relam <> (SELECT oid FROM pg_am WHERE amname = 'columnar')";
        try (java.sql.PreparedStatement ps = connection.prepareStatement(sql)) {
            ps.setString(1, schema);
            try (java.sql.ResultSet rs = ps.executeQuery()) {
                if (rs.next()) {
                    java.sql.Date lo = rs.getDate(1);
                    java.sql.Date hi = rs.getDate(2);
                    if (hi != null) {
                        // 必须与 startOfDay() 用同一时区（分区边界按业务时区切天），否则边界会偏 8 小时
                        hotUpper = hi.toLocalDate().atStartOfDay(ZoneId.of("Asia/Shanghai")).toInstant();
                    }
                    if (lo != null) {
                        return lo.toLocalDate().atStartOfDay(ZoneId.of("Asia/Shanghai")).toInstant();
                    }
                }
            }
        } catch (Exception e) {
            LOG.warn("解析冷热分界失败，DELETE 按原窗口执行（命中 columnar 分区会整批报错）: {}", e.getMessage());
        }
        return null;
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
            Instant dayStart = startOfDay(extime);
            // 删除窗口按「最大轨迹时长 + 1 天」计算，而不是固定 ±3 天：
            // 轨迹最长可跨 7 天，固定 3 天在重启后无法清掉首版所在分区的旧行。
            // 冷区（columnar）不可 DELETE，下界裁剪到最早 heap 分区；冷区轨迹已闭合，不会再有新版本
            Instant lower = dayStart.minusMillis(deleteWindowMs);
            if (coldBoundary != null && lower.isBefore(coldBoundary)) {
                lower = coldBoundary;
            }
            Instant upper = dayStart.plusMillis(86400000L + deleteWindowMs);
            if (hotUpper != null && upper.isAfter(hotUpper)) {
                upper = hotUpper;
            }
            if (upper.isAfter(lower)) {
                deleteStmt.setString(1, row.getCid());
                deleteStmt.setTimestamp(2, Timestamp.from(lower));
                deleteStmt.setTimestamp(3, Timestamp.from(upper));
                deleteStmt.addBatch();
            }
            Instant previous = row.getPreviousExtime();
            if (previous != null && !startOfDay(previous).equals(dayStart)) {
                Instant previousDay = startOfDay(previous);
                if (coldBoundary == null || !previousDay.isBefore(coldBoundary)) {
                    deleteStmt.setString(1, row.getCid());
                    deleteStmt.setTimestamp(2, Timestamp.from(previousDay));
                    deleteStmt.setTimestamp(3, Timestamp.from(previousDay.plusSeconds(86400)));
                    deleteStmt.addBatch();
                }
            }

            insertStmt.setString(1, row.getCid());
            setInt(insertStmt, 2, row.getEnaxlecount());
            setTimestamp(insertStmt, 3, row.getEntime());
            insertStmt.setString(4, row.getEntolllaneid());
            insertStmt.setString(5, row.getEntollstationid());
            insertStmt.setString(6, row.getEntollstationname());
            setInt(insertStmt, 7, row.getEnvehicleclass());
            insertStmt.setString(8, row.getEnvehicleid());
            setInt(insertStmt, 9, row.getEnvehicletype());
            setInt(insertStmt, 10, row.getEnweight());
            insertStmt.setTimestamp(11, Timestamp.from(extime));
            insertStmt.setString(12, row.getExtolllaneid());
            insertStmt.setString(13, row.getExtollstationid());
            insertStmt.setString(14, row.getExtollstationname());
            setInt(insertStmt, 15, row.getExvehicleclass());
            insertStmt.setString(16, row.getExvehicleid());
            setInt(insertStmt, 17, row.getExvehicletype());
            setInt(insertStmt, 18, row.getExweight());
            Array array = connection.createArrayOf("text", row.getTrailpoints());
            insertStmt.setArray(19, array);
            setInt(insertStmt, 20, row.getTrailtype());
            insertStmt.addBatch();

            if (outboxEnabled) {
                String payload = outboxPayload(row, dictionary);
                if (previous != null && !monthKey(previous).equals(monthKey(extime))) {
                    // 旧月先删、新月后写：outbox id 递增，sink 按序应用，最终只保留新月文档
                    // 带上序列值：同一 cid 的 extime 来回改时，内容相同的第二条 D 不会被去重吞掉
                    outboxDeleteStmt.setString(1, OutboxEventId.of(row.getCid(), previous.toEpochMilli(), "D",
                            nextDeleteSeq(connection, schema)));
                    outboxDeleteStmt.setString(2, "zdata_trail_fitting");
                    outboxDeleteStmt.setString(3, row.getCid());
                    outboxDeleteStmt.setString(4, "D");
                    outboxDeleteStmt.setTimestamp(5, Timestamp.from(previous));
                    outboxDeleteStmt.setString(6, null);
                    outboxDeleteStmt.addBatch();
                }
                outboxStmt.setString(1, OutboxEventId.of(row.getCid(), extime.toEpochMilli(), "U", payload));
                outboxStmt.setString(2, "zdata_trail_fitting");
                outboxStmt.setString(3, row.getCid());
                outboxStmt.setString(4, "U");
                outboxStmt.setTimestamp(5, Timestamp.from(extime));
                outboxStmt.setString(6, payload);
                outboxStmt.addBatch();
            }
        }
        deleteStmt.executeBatch();
        insertStmt.executeBatch();
        if (outboxEnabled) {
            outboxDeleteStmt.executeBatch();
            outboxStmt.executeBatch();
        }
        connection.commit();
    }

    /** 取跨月删除事件的去重序号；失败时退化为时间戳（宁可多一条 D，也不能漏删旧月文档）。 */
    private static String nextDeleteSeq(java.sql.Connection conn, String schema) {
        // 必须带 schema 限定：连接上的 search_path 可能是 public，序列却建在业务 schema 下，
        // 非限定名会静默找不到（此前退化成 nanoTime 只打 debug，等于没有单调分量）。
        String sql = "select nextval('" + schema + ".search_sync_outbox_v2_delete_seq')";
        try (java.sql.Statement st = conn.createStatement();
             java.sql.ResultSet rs = st.executeQuery(sql)) {
            if (rs.next()) {
                return String.valueOf(rs.getLong(1));
            }
        } catch (Exception e) {
            // 退化仍能保证唯一（nanoTime），但说明 DDL 没执行到位，必须让人看见
            LOG.warn("取删除序列失败（检查 {}.search_sync_outbox_v2_delete_seq 是否存在），退化为时间戳: {}",
                    schema, e.getMessage());
        }
        return "t" + System.nanoTime();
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

    private void setInt(PreparedStatement ps, int index, Integer value) throws SQLException {
        if (value == null) {
            ps.setNull(index, java.sql.Types.INTEGER);
        } else {
            ps.setInt(index, value);
        }
    }

    private void setTimestamp(PreparedStatement ps, int index, Instant value) throws SQLException {
        if (value == null) {
            ps.setNull(index, java.sql.Types.TIMESTAMP);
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
        String schema = options.schema();
        deleteStmt = connection.prepareStatement(
                "DELETE FROM " + schema + ".zdata_trail_fitting WHERE cid = ? AND extime >= ? AND extime < ?");
        insertStmt = connection.prepareStatement(
                "INSERT INTO " + schema + ".zdata_trail_fitting (cid, enaxlecount, entime, entolllaneid,"
                        + " entollstationid, entollstationname, envehicleclass, envehicleid, envehicletype, enweight,"
                        + " extime, extolllaneid, extollstationid, extollstationname, exvehicleclass, exvehicleid,"
                        + " exvehicletype, exweight, trailpoints, trailtype)"
                        + " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)");
        if (outboxEnabled) {
            // 列清单里**故意没有 version**：版本号由表定义 DEFAULT nextval(version_seq) 在写入侧分配，
            // 这样版本序 == 事务提交序，且序列不随 outbox 表重建而回退（relay 只读不改）。
            String outboxSql = "INSERT INTO " + schema + ".search_sync_outbox_v2 (event_id, table_name, pk, op,"
                    + " event_time, payload, schema_version, status) VALUES (?,?,?,?,?,?,2,'PENDING')"
                    + " ON CONFLICT (event_id) DO NOTHING";
            outboxStmt = connection.prepareStatement(outboxSql);
            // 跨月修订时旧月索引里的同一 _id 不会被新写入覆盖（_id 只在单索引内唯一），
            // 必须补一条 op=D 的事件，让 sink 对该表所有月索引做有界删除。
            outboxDeleteStmt = connection.prepareStatement(outboxSql);
        }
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
            if (connection != null) {
                connection.close();
            }
        } catch (SQLException e) {
            LOG.warn("关闭轨迹 Sink 连接失败: {}", e.getMessage());
        }
    }
}
