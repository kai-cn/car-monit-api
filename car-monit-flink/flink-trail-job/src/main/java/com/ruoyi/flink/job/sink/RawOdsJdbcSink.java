/*
 * @description 原始流水入库 Sink。按 information_schema 自省列结构，把 payload 中同名列写入对应 ODS 表，
 *              并追加一份全量 JSON 归档（ods_raw_event_archive），解决两个生产问题：
 *              1) ODS 表列会随厂商升级增删，硬编码列清单必然失效；
 *              2) Kafka 保留期有限，超出保留期的回放/补算需要原始事件归档。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.job.sink;

import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.jdbc.TableSchema;
import com.ruoyi.flink.common.model.StandardEvent;
import com.ruoyi.flink.common.util.Json;
import org.apache.flink.configuration.Configuration;
import org.apache.flink.metrics.Counter;
import org.apache.flink.streaming.api.functions.sink.RichSinkFunction;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.util.ArrayList;
import java.util.EnumMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * ODS 原始流水写入。
 */
public class RawOdsJdbcSink extends RichSinkFunction<StandardEvent> {

    private static final long serialVersionUID = 1L;
    private static final Logger LOG = LoggerFactory.getLogger(RawOdsJdbcSink.class);

    private static final Map<StateType, String> PRIMARY_KEYS = new EnumMap<StateType, String>(StateType.class);

    static {
        PRIMARY_KEYS.put(StateType.GANTRY_CAPTURE, "big_id");
        PRIMARY_KEYS.put(StateType.PROV_CAPTURE, "big_id");
        PRIMARY_KEYS.put(StateType.STATION_CAPTURE, "big_id");
        PRIMARY_KEYS.put(StateType.FEE_RECORD, "big_id");
        PRIMARY_KEYS.put(StateType.FEE_STATION_ENTER, "big_id");
        PRIMARY_KEYS.put(StateType.FEE_STATION_EXIT, "big_id");
        PRIMARY_KEYS.put(StateType.BORDER_WEIGHING, "datauuid");
        PRIMARY_KEYS.put(StateType.SERVICE_AREA_CAPTURE, "big_id");
    }

    private final PipelineOptions options;
    private final int batchSize;
    private final long flushIntervalMs;

    private transient Connection connection;
    private transient Map<StateType, TableSchema> schemas;
    private transient Map<StateType, PreparedStatement> statements;
    private transient PreparedStatement archiveStmt;
    private transient List<StandardEvent> buffer;
    private transient long lastFlushAt;
    private transient Counter writtenCounter;
    private transient Counter rejectedCounter;
    private transient boolean archiveEnabled;

    public RawOdsJdbcSink(PipelineOptions options) {
        this.options = options;
        this.batchSize = options.getInt("jdbc.batch.size");
        this.flushIntervalMs = options.getLong("jdbc.flush.interval.ms");
    }

    private static final java.util.concurrent.ExecutorService FLUSH_POOL =
            java.util.concurrent.Executors.newCachedThreadPool(r -> {
                Thread t = new Thread(r, "ods-sink-close-flush");
                t.setDaemon(true);
                return t;
            });
    private static final long FLUSH_TIMEOUT_MS = 15_000L;

    @Override
    public void open(Configuration parameters) throws Exception {
        Class.forName("org.postgresql.Driver");
        connection = DriverManager.getConnection(options.jdbcUrl(), options.jdbcUser(), options.jdbcPassword());
        connection.setAutoCommit(false);
        schemas = new LinkedHashMap<StateType, TableSchema>();
        statements = new LinkedHashMap<StateType, PreparedStatement>();
        for (Map.Entry<StateType, String> entry : PRIMARY_KEYS.entrySet()) {
            try {
                TableSchema schema = TableSchema.load(connection, options.schema(),
                        entry.getKey().table(), entry.getValue());
                schemas.put(entry.getKey(), schema);
                statements.put(entry.getKey(), connection.prepareStatement(schema.insertSql()));
            } catch (SQLException e) {
                // 单表缺失不应阻断整条链路：其余来源仍可入库与拼接
                LOG.warn("ODS 表不可用，跳过该来源: {} ({})", entry.getKey().table(), e.getMessage());
            }
        }
        if (statements.isEmpty()) {
            throw new IllegalStateException("没有任何 ODS 表可用，请检查 schema 与建表脚本");
        }
        archiveEnabled = options.getBoolean("sink.raw.archive.enabled");
        if (archiveEnabled) {
            try {
                archiveStmt = connection.prepareStatement(
                        "INSERT INTO " + options.schema() + ".ods_raw_event_archive"
                                + " (event_id, state_type, source_table, plate_key, plate_raw, capture_time,"
                                + " ingest_time, location_code, payload, kafka_topic, kafka_partition, kafka_offset)"
                                + " VALUES (?,?,?,?,?,?,?,?,?::jsonb,?,?,?) ON CONFLICT (event_id) DO NOTHING");
            } catch (SQLException e) {
                LOG.warn("原始归档表不可用，归档关闭: {}", e.getMessage());
                archiveEnabled = false;
            }
        }
        buffer = new ArrayList<StandardEvent>(batchSize);
        lastFlushAt = System.currentTimeMillis();
        writtenCounter = getRuntimeContext().getMetricGroup().counter("raw.rows.written");
        rejectedCounter = getRuntimeContext().getMetricGroup().counter("raw.rows.rejected");
    }

    /** cancel/close 阶段的限时 flush：超时即放弃在途批次，绝不让 task 关闭线程无限阻塞。 */
    private void flushWithTimeout() throws Exception {
        if (buffer.isEmpty()) {
            return;
        }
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

    public void invoke(StandardEvent value, Context context) throws Exception {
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
        List<StandardEvent> pending = new ArrayList<StandardEvent>(buffer);
        buffer.clear();
        try {
            writeBatch(pending);
            connection.commit();
            writtenCounter.inc(pending.size());
            lastFlushAt = System.currentTimeMillis();
        } catch (SQLException e) {
            // 批量写入失败：整批已随事务回滚。此处**不能**直接抛出让作业失败——
            // 只要一条脏数据（例如 big_id 非数字、字段超长）就能让整批 200 条正常流水一起丢，
            // 且 checkpoint 回放会把同一条毒丸再次读出，形成无限失败循环（实测 BUG-06）。
            // 降级为逐条写入：把坏记录隔离出来，好记录照常入库。
            LOG.error("原始流水批量写入失败，降级逐条重试: size={}, err={}", pending.size(), e.getMessage());
            safeRollback();
            // executeBatch 失败后语句里的批次仍然存在，必须清空：
            // 否则下一轮 addBatch 会把这条毒丸一起带上，形成"每 200 条重试一次"的慢性死亡。
            clearBatches();
            int ok = 0;
            int rejected = 0;
            for (StandardEvent event : pending) {
                try {
                    writeOne(event);
                    connection.commit();
                    ok++;
                } catch (SQLException one) {
                    rejected++;
                    safeRollback();
                    rejectedCounter.inc();
                    // 脏数据必须留下可定位的痕迹：eventId + 车牌 + 来源 + 原始异常
                    LOG.error("原始流水被拒绝（已隔离，不影响同批其他记录）: eventId={}, stateType={}, plate={}, kafka={}-{}, err={}",
                            event.getEventId(), event.getStateType(), event.getPlateRaw(),
                            event.getKafkaTopic(), event.getKafkaOffset(), one.getMessage());
                }
            }
            writtenCounter.inc(ok);
            lastFlushAt = System.currentTimeMillis();
            if (rejected > 0 && ok == 0) {
                // 整批都是脏数据时仍然失败：这不是单条毒丸，而是系统性错误（表结构漂移/权限/连接）
                throw new IllegalStateException("原始流水整批写入失败，请检查表结构与权限", e);
            }
            LOG.warn("原始流水降级写入完成: 成功={}, 拒绝={}", ok, rejected);
        }
    }

    private void writeBatch(List<StandardEvent> events) throws SQLException {
        Map<StateType, List<StandardEvent>> grouped = new EnumMap<StateType, List<StandardEvent>>(StateType.class);
        for (StandardEvent event : events) {
            grouped.computeIfAbsent(event.getStateType(), k -> new ArrayList<StandardEvent>()).add(event);
        }
        for (Map.Entry<StateType, List<StandardEvent>> entry : grouped.entrySet()) {
            PreparedStatement ps = statements.get(entry.getKey());
            TableSchema schema = schemas.get(entry.getKey());
            if (ps == null) {
                continue;
            }
            for (StandardEvent event : entry.getValue()) {
                bind(ps, schema.values(event.getPayload()));
                ps.addBatch();
                if (archiveEnabled) {
                    bindArchive(event);
                }
            }
            ps.executeBatch();
        }
        if (archiveEnabled) {
            archiveStmt.executeBatch();
        }
    }

    /** 单条写入（降级路径）。归档表同样单条写，避免归档失败连带业务行回滚。 */
    private void writeOne(StandardEvent event) throws SQLException {
        PreparedStatement ps = statements.get(event.getStateType());
        TableSchema schema = schemas.get(event.getStateType());
        if (ps == null) {
            return;
        }
        bind(ps, schema.values(event.getPayload()));
        ps.executeUpdate();
        if (archiveEnabled) {
            bindArchive(event);
            archiveStmt.executeBatch();
        }
    }

    private void safeRollback() {
        try {
            connection.rollback();
        } catch (SQLException ignore) {
            // 连接已断开时由上层重启恢复，这里不再二次抛出
        }
    }

    /** 清空所有语句的待执行批次，用于 executeBatch 失败后的降级路径。 */
    private void clearBatches() {
        for (PreparedStatement ps : statements.values()) {
            try {
                ps.clearBatch();
            } catch (SQLException ignore) {
                // 单条语句清空失败不影响其他语句
            }
        }
        if (archiveStmt != null) {
            try {
                archiveStmt.clearBatch();
            } catch (SQLException ignore) {
                // 同上
            }
        }
    }

    private void bindArchive(StandardEvent event) throws SQLException {
        archiveStmt.setString(1, event.getEventId());
        archiveStmt.setString(2, event.getStateType().code());
        archiveStmt.setString(3, event.getSourceTable());
        archiveStmt.setString(4, event.getPlateKey());
        archiveStmt.setString(5, event.getPlateRaw());
        archiveStmt.setTimestamp(6, Timestamp.from(event.getCaptureTime()));
        archiveStmt.setTimestamp(7, Timestamp.from(event.getIngestTime() == null
                ? java.time.Instant.now() : event.getIngestTime()));
        archiveStmt.setString(8, event.getLocationCode());
        archiveStmt.setString(9, Json.write(event.getPayload()));
        archiveStmt.setString(10, event.getKafkaTopic() == null ? options.rawTopic() : event.getKafkaTopic());
        archiveStmt.setInt(11, event.getKafkaPartition());
        archiveStmt.setLong(12, event.getKafkaOffset());
        archiveStmt.addBatch();
    }

    private void bind(PreparedStatement ps, Object[] values) throws SQLException {
        for (int i = 0; i < values.length; i++) {
            ps.setObject(i + 1, values[i]);
        }
    }

    @Override
    public void close() throws Exception {
        try {
            // cancel 阶段的最后一次 flush 必须限时：DB 慢或连接僵死时若让 task 线程阻塞在
            // flush 上，slot 永不释放，后续作业会因 slot 不足整体停摆（2026-12-07 实测卡死 3 分钟以上，
            // 且被清库的数据会在数分钟后复活，污染对抗断言）。
            // 在途数据由 checkpoint 恢复 + 幂等 upsert 兜底，放弃的只是最后一次未提交批次。
            flushWithTimeout();
        } finally {
            if (statements != null) {
                for (PreparedStatement ps : statements.values()) {
                    try {
                        ps.close();
                    } catch (SQLException ignored) {
                        // 关闭阶段忽略
                    }
                }
            }
            if (archiveStmt != null) {
                archiveStmt.close();
            }
            if (connection != null) {
                connection.close();
            }
        }
    }
}
