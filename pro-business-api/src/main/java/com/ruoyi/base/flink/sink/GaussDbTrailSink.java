package com.ruoyi.base.flink.sink;

import com.alibaba.fastjson2.JSON;
import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.base.flink.config.TrailJobConfig;
import com.ruoyi.base.flink.model.TrailVersion;
import lombok.extern.slf4j.Slf4j;
import org.apache.flink.configuration.Configuration;
import org.apache.flink.streaming.api.functions.sink.RichSinkFunction;

import java.sql.Array;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.sql.Timestamp;
import java.sql.Types;
import java.util.ArrayList;
import java.util.List;

/**
 * GaussDB/PostgreSQL 轨迹落库：
 * - 版本表、latest 表、search_sync_outbox 同事务写入；
 * - 逐条提交，毒丸写 flink_trail_sink_dlq；
 * - 表/列不存在等配置错误 fail-fast，避免静默丢数。
 */
@Slf4j
public class GaussDbTrailSink extends RichSinkFunction<TrailVersion> {

    private static final long serialVersionUID = 1L;

    private final TrailJobConfig config;
    private transient Connection connection;
    private transient PreparedStatement latestDelete;
    private transient PreparedStatement latestInsert;
    private transient PreparedStatement versionInsert;
    private transient PreparedStatement outboxInsert;
    private transient PreparedStatement dlqInsert;
    private transient String latestTable;
    private transient String versionTable;
    private transient String outboxTable;
    private transient String dlqTable;

    public GaussDbTrailSink(TrailJobConfig config) {
        this.config = config;
    }

    @Override
    public void open(Configuration parameters) throws Exception {
        Class.forName("org.postgresql.Driver");
        connection = DriverManager.getConnection(config.getGaussUrl(),
                config.getGaussUsername(), config.getGaussPassword());
        latestTable = config.latestTable();
        versionTable = config.versionTable();
        outboxTable = config.outboxTable();
        dlqTable = config.dlqTable();
        if (config.isGaussAutoCreate()) {
            ensureSchemaAndTables();
        }
        connection.setAutoCommit(false);
        latestDelete = connection.prepareStatement("DELETE FROM " + latestTable + " WHERE cid = ?");
        latestInsert = connection.prepareStatement(latestInsertSql());
        versionInsert = connection.prepareStatement(versionInsertSql());
        outboxInsert = connection.prepareStatement(outboxInsertSql());
        dlqInsert = connection.prepareStatement("INSERT INTO " + dlqTable
                + " (version_uuid, trajectory_id, version_no, payload, error_message)"
                + " VALUES (?,?,?,?,?)");
        log.info("[GaussDB Sink] 已连接 {}", latestTable);
    }

    @Override
    public void invoke(TrailVersion version, Context context) {
        if (version == null) {
            return;
        }
        try {
            connection.setAutoCommit(false);
            if (version.isEmpty()) {
                if (config.isGaussWriteLatest()) {
                    latestDelete.setString(1, version.getTrajectoryId());
                    latestDelete.executeUpdate();
                }
                if (config.isGaussWriteOutbox()) {
                    writeOutbox(version, "D");
                }
                connection.commit();
                return;
            }
            if (config.isGaussWriteVersion()) {
                bindVersion(version);
                versionInsert.executeUpdate();
            }
            if (config.isGaussWriteLatest()) {
                writeLatest(version);
            }
            // 检索同步以“最终轨迹”为粒度，避免每个中间版本都触发下游索引更新
            if (config.isGaussWriteOutbox()
                    && "IDLE_CLOSE".equals(version.getVersionReason())) {
                writeOutbox(version, "I");
            }
            connection.commit();
        } catch (SQLException e) {
            rollbackQuietly();
            if (isConfigError(e)) {
                throw new RuntimeException("GaussDB 表结构/配置错误，作业终止: " + e.getMessage(), e);
            }
            writeDlq(version, e);
        } catch (Exception e) {
            rollbackQuietly();
            writeDlq(version, e);
        }
    }

    private void writeLatest(TrailVersion version) throws SQLException {
        JSONObject enter = null;
        JSONObject exit = null;
        for (String point : version.getPoints()) {
            JSONObject json = JSON.parseObject(point);
            String type = json.getString("stateType");
            if (type != null && type.endsWith("FeeStationEnter")) {
                enter = json;
            } else if (type != null && type.endsWith("FeeStationExit")) {
                exit = json;
            }
        }
        latestDelete.setString(1, version.getTrajectoryId());
        latestDelete.executeUpdate();

        latestInsert.setString(1, version.getTrajectoryId());
        setInt(latestInsert, 2, value(enter, "enaxlecount", "exaxlecount"));
        setTime(latestInsert, 3, version.getEnterTime());
        latestInsert.setString(4, value(enter, "entolllaneid"));
        latestInsert.setString(5, value(enter, "entollstationid"));
        latestInsert.setString(6, value(enter, "entollstationname"));
        setInt(latestInsert, 7, value(enter, "vehicleclass", "envehicleclass"));
        setString(latestInsert, 8, value(enter, "vehicleid", "platenumber"), version.getPlateKey());
        setInt(latestInsert, 9, value(enter, "vehicletype", "envehicletype"));
        setInt(latestInsert, 10, value(enter, "enweight"));
        setTime(latestInsert, 11, version.getExitTime());
        latestInsert.setString(12, value(exit, "extolllaneid"));
        latestInsert.setString(13, value(exit, "extollstationid"));
        latestInsert.setString(14, value(exit, "extollstationname"));
        setInt(latestInsert, 15, value(exit, "exvehicleclass", "vehicleclass"));
        setString(latestInsert, 16, value(exit, "exvehicleid", "platenumber"), version.getPlateKey());
        setInt(latestInsert, 17, value(exit, "exvehicletype", "vehicletype"));
        setInt(latestInsert, 18, value(exit, "exweight"));
        Array array = connection.createArrayOf("text", version.getPoints().toArray(new String[0]));
        latestInsert.setArray(19, array);
        latestInsert.setInt(20, version.getTrailType());
        latestInsert.executeUpdate();
        array.free();
    }

    private void writeOutbox(TrailVersion version, String op) throws SQLException {
        outboxInsert.setString(1, "trail:" + version.getVersionUuid());
        outboxInsert.setString(2, config.getGaussLatestTable());
        outboxInsert.setString(3, version.getTrajectoryId());
        outboxInsert.setString(4, op);
        long eventTime = version.getExitTime() > 0 ? version.getExitTime() : version.getCreatedAt();
        outboxInsert.setTimestamp(5, new Timestamp(eventTime));
        outboxInsert.setNull(6, Types.VARCHAR);
        outboxInsert.setInt(7, 1);
        outboxInsert.setString(8, "PENDING");
        outboxInsert.executeUpdate();
    }

    private void bindVersion(TrailVersion version) throws SQLException {
        versionInsert.setString(1, version.getTrajectoryId());
        versionInsert.setString(2, version.getVersionUuid());
        versionInsert.setLong(3, version.getVersionNo());
        versionInsert.setString(4, version.getSupersedesVersionUuid());
        versionInsert.setString(5, version.getPlateKey());
        versionInsert.setInt(6, version.getTrailType());
        versionInsert.setInt(7, version.pointCount());
        setTime(versionInsert, 8, version.getEnterTime());
        setTime(versionInsert, 9, version.getExitTime());
        Array array = connection.createArrayOf("text", version.getPoints().toArray(new String[0]));
        versionInsert.setArray(10, array);
        versionInsert.setString(11, version.getVersionReason());
        setTime(versionInsert, 12, version.getSourceWatermark());
        versionInsert.setString(13, version.getJobVersion());
        versionInsert.setLong(14, version.getDictionaryVersion());
        versionInsert.setTimestamp(15, new Timestamp(version.getCreatedAt()));
        array.free();
    }

    private void writeDlq(TrailVersion version, Exception error) {
        try {
            connection.rollback();
            connection.setAutoCommit(true);
            dlqInsert.setString(1, version.getVersionUuid());
            dlqInsert.setString(2, version.getTrajectoryId());
            dlqInsert.setLong(3, version.getVersionNo());
            dlqInsert.setString(4, JSON.toJSONString(version));
            dlqInsert.setString(5, truncate(error.getMessage(), 1800));
            dlqInsert.executeUpdate();
            connection.setAutoCommit(false);
            log.error("[GaussDB Sink] 写入失败，已进入 DLQ trajectory={}, version={}",
                    version.getTrajectoryId(), version.getVersionNo(), error);
        } catch (Exception dlqError) {
            log.error("[GaussDB Sink] DLQ 写入失败 trajectory={}", version.getTrajectoryId(), dlqError);
            throw new RuntimeException("DLQ 写入失败", dlqError);
        }
    }

    private boolean isConfigError(SQLException error) {
        String state = error.getSQLState();
        if (state == null) {
            return false;
        }
        return state.startsWith("42") || state.startsWith("3D") || state.startsWith("28");
    }

    private void rollbackQuietly() {
        try {
            connection.rollback();
        } catch (Exception ignored) {
            // ignore
        }
    }

    private void ensureSchemaAndTables() throws SQLException {
        connection.setAutoCommit(true);
        List<String> ddl = new ArrayList<>();
        ddl.add("CREATE SCHEMA IF NOT EXISTS " + config.getGaussSchema());
        ddl.add("CREATE TABLE IF NOT EXISTS " + latestTable + " ("
                + "cid text, enaxlecount int2, entime timestamp(6), entolllaneid text,"
                + "entollstationid text, entollstationname text, envehicleclass int2,"
                + "envehicleid text, envehicletype int2, enweight int4, extime timestamp(6),"
                + "extolllaneid text, extollstationid text, extollstationname text,"
                + "exvehicleclass int2, exvehicleid text, exvehicletype int2, exweight int4,"
                + "trailpoints text[] NOT NULL, trailtype int4)");
        ddl.add("CREATE TABLE IF NOT EXISTS " + versionTable + " ("
                + "trajectory_id varchar(64) NOT NULL, version_uuid varchar(64) NOT NULL,"
                + "version_no bigint NOT NULL, supersedes_version_uuid varchar(64),"
                + "plate_key varchar(255) NOT NULL, trail_type smallint NOT NULL,"
                + "point_count integer NOT NULL, enter_time timestamp(6), exit_time timestamp(6),"
                + "trail_points text[] NOT NULL, version_reason varchar(32) NOT NULL,"
                + "source_watermark timestamp(6), job_version varchar(64), dictionary_version bigint,"
                + "created_at timestamp(6) NOT NULL DEFAULT now(),"
                + "CONSTRAINT pk_" + config.getGaussVersionTable()
                + " PRIMARY KEY (trajectory_id, version_no))");
        ddl.add("CREATE TABLE IF NOT EXISTS " + outboxTable + " ("
                + "id bigserial PRIMARY KEY, event_id varchar(64) NOT NULL,"
                + "table_name varchar(64) NOT NULL, pk varchar(100) NOT NULL,"
                + "op varchar(8) NOT NULL, event_time timestamp(6) NOT NULL, payload text,"
                + "schema_version int NOT NULL DEFAULT 1, status varchar(16) NOT NULL DEFAULT 'PENDING',"
                + "retry_count int NOT NULL DEFAULT 0, last_error varchar(500),"
                + "created_at timestamp(6) NOT NULL DEFAULT now(), sent_at timestamp(6),"
                + "CONSTRAINT uk_" + config.getGaussOutboxTable() + "_event_id UNIQUE (event_id))");
        ddl.add("CREATE TABLE IF NOT EXISTS " + dlqTable + " ("
                + "id bigserial PRIMARY KEY, version_uuid varchar(64), trajectory_id varchar(64),"
                + "version_no bigint, payload text, error_message varchar(2000),"
                + "created_at timestamp(6) NOT NULL DEFAULT now())");
        try (Statement lock = connection.createStatement()) {
            // 多并行度/多 TaskManager 同时建表时使用 advisory lock 串行化
            lock.execute("SELECT pg_advisory_lock(918273645)");
            try {
                for (String sql : ddl) {
                    lock.execute(sql);
                }
                createIndexIfAbsent("uk_" + config.getGaussLatestTable() + "_cid",
                        "CREATE UNIQUE INDEX IF NOT EXISTS uk_" + config.getGaussLatestTable()
                                + "_cid ON " + latestTable + " (cid)");
                createIndexIfAbsent("idx_" + config.getGaussVersionTable() + "_plate",
                        "CREATE INDEX IF NOT EXISTS idx_" + config.getGaussVersionTable()
                                + "_plate ON " + versionTable + " (plate_key, created_at)");
                createIndexIfAbsent("idx_" + config.getGaussOutboxTable() + "_status",
                        "CREATE INDEX IF NOT EXISTS idx_" + config.getGaussOutboxTable()
                                + "_status ON " + outboxTable + " (status, created_at)");
            } finally {
                try {
                    lock.execute("SELECT pg_advisory_unlock(918273645)");
                } catch (Exception ignored) {
                    // 连接关闭时 advisory lock 自动释放
                }
            }
        }
        connection.setAutoCommit(false);
    }

    private void createIndexIfAbsent(String name, String sql) {
        try (Statement statement = connection.createStatement()) {
            statement.execute(sql);
        } catch (SQLException e) {
            log.warn("[GaussDB Sink] 建索引 {} 时发生并发冲突，检查后继续: {}", name, e.getMessage());
            rollbackQuietly();
            try {
                connection.setAutoCommit(true);
                if (!indexExists(name)) {
                    throw new RuntimeException("创建索引失败: " + name, e);
                }
            } catch (SQLException checkError) {
                throw new RuntimeException("检查索引失败: " + name, checkError);
            }
        }
    }

    private boolean indexExists(String name) throws SQLException {
        try (PreparedStatement statement = connection.prepareStatement(
                "SELECT 1 FROM pg_class WHERE relname = ?")) {
            statement.setString(1, name);
            try (ResultSet rs = statement.executeQuery()) {
                return rs.next();
            }
        }
    }

    private String latestInsertSql() {
        return "INSERT INTO " + latestTable + " (cid, enaxlecount, entime, entolllaneid,"
                + " entollstationid, entollstationname, envehicleclass, envehicleid, envehicletype,"
                + " enweight, extime, extolllaneid, extollstationid, extollstationname,"
                + " exvehicleclass, exvehicleid, exvehicletype, exweight, trailpoints, trailtype)"
                + " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)";
    }

    private String versionInsertSql() {
        return "INSERT INTO " + versionTable + " (trajectory_id, version_uuid, version_no,"
                + " supersedes_version_uuid, plate_key, trail_type, point_count, enter_time,"
                + " exit_time, trail_points, version_reason, source_watermark, job_version,"
                + " dictionary_version, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)"
                + " ON CONFLICT (trajectory_id, version_no) DO NOTHING";
    }

    private String outboxInsertSql() {
        return "INSERT INTO " + outboxTable + " (event_id, table_name, pk, op, event_time,"
                + " payload, schema_version, status) VALUES (?,?,?,?,?,?,?,?)"
                + " ON CONFLICT (event_id) DO NOTHING";
    }

    private String value(JSONObject point, String... keys) {
        if (point == null) {
            return null;
        }
        for (String key : keys) {
            Object value = point.get(key);
            if (value != null) {
                return String.valueOf(value);
            }
        }
        return null;
    }

    private void setString(PreparedStatement statement, int index, String value, String fallback)
            throws SQLException {
        statement.setString(index, value == null ? fallback : value);
    }

    private void setInt(PreparedStatement statement, int index, String value) throws SQLException {
        if (value == null || value.isEmpty()) {
            statement.setNull(index, Types.INTEGER);
        } else {
            try {
                statement.setInt(index, (int) Double.parseDouble(value));
            } catch (NumberFormatException e) {
                statement.setNull(index, Types.INTEGER);
            }
        }
    }

    private void setTime(PreparedStatement statement, int index, long epochMillis) throws SQLException {
        if (epochMillis > 0) {
            statement.setTimestamp(index, new Timestamp(epochMillis));
        } else {
            statement.setNull(index, Types.TIMESTAMP);
        }
    }

    private String truncate(String value, int max) {
        if (value == null || value.length() <= max) {
            return value;
        }
        return value.substring(0, max);
    }

    @Override
    public void close() throws Exception {
        closeQuietly(latestDelete);
        closeQuietly(latestInsert);
        closeQuietly(versionInsert);
        closeQuietly(outboxInsert);
        closeQuietly(dlqInsert);
        if (connection != null) {
            connection.close();
        }
    }

    private void closeQuietly(PreparedStatement statement) {
        if (statement != null) {
            try {
                statement.close();
            } catch (Exception ignored) {
                // ignore
            }
        }
    }
}
