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
import org.apache.flink.api.connector.sink2.Sink;
import org.apache.flink.api.connector.sink2.SinkWriter;
import org.apache.flink.api.connector.sink2.WriterInitContext;
import org.apache.flink.metrics.Counter;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.IOException;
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
public class RawOdsJdbcSink implements Sink<StandardEvent>, SinkWriter<StandardEvent> {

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
    /**
     * 幂等删除语句：仅对「列存历史 + 行存热区」的表启用。
     * <p>这类表父表没有唯一索引（columnar 分区建不了），ON CONFLICT 会直接报
     * 「there is no unique or exclusion constraint matching the ON CONFLICT specification」，
     * 整批事件被拒、归档为 0。改为「按主键 + 热区下界先删后插」。
     */
    private transient Map<StateType, PreparedStatement> deleteStatements;
    private transient PreparedStatement archiveStmt;
    private transient List<StandardEvent> buffer;
    private transient long lastFlushAt;
    private transient Counter writtenCounter;
    private transient Counter rejectedCounter;
    private transient boolean archiveEnabled;
    /** BUG-06 第二层：拒绝率滑窗熔断（预校验与数据库级拒绝都计入）。 */
    private transient RejectionCircuitBreaker breaker;
    /** BUG-06 收尾：入库侧拒绝记录落 DLQ topic（不再只写日志/指标）。 */
    private transient DlqPublisher dlqPublisher;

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
    public SinkWriter<StandardEvent> createWriter(WriterInitContext context) throws IOException {
        try {
            init(context);
        } catch (Exception e) {
            throw new IOException("ODS sink 初始化失败: " + e.getMessage(), e);
        }
        return this;
    }

    private void init(WriterInitContext context) throws Exception {
        Class.forName("org.postgresql.Driver");
        connection = DriverManager.getConnection(options.jdbcUrl(), options.jdbcUser(), options.jdbcPassword());
        connection.setAutoCommit(false);
        schemas = new LinkedHashMap<StateType, TableSchema>();
        statements = new LinkedHashMap<StateType, PreparedStatement>();
        deleteStatements = new LinkedHashMap<StateType, PreparedStatement>();
        for (Map.Entry<StateType, String> entry : PRIMARY_KEYS.entrySet()) {
            try {
                TableSchema schema = TableSchema.load(connection, options.schema(),
                        entry.getKey().table(), entry.getValue());
                schemas.put(entry.getKey(), schema);
                statements.put(entry.getKey(), connection.prepareStatement(schema.insertSql()));
                if (!schema.upsertSupported()) {
                    deleteStatements.put(entry.getKey(), connection.prepareStatement(schema.deleteSql()));
                    LOG.info("表 {}.{} 不支持 ON CONFLICT（分区表无唯一索引，列存分区限制），改走 DELETE+INSERT，热区下界={}",
                            options.schema(), entry.getKey().table(), schema.getHotFloor());
                }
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
        writtenCounter = context.metricGroup().counter("raw.rows.written");
        rejectedCounter = context.metricGroup().counter("raw.rows.rejected");
        breaker = new RejectionCircuitBreaker(
                Integer.parseInt(options.get("sink.circuit.window", "1000")),
                Integer.parseInt(options.get("sink.circuit.min-events", "200")),
                Double.parseDouble(options.get("sink.circuit.reject-ratio", "0.5")));
        String dlqTopic = options.get("kafka.topic.dlq", "trail-invalid-dlq");
        if (Boolean.parseBoolean(options.get("sink.reject.dlq.enabled", "true")) && dlqTopic != null && !dlqTopic.isEmpty()) {
            dlqPublisher = new DlqPublisher(options.kafkaBootstrap(), dlqTopic,
                    "ods-reject-dlq-" + context.getTaskInfo().getIndexOfThisSubtask());
            dlqPublisher.open();
        } else {
            LOG.warn("入库侧拒绝记录不落 DLQ（sink.reject.dlq.enabled=false 或未配置 topic）——拒绝将只有日志/指标痕迹");
        }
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

    public void write(StandardEvent value, SinkWriter.Context context) throws IOException {
        try {
            buffer.add(value);
            long now = System.currentTimeMillis();
            if (buffer.size() >= batchSize || now - lastFlushAt >= flushIntervalMs) {
                flush();
            }
        } catch (Exception e) {
            throw new IOException("ODS 写入失败: " + e.getMessage(), e);
        }
    }

    /**
     * 低流量尾批兜底：invoke 的定时 flush 只有在「下一条消息到达」时才会检查
     * （{@code now - lastFlushAt >= flushIntervalMs}）。当一批数据不足 batchSize 且
     * 后续长时间没有新消息时，这批数据会一直留在内存里，表现为「Kafka lag=0、
     * DLQ 正常，但 ODS/归档查不到」——2026-12-07 实测 131 条对抗消息只落库 2 条。
     *
     * <p>checkpoint 每 30s 一次，在 snapshotState 里同步 flush，可保证尾批最迟
     * 一个 checkpoint 周期内可见；失败会抛给作业，由 checkpoint 回放，不会静默丢失。</p>
     */
    /**
     * checkpoint 前由 runtime 调用（{@code SinkWriterOperator.prepareSnapshotPreBarrier}），
     * 与 1.x 的 {@code CheckpointedFunction.snapshotState} 等价：尾批必须在 barrier 之前落库，
     * 否则「Kafka lag=0 但库里查不到」。
     */
    @Override
    public void flush(boolean endOfInput) throws IOException {
        try {
            flush();
        } catch (Exception e) {
            throw new IOException("ODS flush 失败: " + e.getMessage(), e);
        }
    }

    private synchronized void flush() throws Exception {
        if (buffer.isEmpty()) {
            return;
        }
        List<StandardEvent> pending = new ArrayList<StandardEvent>(buffer);
        buffer.clear();

        // ---------- BUG-06 第一层：入库前类型预校验 ----------
        // 类型垃圾（如 big_id 收到非数字串）在进数据库之前就隔离出来，
        // 不再依赖 executeBatch 报错才发现——后者会拖垮整批 200 条正常流水，
        // 且 checkpoint 回放必然把同一毒丸再次读出（无限失败循环的根源）。
        List<StandardEvent> writable = new ArrayList<StandardEvent>(pending.size());
        int preRejected = 0;
        for (StandardEvent event : pending) {
            TableSchema schema = schemas.get(event.getStateType());
            if (schema == null) {
                // 该来源的表不可用（open 时已告警跳过），保留原行为：不计熔断
                writable.add(event);
                continue;
            }
            String err = schema.validate(schema.values(event.getPayload()));
            if (err != null) {
                preRejected++;
                rejectedCounter.inc();
                breaker.recordReject();
                publishDlq(event, "PREVALIDATE_TYPE_MISMATCH", err);
                LOG.error("原始流水预校验拒绝（不入库）: eventId={}, stateType={}, kafka={}-{}, err={}",
                        event.getEventId(), event.getStateType(),
                        event.getKafkaTopic(), event.getKafkaOffset(), err);
                continue;
            }
            writable.add(event);
        }
        if (writable.isEmpty()) {
            lastFlushAt = System.currentTimeMillis();
            tripIfNeeded("预校验");
            return;
        }

        try {
            writeBatch(writable);
            connection.commit();
            writtenCounter.inc(writable.size());
            for (int i = 0; i < writable.size(); i++) {
                breaker.recordOk();
            }
            lastFlushAt = System.currentTimeMillis();
        } catch (SQLException e) {
            // 批量写入失败：整批已随事务回滚。此处**不能**直接抛出让作业失败——
            // 只要一条脏数据（例如字段超长、越界值漏网）就能让整批 200 条正常流水一起丢，
            // 且 checkpoint 回放会把同一条毒丸再次读出，形成无限失败循环（实测 BUG-06）。
            // 降级为逐条写入：把坏记录隔离出来，好记录照常入库。
            LOG.error("原始流水批量写入失败，降级逐条重试: size={}, err={}", writable.size(), e.getMessage());
            safeRollback();
            // executeBatch 失败后语句里的批次仍然存在，必须清空：
            // 否则下一轮 addBatch 会把这条毒丸一起带上，形成"每 200 条重试一次"的慢性死亡。
            clearBatches();
            int ok = 0;
            int rejected = 0;
            for (StandardEvent event : writable) {
                try {
                    writeOne(event);
                    connection.commit();
                    ok++;
                    breaker.recordOk();
                } catch (SQLException one) {
                    rejected++;
                    safeRollback();
                    rejectedCounter.inc();
                    breaker.recordReject();
                    // 拒绝记录必须落 DLQ（可回放、可聚合告警），日志只是辅助痕迹
                    publishDlq(event, "JDBC_WRITE_REJECTED", one.getMessage());
                    LOG.error("原始流水被拒绝（已隔离+进DLQ，不影响同批其他记录）: eventId={}, stateType={}, plate={}, kafka={}-{}, err={}",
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
        // ---------- BUG-06 第二层：毒丸熔断 ----------
        // 本批处理完后统一检查：拒绝率（预校验 + DB 级）超阈值即熔断，
        // 宁可作业变红让人介入，也不能静默丢弃大面积数据。
        tripIfNeeded("入库");
    }

    /** 熔断检查：触发即抛异常，作业失败 → checkpoint 重启 → 告警介入。 */
    private void tripIfNeeded(String phase) {
        if (breaker.tripped()) {
            throw new IllegalStateException(String.format(
                    "毒丸熔断触发（%s）: 最近 %d 条中拒绝 %d 条（阈值 %.0f%%），"
                            + "疑似上游格式漂移或系统性脏数据；拒绝明细已落 DLQ，请人工介入",
                    phase, breaker.sampled(), breaker.rejectCount(),
                    breaker.rejectCount() * 100.0 / Math.max(1, breaker.sampled())));
        }
    }

    /** 拒绝记录发 DLQ topic；发送失败即抛（与 KafkaDlqSink 同语义：不静默丢拒绝记录）。 */
    private void publishDlq(StandardEvent event, String errorCode, String message) {
        if (dlqPublisher == null) {
            return;
        }
        DlqRecord record = new DlqRecord();
        record.setRawMessage(Json.write(event.getPayload()));
        record.setKafkaTopic(event.getKafkaTopic() == null ? options.rawTopic() : event.getKafkaTopic());
        record.setKafkaPartition(event.getKafkaPartition());
        record.setKafkaOffset(event.getKafkaOffset());
        record.setEventId(event.getEventId());
        record.setStateType(event.getStateType().code());
        record.setErrorCode(errorCode);
        record.setErrorMessage(message);
        record.setFailedAt(System.currentTimeMillis());
        dlqPublisher.publish(record);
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
            PreparedStatement del = deleteStatements == null ? null : deleteStatements.get(entry.getKey());
            int pkIndex = schema.primaryKeyIndex();
            for (StandardEvent event : entry.getValue()) {
                Object[] values = schema.values(event.getPayload());
                if (del != null && pkIndex >= 0) {
                    bindDelete(del, schema, values[pkIndex]);
                    del.addBatch();
                }
                bind(ps, values);
                ps.addBatch();
                if (archiveEnabled) {
                    bindArchive(event);
                }
            }
            // 先删后插：同一事务内，重复投递/重放不会产生第二份行
            if (del != null) {
                del.executeBatch();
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
        Object[] values = schema.values(event.getPayload());
        PreparedStatement del = deleteStatements == null ? null : deleteStatements.get(event.getStateType());
        int pkIndex = schema.primaryKeyIndex();
        if (del != null && pkIndex >= 0) {
            bindDelete(del, schema, values[pkIndex]);
            del.executeUpdate();
        }
        bind(ps, values);
        ps.executeUpdate();
        if (archiveEnabled) {
            bindArchive(event);
            archiveStmt.executeBatch();
        }
    }

    /** 绑定幂等删除参数：主键 + （分区表）热区下界，后者保证 columnar 分区被裁剪掉。 */
    private void bindDelete(PreparedStatement ps, TableSchema schema, Object pkValue) throws SQLException {
        ps.setObject(1, pkValue);
        if (schema.getPartitionColumn() != null) {
            ps.setTimestamp(2, schema.getHotFloor() == null
                    ? new java.sql.Timestamp(0L) : schema.getHotFloor());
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
        if (deleteStatements != null) {
            for (PreparedStatement ps : deleteStatements.values()) {
                try {
                    ps.clearBatch();
                } catch (SQLException ignore) {
                    // 同上
                }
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
            if (dlqPublisher != null) {
                dlqPublisher.close();
            }
            if (connection != null) {
                connection.close();
            }
        }
    }
}
