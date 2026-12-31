/*
 * @description 原始流水入库 Sink（opt2 表结构 + 39 号扩展表 + opt2 归档表）。
 *              Kafka 报文的 legacy payload 先经 Opt2OdsMapper 转成 opt2 列值：
 *              1) 8 张 ODS 主表按业务自然键幂等写入（先删后插）；
 *              2) 4 张 *_ext 扩展表以同一确定性 big_id 1:1 按需写入（全空行不写），与主表同事务提交；
 *              3) 原始事件以 zlib 压缩写入 ods_raw_event_archive（payload_z，payload_codec=1）。
 *              保留原有「批量预校验 → 整批写 → 失败降级逐条隔离 + DLQ + 拒绝率熔断」容错机制。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02（2026-12-26 opt2 / 39 号全链路适配）
 */
package com.ruoyi.flink.job.sink;

import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.jdbc.Opt2OdsMapper;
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
import java.sql.Types;
import java.util.ArrayList;
import java.util.EnumMap;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * ODS 原始流水写入（opt2）。
 */
public class RawOdsJdbcSink implements Sink<StandardEvent>, SinkWriter<StandardEvent> {

    private static final long serialVersionUID = 1L;
    private static final Logger LOG = LoggerFactory.getLogger(RawOdsJdbcSink.class);

    private static final List<StateType> OPT2_SOURCES = new ArrayList<StateType>();

    static {
        OPT2_SOURCES.add(StateType.GANTRY_CAPTURE);
        OPT2_SOURCES.add(StateType.PROV_CAPTURE);
        OPT2_SOURCES.add(StateType.STATION_CAPTURE);
        OPT2_SOURCES.add(StateType.FEE_RECORD);
        OPT2_SOURCES.add(StateType.FEE_STATION_ENTER);
        OPT2_SOURCES.add(StateType.FEE_STATION_EXIT);
        OPT2_SOURCES.add(StateType.BORDER_WEIGHING);
        OPT2_SOURCES.add(StateType.SERVICE_AREA_CAPTURE);
    }

    private final PipelineOptions options;
    private final int batchSize;
    private final long flushIntervalMs;

    private transient Connection connection;
    private transient Opt2OdsMapper mapper;
    private transient Map<StateType, TableSchema> schemas;
    private transient Map<StateType, PreparedStatement> statements;
    private transient Map<StateType, PreparedStatement> deleteStatements;
    private transient Map<String, TableSchema> extSchemas;
    private transient Map<String, PreparedStatement> extStatements;
    private transient Map<String, PreparedStatement> extDeleteStatements;
    private transient Map<StateType, PreparedStatement> extNaturalDeletes;
    private transient PreparedStatement archiveStmt;
    private transient List<StandardEvent> buffer;
    private transient Map<StandardEvent, Opt2OdsMapper.Row> preparedRows;
    private transient Map<StandardEvent, Object[]> preparedMainValues;
    private transient Map<StandardEvent, Object[]> preparedExtValues;
    private transient long lastFlushAt;
    private transient Counter writtenCounter;
    private transient Counter rejectedCounter;
    private transient boolean archiveEnabled;
    private transient RejectionCircuitBreaker breaker;
    private transient DlqPublisher dlqPublisher;
    /** 原生多值 INSERT + IN 批量自然键删除（pgjdbc 不会重写带 ON CONFLICT 的 INSERT，默认关闭保持兼容）。 */
    private final boolean nativeBulkEnabled;
    private final boolean predeleteEnabled;
    private final int nativeBulkChunkRows;
    private transient Map<StateType, Map<Integer, PreparedStatement>> nativeBulkInserts;
    private transient Map<StateType, Map<Integer, PreparedStatement>> nativeBulkDeletes;
    private transient Map<String, Map<Integer, PreparedStatement>> nativeBulkExtInserts;
    private transient Map<String, Map<Integer, PreparedStatement>> nativeBulkExtDeletes;
    private transient Map<String, Map<Integer, PreparedStatement>> nativeBulkExtNaturalDeletes;

    public RawOdsJdbcSink(PipelineOptions options) {
        this.options = options;
        this.batchSize = options.getInt("jdbc.batch.size");
        this.flushIntervalMs = options.getLong("jdbc.flush.interval.ms");
        this.nativeBulkEnabled = Boolean.parseBoolean(options.get("sink.raw.native-bulk.enabled", "false"));
        // 洁净无重放灌库（produce 首跑）可关自然键预删以省 PG 索引扫描与往返；big_id 由自然键确定性生成，
        // ON CONFLICT DO NOTHING 仍保证精确重放不重复入库。默认 true 保持原有语义。
        this.predeleteEnabled = Boolean.parseBoolean(options.get("sink.raw.predelete.enabled", "true"));
        this.nativeBulkChunkRows = Math.max(10, Integer.parseInt(options.get("sink.raw.native-bulk.chunk-rows", "200")));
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
        initCore();
        writtenCounter = context.metricGroup().counter("raw.rows.written");
        rejectedCounter = context.metricGroup().counter("raw.rows.rejected");
        String dlqTopic = options.get("kafka.topic.dlq", "trail-invalid-dlq");
        if (Boolean.parseBoolean(options.get("sink.reject.dlq.enabled", "true")) && dlqTopic != null && !dlqTopic.isEmpty()) {
            dlqPublisher = new DlqPublisher(options.kafkaBootstrap(), dlqTopic,
                    "ods-reject-dlq-" + context.getTaskInfo().getIndexOfThisSubtask());
            dlqPublisher.open();
        } else {
            LOG.warn("入库侧拒绝记录不落 DLQ（sink.reject.dlq.enabled=false）");
        }
    }

    /** 集成测试入口：不走 Flink WriterInitContext，直接连真实库初始化。 */
    void initForTest(int subtask) throws Exception {
        initCore();
    }

    private void initCore() throws Exception {
        Class.forName("org.postgresql.Driver");
        connection = DriverManager.getConnection(options.jdbcUrl(), options.jdbcUser(), options.jdbcPassword());
        connection.setAutoCommit(false);
        String schemaName = options.schema();

        Opt2OdsMapper.Dictionaries dict = Opt2OdsMapper.Dictionaries.load(connection, schemaName);
        mapper = new Opt2OdsMapper(dict);

        schemas = new EnumMap<StateType, TableSchema>(StateType.class);
        statements = new EnumMap<StateType, PreparedStatement>(StateType.class);
        deleteStatements = new EnumMap<StateType, PreparedStatement>(StateType.class);
        for (StateType type : OPT2_SOURCES) {
            try {
                TableSchema ts = TableSchema.load(connection, schemaName, type.table(), "big_id");
                schemas.put(type, ts);
                statements.put(type, connection.prepareStatement(ts.insertSql()));
                deleteStatements.put(type, connection.prepareStatement(naturalDeleteSql(schemaName, type)));
            } catch (SQLException e) {
                LOG.warn("opt2 ODS 表不可用，跳过该来源: {} ({})", type.table(), e.getMessage());
            }
        }
        if (statements.isEmpty()) {
            throw new IllegalStateException("没有任何 opt2 ODS 表可用，请检查 schema 与迁移结果");
        }

        extSchemas = new HashMap<String, TableSchema>();
        extStatements = new HashMap<String, PreparedStatement>();
        extDeleteStatements = new HashMap<String, PreparedStatement>();
        extNaturalDeletes = new EnumMap<StateType, PreparedStatement>(StateType.class);
        for (String extTable : new String[]{
                "ods_rt_szdn_snapshot_flow_provcapture_addcode_ext",
                "ods_lwzxsfsj_fee_records_01_ext",
                "ods_lwzxsfsj_fee_station_enter_01_ext",
                "ods_lwzxsfsj_fee_station_exit_01_ext"}) {
            try {
                TableSchema es = TableSchema.load(connection, schemaName, extTable, "big_id");
                extSchemas.put(extTable, es);
                extStatements.put(extTable, connection.prepareStatement(es.insertSql()));
                extDeleteStatements.put(extTable, connection.prepareStatement(
                        "DELETE FROM " + schemaName + "." + extTable + " WHERE big_id = ?"));
            } catch (SQLException e) {
                LOG.warn("opt2 ext 表不可用，跳过该扩展表写入: {} ({})", extTable, e.getMessage());
            }
        }

        // 主表按业务自然键重放时 big_id 可能变化，需先清掉旧主行关联的同 big_id 扩展行，避免孤儿 ext。
        for (StateType type : new StateType[]{
                StateType.PROV_CAPTURE, StateType.FEE_RECORD,
                StateType.FEE_STATION_ENTER, StateType.FEE_STATION_EXIT}) {
            String extTable = Opt2OdsMapper.extTableOf(type);
            if (extSchemas.containsKey(extTable)) {
                extNaturalDeletes.put(type, connection.prepareStatement(
                        "DELETE FROM " + schemaName + "." + extTable + " WHERE big_id IN ("
                                + "SELECT big_id FROM " + schemaName + "." + type.table()
                                + naturalDeleteSql(schemaName, type).substring(("DELETE FROM " + schemaName + "." + type.table()).length())
                                + ")"));
            }
        }

        archiveEnabled = options.getBoolean("sink.raw.archive.enabled");
        if (archiveEnabled) {
            try {
                archiveStmt = connection.prepareStatement(
                        "INSERT INTO " + schemaName + ".ods_raw_event_archive"
                                + " (big_id, capture_time, ingest_time, created_at, kafka_offset, location_code,"
                                + " state_type, source_table, payload_codec, kafka_topic, kafka_partition,"
                                + " plate_raw, payload_z, event_id)"
                                + " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?::uuid) ON CONFLICT (event_id) DO NOTHING");
            } catch (SQLException e) {
                LOG.warn("原始归档表不可用，归档关闭: {}", e.getMessage());
                archiveEnabled = false;
            }
        }
        buffer = new ArrayList<StandardEvent>(batchSize);
        preparedRows = new HashMap<StandardEvent, Opt2OdsMapper.Row>();
        preparedMainValues = new HashMap<StandardEvent, Object[]>();
        preparedExtValues = new HashMap<StandardEvent, Object[]>();
        nativeBulkInserts = new EnumMap<StateType, Map<Integer, PreparedStatement>>(StateType.class);
        nativeBulkDeletes = new EnumMap<StateType, Map<Integer, PreparedStatement>>(StateType.class);
        nativeBulkExtInserts = new HashMap<String, Map<Integer, PreparedStatement>>();
        nativeBulkExtDeletes = new HashMap<String, Map<Integer, PreparedStatement>>();
        nativeBulkExtNaturalDeletes = new HashMap<String, Map<Integer, PreparedStatement>>();
        lastFlushAt = System.currentTimeMillis();
        breaker = new RejectionCircuitBreaker(
                Integer.parseInt(options.get("sink.circuit.window", "1000")),
                Integer.parseInt(options.get("sink.circuit.min-events", "200")),
                Double.parseDouble(options.get("sink.circuit.reject-ratio", "0.5")));
        LOG.info("ODS Sink 就绪（opt2）: 主表 {} 张，ext 表 {} 张，归档={}", schemas.size(), extStatements.size(), archiveEnabled);
    }

    /** 主表业务自然键幂等删除 SQL（重放/订正同一业务记录时先删后插，不产生重复行）。 */
    private static String naturalDeleteSql(String schemaName, StateType type) {
        String from = "DELETE FROM " + schemaName + "." + type.table();
        switch (type) {
            case FEE_RECORD:
                return from + " WHERE plate = ? AND transtime = ?::timestamp";
            case FEE_STATION_ENTER:
                return from + " WHERE plate = ? AND entime = ?::timestamp";
            case FEE_STATION_EXIT:
                return from + " WHERE plate = ? AND extime = ?::timestamp";
            default:
                return from + " WHERE datauuid = ?::uuid";
        }
    }

    private void bindNaturalDelete(PreparedStatement del, StateType type, Map<String, Object> main)
            throws SQLException {
        if (type == StateType.FEE_RECORD || type == StateType.FEE_STATION_ENTER || type == StateType.FEE_STATION_EXIT) {
            del.setObject(1, main.get("plate"));
            Object time = type == StateType.FEE_RECORD ? main.get("transtime")
                    : (type == StateType.FEE_STATION_ENTER ? main.get("entime") : main.get("extime"));
            del.setObject(2, time);
        } else {
            del.setObject(1, main.get("datauuid"));
        }
    }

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
        clearPrepared();

        List<StandardEvent> writable = new ArrayList<StandardEvent>(pending.size());
        for (StandardEvent event : pending) {
            TableSchema schema = schemas.get(event.getStateType());
            if (schema == null) {
                continue;
            }
            Opt2OdsMapper.Row row = mapper.map(event.getStateType(), event.getPayload(),
                    event.getCaptureTime() == null ? System.currentTimeMillis() : event.getCaptureTime().toEpochMilli(),
                    extSchemas);
            Object[] mainValues = schema.fitLength(schema.valuesExactLower(row.main));
            String err = schema.validate(mainValues);
            if (err != null) {
                if (rejectedCounter != null) {
                    rejectedCounter.inc();
                }
                breaker.recordReject();
                publishDlq(event, "PREVALIDATE_TYPE_MISMATCH", err);
                LOG.error("原始流水预校验拒绝（不入库）: eventId={}, stateType={}, kafka={}-{}, err={}",
                        event.getEventId(), event.getStateType(),
                        event.getKafkaTopic(), event.getKafkaOffset(), err);
                continue;
            }
            Object[] extValues = null;
            String extTable = Opt2OdsMapper.extTableOf(event.getStateType());
            if (row.ext != null && extTable != null && extSchemas.get(extTable) != null) {
                TableSchema es = extSchemas.get(extTable);
                extValues = es.fitLength(es.valuesExactLower(row.ext));
                String extErr = es.validate(extValues);
                if (extErr != null) {
                    LOG.warn("ext 行预校验失败，仅写主表（保留主行不丢数据）: eventId={}, ext={}, err={}",
                            event.getEventId(), extTable, extErr);
                    extValues = null;
                }
            }
            preparedRows.put(event, row);
            preparedMainValues.put(event, mainValues);
            if (extValues != null) {
                preparedExtValues.put(event, extValues);
            }
            writable.add(event);
        }
        if (writable.isEmpty()) {
            lastFlushAt = System.currentTimeMillis();
            clearPrepared();
            tripIfNeeded("预校验");
            return;
        }

        try {
            writeBatch(writable);
            connection.commit();
            if (writtenCounter != null) {
                writtenCounter.inc(writable.size());
            }
            for (int i = 0; i < writable.size(); i++) {
                breaker.recordOk();
            }
            lastFlushAt = System.currentTimeMillis();
        } catch (SQLException e) {
            LOG.error("原始流水批量写入失败，降级逐条重试: size={}, err={}", writable.size(), e.getMessage());
            safeRollback();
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
                    if (rejectedCounter != null) {
                        rejectedCounter.inc();
                    }
                    breaker.recordReject();
                    publishDlq(event, "JDBC_WRITE_REJECTED", one.getMessage());
                    LOG.error("原始流水被拒绝（已隔离+进DLQ，不影响同批其他记录）: eventId={}, stateType={}, plate={}, err={}",
                            event.getEventId(), event.getStateType(), event.getPlateRaw(), one.getMessage());
                }
            }
            if (writtenCounter != null) {
                writtenCounter.inc(ok);
            }
            lastFlushAt = System.currentTimeMillis();
            if (rejected > 0 && ok == 0) {
                throw new IllegalStateException("原始流水整批写入失败，请检查表结构与权限", e);
            }
            LOG.warn("原始流水降级写入完成: 成功={}, 拒绝={}", ok, rejected);
        } finally {
            clearPrepared();
        }
        tripIfNeeded("入库");
    }

    private void clearPrepared() {
        if (preparedRows != null) {
            preparedRows.clear();
        }
        if (preparedMainValues != null) {
            preparedMainValues.clear();
        }
        if (preparedExtValues != null) {
            preparedExtValues.clear();
        }
    }

    private Opt2OdsMapper.Row rowOf(StandardEvent event) {
        return preparedRows.get(event);
    }

    private void tripIfNeeded(String phase) {
        if (breaker.tripped()) {
            throw new IllegalStateException(String.format(
                    "毒丸熔断触发（%s）: 最近 %d 条中拒绝 %d 条（阈值 %.0f%%），"
                            + "疑似上游格式漂移或系统性脏数据；拒绝明细已落 DLQ，请人工介入",
                    phase, breaker.sampled(), breaker.rejectCount(),
                    breaker.rejectCount() * 100.0 / Math.max(1, breaker.sampled())));
        }
    }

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
        Map<StateType, List<StandardEvent>> grouped =
                new EnumMap<StateType, List<StandardEvent>>(StateType.class);
        for (StandardEvent event : events) {
            if (statements.containsKey(event.getStateType()) && rowOf(event) != null) {
                grouped.computeIfAbsent(event.getStateType(), k -> new ArrayList<StandardEvent>()).add(event);
            }
        }
        for (Map.Entry<StateType, List<StandardEvent>> entry : grouped.entrySet()) {
            StateType type = entry.getKey();
            PreparedStatement ps = statements.get(type);
            PreparedStatement del = deleteStatements.get(type);
            String extTable = Opt2OdsMapper.extTableOf(type);
            PreparedStatement extPs = extTable == null ? null : extStatements.get(extTable);
            PreparedStatement extDel = extTable == null ? null : extDeleteStatements.get(extTable);
            PreparedStatement extNaturalDel = extNaturalDeletes.get(type);
            List<StandardEvent> extEvents = new ArrayList<StandardEvent>();
            for (StandardEvent event : entry.getValue()) {
                Opt2OdsMapper.Row row = rowOf(event);
                if (!nativeBulkEnabled) {
                    if (extNaturalDel != null) {
                        bindNaturalDelete(extNaturalDel, type, row.main);
                        extNaturalDel.addBatch();
                    }
                    bindNaturalDelete(del, type, row.main);
                    del.addBatch();
                    bind(ps, preparedMainValues.get(event));
                    ps.addBatch();
                    if (extPs != null && preparedExtValues.get(event) != null) {
                        extDel.setLong(1, row.bigId);
                        extDel.addBatch();
                        bind(extPs, preparedExtValues.get(event));
                        extPs.addBatch();
                    }
                } else if (extPs != null && preparedExtValues.get(event) != null) {
                    extEvents.add(event);
                }
                if (archiveEnabled) {
                    bindArchive(event);
                }
            }
            if (!nativeBulkEnabled) {
                if (extNaturalDel != null) {
                    extNaturalDel.executeBatch();
                }
                del.executeBatch();
                ps.executeBatch();
                if (extPs != null && !extEvents.isEmpty()) {
                    extDel.executeBatch();
                    extPs.executeBatch();
                }
            } else {
                // native bulk：ext 自然键孤儿清理、ext 主键删除、ext 多值插入也全部按 chunk 一条 SQL，
                // 杜绝 pgjdbc 不重写 DELETE / ON CONFLICT 造成的数十万条逐行网络往返。
                if (predeleteEnabled) {
                    if (extNaturalDel != null && extTable != null) {
                        bulkExtNaturalDelete(type, extTable, entry.getValue());
                    }
                    bulkMainNaturalDelete(type, entry.getValue());
                }
                bulkMainInsert(type, entry.getValue());
                if (extPs != null && !extEvents.isEmpty()) {
                    if (predeleteEnabled) {
                        bulkExtDelete(extTable, extEvents);
                    }
                    bulkExtInsert(extTable, extEvents);
                }
            }
        }
        if (archiveEnabled && archiveStmt != null) {
            archiveStmt.executeBatch();
        }
    }

    /** ext 孤儿行批量清理：与主表同一自然键子查询，但每个 chunk 只发一条 SQL。 */
    private void bulkExtNaturalDelete(StateType type, String extTable, List<StandardEvent> list) throws SQLException {
        String mainTable = options.schema() + "." + type.table();
        String extFull = options.schema() + "." + extTable;
        String timeCol = type == StateType.FEE_RECORD ? "transtime"
                : (type == StateType.FEE_STATION_ENTER ? "entime" : "extime");
        boolean dual = type == StateType.FEE_RECORD || type == StateType.FEE_STATION_ENTER
                || type == StateType.FEE_STATION_EXIT;
        Map<Integer, PreparedStatement> cache = nativeBulkExtNaturalDeletes.computeIfAbsent(
                extTable, k -> new HashMap<Integer, PreparedStatement>());
        for (int from = 0; from < list.size(); from += nativeBulkChunkRows) {
            int to = Math.min(list.size(), from + nativeBulkChunkRows);
            int n = to - from;
            PreparedStatement stmt = prepareChunk(cache, n, () -> {
                StringBuilder sql = new StringBuilder("DELETE FROM ").append(extFull)
                        .append(" WHERE big_id IN (SELECT big_id FROM ").append(mainTable).append(" WHERE ");
                if (dual) {
                    sql.append("(plate,").append(timeCol).append(") IN (");
                    for (int i = 0; i < n; i++) {
                        if (i > 0) sql.append(',');
                        sql.append("(?::varchar,?::timestamp)");
                    }
                    sql.append("))");
                } else {
                    sql.append("datauuid IN (");
                    for (int i = 0; i < n; i++) {
                        if (i > 0) sql.append(',');
                        sql.append("?::uuid");
                    }
                    sql.append("))");
                }
                return sql.toString();
            });
            try {
                bindNaturalKeys(stmt, type, list, from, to, timeCol, dual);
                stmt.executeUpdate();
            } catch (SQLException e) {
                throw e;
            }
        }
    }

    private void bulkExtDelete(String extTable, List<StandardEvent> extEvents) throws SQLException {
        String head = "DELETE FROM " + options.schema() + "." + extTable + " WHERE big_id IN (";
        Map<Integer, PreparedStatement> cache = nativeBulkExtDeletes.computeIfAbsent(
                extTable, k -> new HashMap<Integer, PreparedStatement>());
        for (int from = 0; from < extEvents.size(); from += nativeBulkChunkRows) {
            int to = Math.min(extEvents.size(), from + nativeBulkChunkRows);
            int n = to - from;
            PreparedStatement stmt = prepareChunk(cache, n, () -> {
                StringBuilder sql = new StringBuilder(head);
                for (int i = 0; i < n; i++) {
                    if (i > 0) sql.append(',');
                    sql.append('?');
                }
                return sql.append(')').toString();
            });
            int p = 1;
            for (int i = from; i < to; i++) {
                stmt.setLong(p++, rowOf(extEvents.get(i)).bigId);
            }
            stmt.executeUpdate();
        }
    }

    private void bulkExtInsert(String extTable, List<StandardEvent> extEvents) throws SQLException {
        PreparedStatement ps = extStatements.get(extTable);
        if (ps == null) {
            return;
        }
        try {
            for (StandardEvent event : extEvents) {
                bind(ps, preparedExtValues.get(event));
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

    /**
     * 按 chunk 行数 n 缓存服务端 PreparedStatement（DELETE 用，参数少、计划小），
     * 非满块（尾块）同样命中缓存，避免每次尾块都触发数千参数的 PG PREPARE/DEALLOCATE。
     * 单表最多缓存 600 个不同 n 的计划，超出时清空重建防止无限膨胀。
     */
    private PreparedStatement prepareChunk(Map<Integer, PreparedStatement> cache, int n,
                                           java.util.function.Supplier<String> sqlSupplier)
            throws SQLException {
        PreparedStatement stmt = cache.get(n);
        if (stmt == null) {
            if (cache.size() >= 600) {
                for (PreparedStatement old : cache.values()) {
                    try {
                        old.close();
                    } catch (SQLException ignored) {
                        // 忽略关闭异常
                    }
                }
                cache.clear();
            }
            stmt = connection.prepareStatement(sqlSupplier.get());
            cache.put(n, stmt);
        }
        return stmt;
    }

    private void bindNaturalKeys(PreparedStatement stmt, StateType type, List<StandardEvent> list,
                                 int from, int to, String timeCol, boolean dual) throws SQLException {
        int p = 1;
        for (int i = from; i < to; i++) {
            Map<String, Object> main = rowOf(list.get(i)).main;
            if (dual) {
                stmt.setObject(p++, main.get("plate"));
                stmt.setObject(p++, main.get(timeCol));
            } else {
                stmt.setObject(p++, main.get("datauuid"));
            }
        }
    }

    /** 单字段（datauuid）或收费双字段 (plate, 时间列) 的批量自然键删除：一批一条 SQL。 */
    private void bulkMainNaturalDelete(StateType type, List<StandardEvent> list) throws SQLException {
        String table = options.schema() + "." + type.table();
        String timeCol = type == StateType.FEE_RECORD ? "transtime"
                : (type == StateType.FEE_STATION_ENTER ? "entime" : "extime");
        boolean dual = type == StateType.FEE_RECORD || type == StateType.FEE_STATION_ENTER
                || type == StateType.FEE_STATION_EXIT;
        Map<Integer, PreparedStatement> cache = nativeBulkDeletes.computeIfAbsent(
                type, k -> new HashMap<Integer, PreparedStatement>());
        for (int from = 0; from < list.size(); from += nativeBulkChunkRows) {
            int to = Math.min(list.size(), from + nativeBulkChunkRows);
            int n = to - from;
            PreparedStatement stmt = prepareChunk(cache, n, () -> {
                StringBuilder sql = new StringBuilder("DELETE FROM ").append(table).append(" WHERE ");
                if (dual) {
                    sql.append("(plate,").append(timeCol).append(") IN (");
                    for (int i = 0; i < n; i++) {
                        if (i > 0) sql.append(',');
                        sql.append("(?::varchar,?::timestamp)");
                    }
                } else {
                    sql.append("datauuid IN (");
                    for (int i = 0; i < n; i++) {
                        if (i > 0) sql.append(',');
                        sql.append("?::uuid");
                    }
                }
                return sql.append(')').toString();
            });
            bindNaturalKeys(stmt, type, list, from, to, timeCol, dual);
            stmt.executeUpdate();
        }
    }

    /**
     * 主表批量 INSERT：复用单条模板（含 ON CONFLICT）+ addBatch()，
     * 由 pgjdbc reWriteBatchedInserts=true 在客户端纯 Java 拼成多值 INSERT（已实测支持 ON CONFLICT
     * 及 bytea/uuid/Timestamp 混合参数），无需在 Java 侧拼 SQL 字符串，也不会对尾块做服务端 PREPARE。
     */
    private void bulkMainInsert(StateType type, List<StandardEvent> list) throws SQLException {
        PreparedStatement ps = statements.get(type);
        if (ps == null) {
            return;
        }
        try {
            for (StandardEvent event : list) {
                bind(ps, preparedMainValues.get(event));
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

    private void writeOne(StandardEvent event) throws SQLException {
        PreparedStatement ps = statements.get(event.getStateType());
        if (ps == null) {
            return;
        }
        Opt2OdsMapper.Row row = rowOf(event);
        Object[] mainValues = preparedMainValues.get(event);
        PreparedStatement del = deleteStatements.get(event.getStateType());
        PreparedStatement extNaturalDel = extNaturalDeletes.get(event.getStateType());
        if (extNaturalDel != null) {
            bindNaturalDelete(extNaturalDel, event.getStateType(), row.main);
            extNaturalDel.executeUpdate();
        }
        bindNaturalDelete(del, event.getStateType(), row.main);
        del.executeUpdate();
        bind(ps, mainValues);
        ps.executeUpdate();

        String extTable = Opt2OdsMapper.extTableOf(event.getStateType());
        Object[] extValues = preparedExtValues.get(event);
        if (extTable != null && row.ext != null && extValues != null && extStatements.get(extTable) != null) {
            PreparedStatement extDel = extDeleteStatements.get(extTable);
            extDel.setLong(1, row.bigId);
            extDel.executeUpdate();
            bind(extStatements.get(extTable), extValues);
            extStatements.get(extTable).executeUpdate();
        }
        if (archiveEnabled) {
            bindArchive(event);
            archiveStmt.executeBatch();
        }
    }

    private void bindArchive(StandardEvent event) throws SQLException {
        long captureMs = event.getCaptureTime() == null ? System.currentTimeMillis() : event.getCaptureTime().toEpochMilli();
        long ingestMs = event.getIngestTime() == null ? System.currentTimeMillis() : event.getIngestTime().toEpochMilli();
        Map<String, Object> a = mapper.archiveRow(event.getStateType(), event.getPayload(), captureMs, ingestMs,
                event.getKafkaTopic(), event.getKafkaPartition(), event.getKafkaOffset(),
                event.getLocationCode(), event.getEventId());
        archiveStmt.setLong(1, ((Number) a.get("big_id")).longValue());
        archiveStmt.setObject(2, a.get("capture_time"));
        archiveStmt.setObject(3, a.get("ingest_time"));
        archiveStmt.setObject(4, a.get("created_at"));
        archiveStmt.setLong(5, ((Number) a.get("kafka_offset")).longValue());
        if (a.get("location_code") == null) {
            archiveStmt.setNull(6, Types.INTEGER);
        } else {
            archiveStmt.setInt(6, ((Number) a.get("location_code")).intValue());
        }
        archiveStmt.setShort(7, ((Number) a.get("state_type")).shortValue());
        archiveStmt.setShort(8, ((Number) a.get("source_table")).shortValue());
        archiveStmt.setShort(9, ((Number) a.get("payload_codec")).shortValue());
        archiveStmt.setShort(10, ((Number) a.get("kafka_topic")).shortValue());
        archiveStmt.setShort(11, ((Number) a.get("kafka_partition")).shortValue());
        if (a.get("plate_raw") == null) {
            archiveStmt.setNull(12, Types.VARCHAR);
        } else {
            archiveStmt.setString(12, String.valueOf(a.get("plate_raw")));
        }
        archiveStmt.setBytes(13, (byte[]) a.get("payload_z"));
        archiveStmt.setString(14, String.valueOf(a.get("event_id")));
        archiveStmt.addBatch();
    }

    private void bind(PreparedStatement ps, Object[] values) throws SQLException {
        for (int i = 0; i < values.length; i++) {
            ps.setObject(i + 1, values[i]);
        }
    }

    private void safeRollback() {
        try {
            connection.rollback();
        } catch (SQLException ignore) {
            // 忽略
        }
    }

    private void clearBatches() {
        clearBatchGroup(statements);
        clearBatchGroup(deleteStatements);
        clearBatchGroup(extStatements);
        clearBatchGroup(extDeleteStatements);
        clearBatchGroup(extNaturalDeletes);
        if (archiveStmt != null) {
            try {
                archiveStmt.clearBatch();
            } catch (SQLException ignore) {
                // 忽略
            }
        }
    }

    private static void clearBatchGroup(Map<?, PreparedStatement> map) {
        if (map == null) {
            return;
        }
        for (PreparedStatement ps : map.values()) {
            try {
                ps.clearBatch();
            } catch (SQLException ignore) {
                // 忽略
            }
        }
    }

    @Override
    public void close() throws Exception {
        try {
            flushWithTimeout();
        } finally {
            closeQuietly();
        }
    }

    private void closeQuietly() {
        closeGroup(statements);
        closeGroup(deleteStatements);
        closeGroup(extStatements);
        closeGroup(extDeleteStatements);
        closeGroup(extNaturalDeletes);
        closeNestedGroup(nativeBulkInserts);
        closeNestedGroup(nativeBulkDeletes);
        closeNestedGroup(nativeBulkExtInserts);
        closeNestedGroup(nativeBulkExtDeletes);
        closeNestedGroup(nativeBulkExtNaturalDeletes);
        closeQuietly(archiveStmt);
        if (dlqPublisher != null) {
            dlqPublisher.close();
        }
        if (connection != null) {
            try {
                connection.close();
            } catch (SQLException ignore) {
                // 忽略
            }
        }
    }

    private static void closeNestedGroup(Map<?, Map<Integer, PreparedStatement>> map) {
        if (map == null) {
            return;
        }
        for (Map<Integer, PreparedStatement> sub : map.values()) {
            closeGroup(sub);
        }
        map.clear();
    }

    private static void closeGroup(Map<?, PreparedStatement> map) {
        if (map == null) {
            return;
        }
        for (PreparedStatement ps : map.values()) {
            closeQuietly(ps);
        }
    }

    private static void closeQuietly(PreparedStatement ps) {
        if (ps != null) {
            try {
                ps.close();
            } catch (SQLException ignore) {
                // 忽略
            }
        }
    }
}
