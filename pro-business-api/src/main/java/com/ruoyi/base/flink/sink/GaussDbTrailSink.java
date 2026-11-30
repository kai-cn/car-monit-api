package com.ruoyi.base.flink.sink;

import com.ruoyi.base.flink.config.TrailJobConfig;
import com.ruoyi.base.flink.model.TrailPoint;
import com.ruoyi.base.flink.model.TrailVersion;
import lombok.extern.slf4j.Slf4j;
import org.apache.flink.configuration.Configuration;
import org.apache.flink.streaming.api.functions.sink.RichSinkFunction;

import java.math.BigDecimal;
import java.sql.Array;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.sql.Types;
import java.util.ArrayList;
import java.util.List;
import java.util.regex.Pattern;

/**
 * GaussDB 轨迹持久化 Sink。
 *
 * <p>双写：</p>
 * <ol>
 *   <li>{@code zdata_trail_fitting_version}：不可变版本链（推荐 SoR）；</li>
 *   <li>{@code zdata_trail_fitting}：兼容现有 API 查询的 latest 表（UPDATE by cid，
 *       不存在则 INSERT）。</li>
 * </ol>
 *
 * <p>幂等：version_uuid 重放不会产生重复版本行；latest 按 cid 更新。
 * JDBC 失败有限重试后抛异常，由 checkpoint 重放，不吞异常。</p>
 */
@Slf4j
public class GaussDbTrailSink extends RichSinkFunction<TrailVersion> {

    private static final long serialVersionUID = 1L;
    private static final Pattern IDENTIFIER = Pattern.compile("^[A-Za-z_][A-Za-z0-9_]*$");
    private static final String JOB_VERSION = "flink-trail-v2";

    private final TrailJobConfig config;

    private transient Connection connection;
    private transient PreparedStatement versionInsert;
    private transient PreparedStatement latestUpdate;
    private transient PreparedStatement latestInsert;
    private transient PreparedStatement outboxInsert;
    private transient List<TrailVersion> buffer;
    private transient long lastFlushAt;

    private String versionTable;
    private String latestTable;
    private String outboxTable;

    public GaussDbTrailSink(TrailJobConfig config) {
        this.config = config;
    }

    @Override
    public void open(Configuration parameters) throws Exception {
        if (!config.isGaussWriteLatest() && !config.isGaussWriteVersion()) {
            log.info("[GaussDB Sink] latest/version 写入均关闭，sink 空转");
            return;
        }
        validateIdentifier(config.getGaussSchema());
        validateIdentifier(config.getGaussVersionTable());
        validateIdentifier(config.getGaussLatestTable());
        versionTable = config.getGaussSchema() + "." + config.getGaussVersionTable();
        latestTable = config.getGaussSchema() + "." + config.getGaussLatestTable();
        if (config.isGaussWriteLatest() && config.isGaussWriteOutbox()) {
            validateIdentifier(config.getGaussOutboxTable());
            outboxTable = config.getGaussSchema() + "." + config.getGaussOutboxTable();
        }

        Class.forName(config.getGaussDriver());
        connection = DriverManager.getConnection(config.getGaussUrl(),
                config.getGaussUsername(), config.getGaussPassword());
        connection.setAutoCommit(false);

        if (config.isGaussAutoCreate() && config.isGaussWriteVersion()) {
            ensureVersionTable();
        }
        try {
            if (config.isGaussWriteVersion()) {
                versionInsert = connection.prepareStatement(versionInsertSql());
            }
            if (config.isGaussWriteLatest()) {
                latestUpdate = connection.prepareStatement(latestUpdateSql());
                latestInsert = connection.prepareStatement(latestInsertSql());
                if (config.isGaussWriteOutbox()) {
                    outboxInsert = connection.prepareStatement(outboxInsertSql());
                }
            }
        } catch (SQLException e) {
            throw new RuntimeException("GaussDB 目标表不可用，请先执行 sql/v3/004_sync_tables.sql、"
                    + "008_flink_trail_version.sql，或关闭对应写入开关: " + e.getMessage(), e);
        }
        buffer = new ArrayList<>();
        lastFlushAt = System.currentTimeMillis();
        log.info("[GaussDB Sink] 已连接 {}", config.getGaussUrl().split("\\?")[0]);
    }

    @Override
    public void invoke(TrailVersion version, Context context) throws Exception {
        if (version == null || connection == null) {
            return;
        }
        buffer.add(version);
        long now = System.currentTimeMillis();
        if (buffer.size() >= config.getGaussBatchSize()
                || now - lastFlushAt >= config.getGaussFlushIntervalMs()) {
            flush();
        }
    }

    private void flush() {
        if (buffer.isEmpty()) {
            return;
        }
        List<TrailVersion> batch = new ArrayList<>(buffer);
        buffer.clear();
        lastFlushAt = System.currentTimeMillis();
        try {
            if (versionInsert != null) {
                for (TrailVersion version : batch) {
                    bindVersion(version);
                    versionInsert.addBatch();
                }
                versionInsert.executeBatch();
            }
            if (latestUpdate != null) {
                for (TrailVersion version : batch) {
                    if (!shouldWriteLatest(version)) {
                        continue;
                    }
                    bindLatest(version);
                    int updated = latestUpdate.executeUpdate();
                    if (updated == 0) {
                        bindLatestInsert(version);
                        latestInsert.executeUpdate();
                    }
                    if (outboxInsert != null) {
                        bindOutbox(version);
                        outboxInsert.executeUpdate();
                    }
                }
            }
            connection.commit();
            log.debug("[GaussDB Sink] flush {} 条轨迹版本", batch.size());
        } catch (Exception e) {
            try {
                connection.rollback();
            } catch (SQLException rollbackError) {
                log.warn("[GaussDB Sink] rollback 失败: {}", rollbackError.getMessage());
            }
            throw new RuntimeException("GaussDB 轨迹写入失败，batch=" + batch.size(), e);
        }
    }

    @Override
    public void close() throws Exception {
        try {
            if (buffer != null && !buffer.isEmpty()) {
                flush();
            }
        } finally {
            closeQuietly(versionInsert);
            closeQuietly(latestUpdate);
            closeQuietly(latestInsert);
            closeQuietly(outboxInsert);
            if (connection != null) {
                connection.close();
            }
        }
        super.close();
    }

    private void bindVersion(TrailVersion version) throws SQLException {
        versionInsert.setString(1, version.getTrajectoryId());
        versionInsert.setString(2, version.getVersionUuid());
        versionInsert.setLong(3, version.getVersionNo());
        setNullableString(versionInsert, 4, version.getSupersedesVersionUuid());
        versionInsert.setString(5, version.getPlateKey());
        versionInsert.setShort(6, (short) version.getType());
        versionInsert.setInt(7, version.getPointCount());
        versionInsert.setTimestamp(8, toTimestamp(version.getEnterTime()));
        versionInsert.setTimestamp(9, toTimestamp(version.getExitTime()));
        versionInsert.setArray(10, textArray(version.pointJsonList()));
        versionInsert.setString(11, version.getVersionReason());
        versionInsert.setTimestamp(12, new Timestamp(version.getCreatedAt()));
        versionInsert.setString(13, JOB_VERSION);
        versionInsert.setString(14, version.getVersionUuid());
    }

    private void bindLatest(TrailVersion version) throws SQLException {
        FittingRow row = FittingRow.from(version);
        bindLatestCommon(latestUpdate, row, false);
        latestUpdate.setString(20, version.getTrajectoryId());
    }

    private void bindLatestInsert(TrailVersion version) throws SQLException {
        FittingRow row = FittingRow.from(version);
        latestInsert.setString(1, version.getTrajectoryId());
        bindLatestCommon(latestInsert, row, true);
    }

    /**
     * Outbox 事件：与 latest 行同事务写入，由 API relay 发 Kafka search-sync。
     * eventId 含 versionUuid，保证同一轨迹的每个版本最多同步一次；
     * payload 留空，relay 按 pk + extime 回查 latest 行，避免 Flink 复制文档构建逻辑。
     */
    private void bindOutbox(TrailVersion version) throws SQLException {
        // 长度必须 <= search_sync_outbox.event_id varchar(64)
        String eventId = "trail:" + version.getVersionUuid();
        outboxInsert.setString(1, eventId);
        outboxInsert.setString(2, latestTable);
        outboxInsert.setString(3, version.getTrajectoryId());
        outboxInsert.setString(4, "I");
        outboxInsert.setTimestamp(5, new Timestamp(version.getExitTime()));
        outboxInsert.setString(6, eventId);
    }

    private void bindLatestCommon(PreparedStatement ps, FittingRow row, boolean insert) throws SQLException {
        int offset = insert ? 1 : 0;
        setNullableInt(ps, 1 + offset, row.enAxleCount);
        ps.setTimestamp(2 + offset, toTimestamp(row.enterTime));
        setNullableString(ps, 3 + offset, row.enterLaneId);
        setNullableString(ps, 4 + offset, row.enterStationId);
        setNullableString(ps, 5 + offset, row.enterStationName);
        setNullableInt(ps, 6 + offset, row.enVehicleClass);
        ps.setString(7 + offset, row.plateKey);
        setNullableInt(ps, 8 + offset, row.enVehicleType);
        setNullableLong(ps, 9 + offset, row.enWeight);
        ps.setTimestamp(10 + offset, toTimestamp(row.exitTime));
        setNullableString(ps, 11 + offset, row.exitLaneId);
        setNullableString(ps, 12 + offset, row.exitStationId);
        setNullableString(ps, 13 + offset, row.exitStationName);
        setNullableInt(ps, 14 + offset, row.exVehicleClass);
        ps.setString(15 + offset, row.plateKey);
        setNullableInt(ps, 16 + offset, row.exVehicleType);
        setNullableLong(ps, 17 + offset, row.exWeight);
        ps.setArray(18 + offset, textArray(row.pointJsonList));
        ps.setInt(19 + offset, row.trailType);
    }

    /**
     * latest 表按 extime 分区，只在轨迹关闭后写，避免每次追加都改分区键触发行迁移。
     * 空轨迹（点被全部撤销）也不写，避免 extime 为空。
     */
    private boolean shouldWriteLatest(TrailVersion version) {
        if (version.getPointCount() <= 0 || version.getExitTime() <= 0) {
            return false;
        }
        return version.isClosed() || config.isGaussWriteOpenTrails();
    }

    private String versionInsertSql() {
        return "INSERT INTO " + versionTable
                + " (trajectory_id, version_uuid, version_no, supersedes_version_uuid, plate_key,"
                + " trail_type, point_count, enter_time, exit_time, trail_points, version_reason,"
                + " created_at, job_version)"
                + " SELECT ?,?,?,?,?,?,?,?,?,?,?,?,? WHERE NOT EXISTS"
                + " (SELECT 1 FROM " + versionTable + " WHERE version_uuid = ?)";
    }

    private String outboxInsertSql() {
        return "INSERT INTO " + outboxTable
                + " (event_id, table_name, pk, op, event_time, payload, schema_version)"
                + " SELECT ?,?,?,?,?,NULL,1 WHERE NOT EXISTS"
                + " (SELECT 1 FROM " + outboxTable + " WHERE event_id = ?)";
    }

    private String latestUpdateSql() {
        return "UPDATE " + latestTable + " SET enaxlecount=?, entime=?, entolllaneid=?,"
                + " entollstationid=?, entollstationname=?, envehicleclass=?, envehicleid=?,"
                + " envehicletype=?, enweight=?, extime=?, extolllaneid=?, extollstationid=?,"
                + " extollstationname=?, exvehicleclass=?, exvehicleid=?, exvehicletype=?,"
                + " exweight=?, trailpoints=?, trailtype=? WHERE cid=?";
    }

    private String latestInsertSql() {
        return "INSERT INTO " + latestTable
                + " (cid, enaxlecount, entime, entolllaneid, entollstationid, entollstationname,"
                + " envehicleclass, envehicleid, envehicletype, enweight, extime, extolllaneid,"
                + " extollstationid, extollstationname, exvehicleclass, exvehicleid, exvehicletype,"
                + " exweight, trailpoints, trailtype)"
                + " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)";
    }

    private void ensureVersionTable() {
        String ddl = "CREATE TABLE IF NOT EXISTS " + versionTable + " ("
                + " trajectory_id varchar(64) NOT NULL,"
                + " version_uuid varchar(64) NOT NULL,"
                + " version_no bigint NOT NULL,"
                + " supersedes_version_uuid varchar(64),"
                + " plate_key varchar(255) NOT NULL,"
                + " trail_type smallint NOT NULL,"
                + " point_count integer NOT NULL,"
                + " enter_time timestamp(6),"
                + " exit_time timestamp(6),"
                + " trail_points text[] NOT NULL,"
                + " version_reason varchar(32) NOT NULL,"
                + " source_watermark timestamp(6),"
                + " job_version varchar(64),"
                + " dictionary_version bigint,"
                + " created_at timestamp(6) NOT NULL DEFAULT now(),"
                + " CONSTRAINT pk_" + config.getGaussVersionTable() + " PRIMARY KEY (trajectory_id, version_no)"
                + ")";
        try (PreparedStatement statement = connection.prepareStatement(ddl)) {
            statement.execute();
            connection.commit();
            log.info("[GaussDB Sink] 版本表已就绪: {}", versionTable);
        } catch (SQLException e) {
            throw new RuntimeException("创建轨迹版本表失败: " + versionTable, e);
        }
        ensureIndex("uk_" + config.getGaussVersionTable() + "_uuid", "version_uuid", true);
        ensureIndex("idx_" + config.getGaussVersionTable() + "_extime", "exit_time", false);
        ensureIndex("idx_" + config.getGaussVersionTable() + "_plate", "plate_key", false);
    }

    /**
     * openGauss 3.0 不支持 CREATE INDEX IF NOT EXISTS，先查 pg_class 再建。
     */
    private void ensureIndex(String indexName, String columns, boolean unique) {
        String checkSql = "SELECT count(*) FROM pg_class c JOIN pg_namespace n"
                + " ON n.oid = c.relnamespace WHERE n.nspname = ? AND c.relname = ?"
                + " AND c.relkind IN ('i','I')";
        try (PreparedStatement check = connection.prepareStatement(checkSql)) {
            check.setString(1, config.getGaussSchema());
            check.setString(2, indexName);
            try (java.sql.ResultSet rs = check.executeQuery()) {
                if (rs.next() && rs.getInt(1) > 0) {
                    return;
                }
            }
        } catch (SQLException e) {
            log.warn("[GaussDB Sink] 检查索引失败 {}: {}", indexName, e.getMessage());
            return;
        }
        String ddl = "CREATE " + (unique ? "UNIQUE " : "") + "INDEX " + indexName
                + " ON " + versionTable + " (" + columns + ")";
        try (PreparedStatement statement = connection.prepareStatement(ddl)) {
            statement.execute();
            connection.commit();
        } catch (SQLException e) {
            log.warn("[GaussDB Sink] 可选索引创建失败 {}: {}", indexName, e.getMessage());
        }
    }

    private Array textArray(List<String> items) throws SQLException {
        return connection.createArrayOf("text", items.toArray(new String[0]));
    }

    private Timestamp toTimestamp(long millis) {
        return millis <= 0 ? null : new Timestamp(millis);
    }

    private void setNullableString(PreparedStatement ps, int index, String value) throws SQLException {
        if (value == null || value.isEmpty()) {
            ps.setNull(index, Types.VARCHAR);
        } else {
            ps.setString(index, value);
        }
    }

    private void setNullableInt(PreparedStatement ps, int index, Integer value) throws SQLException {
        if (value == null) {
            ps.setNull(index, Types.SMALLINT);
        } else {
            ps.setInt(index, value);
        }
    }

    private void setNullableLong(PreparedStatement ps, int index, Long value) throws SQLException {
        if (value == null) {
            ps.setNull(index, Types.INTEGER);
        } else {
            ps.setLong(index, value);
        }
    }

    private void closeQuietly(PreparedStatement statement) {
        if (statement != null) {
            try {
                statement.close();
            } catch (SQLException ignore) {
                // ignore
            }
        }
    }

    private void validateIdentifier(String identifier) {
        if (identifier == null || !IDENTIFIER.matcher(identifier).matches()) {
            throw new IllegalArgumentException("非法 SQL 标识符: " + identifier);
        }
    }

    /** 由轨迹点推导 zdata_trail_fitting 的入口/出口字段。 */
    static class FittingRow {
        Integer enAxleCount;
        Long enWeight;
        Integer enVehicleClass;
        Integer enVehicleType;
        String enterLaneId;
        String enterStationId;
        String enterStationName;

        Integer exVehicleClass;
        Integer exVehicleType;
        Long exWeight;
        String exitLaneId;
        String exitStationId;
        String exitStationName;

        long enterTime;
        long exitTime;
        String plateKey;
        List<String> pointJsonList;
        int trailType;

        static FittingRow from(TrailVersion version) {
            FittingRow row = new FittingRow();
            row.enterTime = version.getEnterTime();
            row.exitTime = version.getExitTime();
            row.plateKey = version.getPlateKey();
            row.pointJsonList = version.pointJsonList();
            row.trailType = version.getType();

            TrailPoint enter = findPoint(version.getPoints(), "FeeStationEnter");
            TrailPoint exit = findPoint(version.getPoints(), "FeeStationExit");
            if (enter != null) {
                row.enterLaneId = enter.attribute("entolllaneid");
                row.enterStationId = enter.attribute("entollstationid");
                row.enterStationName = enter.attribute("entollstationname");
                row.enAxleCount = toInt(enter.attribute("enaxlecount"));
                row.enWeight = toLong(enter.attribute("enweight"));
                row.enVehicleClass = toInt(enter.attribute("vehicleclass"));
                row.enVehicleType = toInt(enter.attribute("vehicletype"));
            }
            if (exit != null) {
                row.exitLaneId = exit.attribute("extolllaneid");
                row.exitStationId = exit.attribute("extollstationid");
                row.exitStationName = exit.attribute("extollstationname");
                row.exVehicleClass = toInt(exit.attribute("exvehicleclass"));
                row.exVehicleType = toInt(exit.attribute("exvehicletype"));
                row.exWeight = toLong(exit.attribute("exweight"));
                if (row.enterStationId == null) {
                    row.enterStationId = exit.attribute("entollstationid");
                }
                if (row.enWeight == null) {
                    row.enWeight = toLong(exit.attribute("enweight"));
                }
                if (row.enAxleCount == null) {
                    row.enAxleCount = toInt(exit.attribute("enaxlecount"));
                }
            }
            return row;
        }

        private static TrailPoint findPoint(List<TrailPoint> points, String stateType) {
            for (TrailPoint point : points) {
                if (stateType.equalsIgnoreCase(point.getStateType())) {
                    return point;
                }
            }
            return null;
        }

        private static Integer toInt(String value) {
            if (value == null || value.isEmpty()) {
                return null;
            }
            try {
                return new BigDecimal(value.trim()).intValue();
            } catch (NumberFormatException e) {
                return null;
            }
        }

        private static Long toLong(String value) {
            if (value == null || value.isEmpty()) {
                return null;
            }
            try {
                return new BigDecimal(value.trim()).longValue();
            } catch (NumberFormatException e) {
                return null;
            }
        }
    }
}
