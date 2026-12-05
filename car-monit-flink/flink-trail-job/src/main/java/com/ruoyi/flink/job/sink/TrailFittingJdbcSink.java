/*
 * @description 轨迹落库 Sink。写入语义为「按 cid 幂等 upsert」：
 *              同一 cid 先删当天分区旧行再插入新行，checkpoint 重放、补点重发都不会产生重复轨迹。
 *              与事实行同事务写 search_sync_outbox_v2，保证 GaussDB→ES 的一致性有据可依
 *              （ES 是派生索引，绝不能由 Flink 双写）。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.job.sink;

import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.model.TrailFittingRow;
import com.ruoyi.flink.common.time.TimeSupport;
import com.ruoyi.flink.common.util.Json;
import org.apache.flink.configuration.Configuration;
import org.apache.flink.metrics.Counter;
import org.apache.flink.streaming.api.functions.sink.RichSinkFunction;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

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
public class TrailFittingJdbcSink extends RichSinkFunction<TrailFittingRow> {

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

    private transient Connection connection;
    private transient PreparedStatement deleteStmt;
    private transient PreparedStatement insertStmt;
    private transient PreparedStatement outboxStmt;
    private transient List<TrailFittingRow> buffer;
    private transient long lastFlushAt;
    private transient Counter writtenCounter;
    private transient Counter failedCounter;
    private transient boolean outboxEnabled;

    public TrailFittingJdbcSink(PipelineOptions options) {
        this.options = options;
        this.batchSize = options.getInt("jdbc.batch.size");
        this.flushIntervalMs = options.getLong("jdbc.flush.interval.ms");
        this.deleteWindowMs = Math.max(3L * 86400000L, options.maxTripDurationMs() + 86400000L);
    }

    @Override
    public void open(Configuration parameters) throws Exception {
        String schema = options.schema();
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
            outboxStmt = connection.prepareStatement(
                    "INSERT INTO " + schema + ".search_sync_outbox_v2 (event_id, table_name, pk, op, event_time,"
                            + " payload, schema_version, status) VALUES (?,?,?,?,?,?,2,'PENDING')"
                            + " ON CONFLICT (event_id) DO NOTHING");
        }
        buffer = new ArrayList<TrailFittingRow>(batchSize);
        lastFlushAt = System.currentTimeMillis();
        writtenCounter = getRuntimeContext().getMetricGroup().counter("trail.rows.written");
        failedCounter = getRuntimeContext().getMetricGroup().counter("trail.rows.failed");
    }

    @Override
    public void invoke(TrailFittingRow value, Context context) throws Exception {
        buffer.add(value);
        long now = System.currentTimeMillis();
        if (buffer.size() >= batchSize || now - lastFlushAt >= flushIntervalMs) {
            flush();
        }
    }

    private void flush() throws Exception {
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
            deleteStmt.setString(1, row.getCid());
            deleteStmt.setTimestamp(2, Timestamp.from(dayStart.minusMillis(deleteWindowMs)));
            deleteStmt.setTimestamp(3, Timestamp.from(dayStart.plusMillis(86400000L + deleteWindowMs)));
            deleteStmt.addBatch();
            Instant previous = row.getPreviousExtime();
            if (previous != null && !startOfDay(previous).equals(dayStart)) {
                deleteStmt.setString(1, row.getCid());
                deleteStmt.setTimestamp(2, Timestamp.from(startOfDay(previous)));
                deleteStmt.setTimestamp(3, Timestamp.from(startOfDay(previous).plusSeconds(86400)));
                deleteStmt.addBatch();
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
                outboxStmt.setString(1, row.getCid() + ":" + row.getTrailpoints().length);
                outboxStmt.setString(2, "zdata_trail_fitting");
                outboxStmt.setString(3, row.getCid());
                outboxStmt.setString(4, "U");
                outboxStmt.setTimestamp(5, Timestamp.from(extime));
                outboxStmt.setString(6, outboxPayload(row));
                outboxStmt.addBatch();
            }
        }
        deleteStmt.executeBatch();
        insertStmt.executeBatch();
        if (outboxEnabled) {
            outboxStmt.executeBatch();
        }
        connection.commit();
    }

    /** ES 只存检索摘要，不存 trailpoints 大字段。 */
    private String outboxPayload(TrailFittingRow row) {
        Map<String, Object> payload = new LinkedHashMap<String, Object>();
        payload.put("cid", row.getCid());
        payload.put("envehicleid", row.getEnvehicleid());
        payload.put("exvehicleid", row.getExvehicleid());
        payload.put("entime", TimeSupport.formatDbTime(row.getEntime()));
        payload.put("extime", TimeSupport.formatDbTime(row.getExtime()));
        payload.put("entollstationname", row.getEntollstationname());
        payload.put("extollstationname", row.getExtollstationname());
        payload.put("trailtype", row.getTrailtype());
        payload.put("point_count", row.getTrailpoints() == null ? 0 : row.getTrailpoints().length);
        return Json.write(payload);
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
            outboxStmt = connection.prepareStatement(
                    "INSERT INTO " + schema + ".search_sync_outbox_v2 (event_id, table_name, pk, op, event_time,"
                            + " payload, schema_version, status) VALUES (?,?,?,?,?,?,2,'PENDING')"
                            + " ON CONFLICT (event_id) DO NOTHING");
        }
    }

    @Override
    public void close() throws Exception {
        try {
            flush();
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
