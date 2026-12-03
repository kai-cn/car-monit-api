/*
 * @description Outbox → ES 同步中继（relay）。GaussDB 是唯一真相，ES 是可重建派生索引：
 *              事实行与 outbox 行在同一事务提交，本中继只读 outbox、只写 ES，成功后把行置 SENT。
 *              这样「DB 成功、ES 失败」不会丢数据（行仍在 PENDING），「ES 成功、DB 未提交」
 *              也只会导致重复索引（_id + external_gte 版本控制保证幂等）。
 * @author claude-sonnet-4.5
 * @date 2026-12-03
 */
package com.ruoyi.flink.es;

import com.ruoyi.flink.common.es.SearchDocBuilder;
import com.ruoyi.flink.common.util.Json;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.IOException;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Instant;
import java.time.YearMonth;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;

/**
 * Outbox 同步中继。
 *
 * <p>并发模型：{@code SELECT ... FOR UPDATE SKIP LOCKED} 取批，多个 relay 实例可水平扩展且不会
 * 抢到同一行；ES 写入在事务内完成，提交即代表「已索引 + 已置 SENT」，崩溃后未提交的行会被下一轮重新索引。</p>
 *
 * <p>顺序模型：同一业务行的多次更新共享 {@code event_id = table:pk}，但每次更新产生新的
 * {@code version}（全局序列）。ES 侧用 {@code external_gte}，因此即使两个 relay 乱序写入，
 * 旧版本也会被拒绝（409 视为成功），不会出现「旧快照覆盖新快照」。</p>
 */
public class OutboxRelay implements AutoCloseable {

    private static final Logger LOG = LoggerFactory.getLogger(OutboxRelay.class);
    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");
    /** 单次 IN 查询的主键数量上限：PG 参数上限 65535，500 兼顾计划缓存与往返次数。 */
    private static final int LOOKUP_CHUNK = 500;

    private final EsConfig config;
    private final EsHttpClient client;
    private final EsIndexAdmin admin;
    private final SearchDocBuilder docBuilder = new SearchDocBuilder();

    private Connection connection;
    private final Map<String, Boolean> ensuredMonths = new HashMap<String, Boolean>();
    private volatile boolean running = true;

    private final AtomicLong readRows = new AtomicLong();
    private final AtomicLong indexedDocs = new AtomicLong();
    private final AtomicLong failedRows = new AtomicLong();
    private final Map<String, AtomicLong> perTable = new LinkedHashMap<String, AtomicLong>();

    public OutboxRelay(EsConfig config, EsHttpClient client, EsIndexAdmin admin) {
        this.config = config;
        this.client = client;
        this.admin = admin;
    }

    /** 处理一批 PENDING 行，返回本轮处理行数（0 表示当前无积压）。 */
    public int runOnce() throws Exception {
        List<Row> rows = fetchBatch();
        if (rows.isEmpty()) {
            return 0;
        }
        readRows.addAndGet(rows.size());
        List<EsHttpClient.BulkItem> items = new ArrayList<EsHttpClient.BulkItem>(rows.size());
        List<Row> pendingRows = new ArrayList<Row>(rows.size());
        List<Row> permanentFailures = new ArrayList<Row>();
        Map<String, Row> byDocId = new LinkedHashMap<String, Row>();
        Map<String, Map<String, String>> prefetched = prefetchMissingPayloads(rows);

        for (Row row : rows) {
            String family = SearchDocBuilder.familyOf(row.tableName);
            if (family == null) {
                row.error = "表不在 ES 索引白名单: " + row.tableName;
                permanentFailures.add(row);
                continue;
            }
            boolean delete = "D".equalsIgnoreCase(row.op);
            String source = null;
            if (!delete) {
                source = row.payload;
                if (source == null || source.trim().isEmpty()) {
                    // outbox 只存增量摘要时按主键回查（本批已批量预取，避免 N+1 全表扫描）
                    Map<String, String> docs = prefetched.get(family);
                    source = docs == null ? null : docs.get(row.pk);
                }
                if (source == null) {
                    row.error = "payload 为空且按主键回查无数据";
                    permanentFailures.add(row);
                    continue;
                }
            }
            String index = ensureIndexFor(family, row.eventTime);
            items.add(new EsHttpClient.BulkItem(index, row.pk, row.version, source, delete));
            pendingRows.add(row);
            byDocId.put(row.pk, row);
        }

        if (!items.isEmpty()) {
            EsHttpClient.BulkResult result = client.bulk(items, config.getInt("es.bulk.max-retries"));
            indexedDocs.addAndGet(result.succeeded());
            for (String rejected : result.rejectedIds()) {
                Row row = byDocId.get(rejected);
                if (row != null) {
                    row.error = "bulk 拒绝: " + result.errors();
                    permanentFailures.add(row);
                }
            }
        }

        markResults(pendingRows, permanentFailures);
        LOG.info("relay 批次完成: 读取 {} 条, 索引 {} 条, 失败 {} 条", rows.size(), items.size(), permanentFailures.size());
        return rows.size();
    }

    /** 常驻运行：按 poll 间隔拉取，直到时长到期或收到停止信号。 */
    public void run() throws Exception {
        long deadline = config.getLong("relay.duration.seconds") > 0
                ? System.currentTimeMillis() + config.getLong("relay.duration.seconds") * 1000L
                : Long.MAX_VALUE;
        boolean once = config.getBoolean("relay.once");
        while (running) {
            int processed = runOnce();
            if (once) {
                break;
            }
            if (System.currentTimeMillis() >= deadline) {
                LOG.info("relay 达到运行时长时间，退出");
                break;
            }
            if (processed == 0) {
                sleep(config.getLong("relay.poll.interval.ms"));
            }
        }
        LOG.info("relay 退出: 读取 {} 条, 索引 {} 条, 失败 {} 条, 分表 {}", readRows.get(), indexedDocs.get(),
                failedRows.get(), statsJson());
    }

    /** 请求停止（由 shutdown hook 调用）。 */
    public void stop() {
        running = false;
    }

    private List<Row> fetchBatch() throws SQLException {
        int batch = config.getInt("relay.batch.size");
        String sql = "SELECT id, event_id, table_name, pk, op, event_time, payload, \"version\", retry_count"
                + " FROM " + config.schema() + ".search_sync_outbox"
                + " WHERE status = 'PENDING' ORDER BY id LIMIT ? FOR UPDATE SKIP LOCKED";
        List<Row> rows = new ArrayList<Row>(batch);
        try (PreparedStatement ps = connection().prepareStatement(sql)) {
            ps.setInt(1, batch);
            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) {
                    Row row = new Row();
                    row.id = rs.getLong(1);
                    row.eventId = rs.getString(2);
                    row.tableName = rs.getString(3);
                    row.pk = rs.getString(4);
                    row.op = rs.getString(5);
                    Timestamp eventTime = rs.getTimestamp(6);
                    row.eventTime = eventTime == null ? Instant.now() : eventTime.toInstant();
                    row.payload = rs.getString(7);
                    row.version = rs.getLong(8);
                    row.retryCount = rs.getInt(9);
                    rows.add(row);
                }
            }
        }
        return rows;
    }

    /**
     * 写入结果：成功置 SENT；可重试失败保留 PENDING 并累加 retry_count；
     * 达到上限或永久错误置 FAILED 并落死信，绝不静默丢弃。
     */
    private void markResults(List<Row> rows, List<Row> permanentFailures) throws SQLException {
        Map<Long, Row> failed = new LinkedHashMap<Long, Row>();
        for (Row row : permanentFailures) {
            failed.put(row.id, row);
        }
        String sentSql = "UPDATE " + config.schema() + ".search_sync_outbox"
                + " SET status='SENT', sent_at=now(), retry_count=0, last_error=NULL WHERE id=?";
        String retrySql = "UPDATE " + config.schema() + ".search_sync_outbox"
                + " SET retry_count=retry_count+1, last_error=? WHERE id=?";
        String failSql = "UPDATE " + config.schema() + ".search_sync_outbox"
                + " SET status='FAILED', last_error=? WHERE id=?";
        String dlqSql = "INSERT INTO " + config.schema() + ".search_sync_dlq"
                + " (event_id, table_name, pk, op, event_time, payload, error_message, retry_count)"
                + " VALUES (?,?,?,?,?,?,?,?)";
        int maxRetry = config.getInt("relay.max-retry");
        try (PreparedStatement sent = connection.prepareStatement(sentSql);
             PreparedStatement retry = connection.prepareStatement(retrySql);
             PreparedStatement fail = connection.prepareStatement(failSql);
             PreparedStatement dlq = connection.prepareStatement(dlqSql)) {
            for (Row row : rows) {
                Row failure = failed.get(row.id);
                if (failure == null) {
                    sent.setLong(1, row.id);
                    sent.addBatch();
                    perTable.computeIfAbsent(row.tableName, k -> new AtomicLong()).incrementAndGet();
                } else {
                    String error = truncate(failure.error);
                    if (row.retryCount + 1 >= maxRetry) {
                        fail.setString(1, error);
                        fail.setLong(2, row.id);
                        fail.addBatch();
                        dlq.setString(1, row.eventId);
                        dlq.setString(2, row.tableName);
                        dlq.setString(3, row.pk);
                        dlq.setString(4, row.op);
                        dlq.setTimestamp(5, Timestamp.from(row.eventTime));
                        dlq.setString(6, row.payload);
                        dlq.setString(7, error);
                        dlq.setInt(8, row.retryCount + 1);
                        dlq.addBatch();
                        failedRows.incrementAndGet();
                    } else {
                        retry.setString(1, error);
                        retry.setLong(2, row.id);
                        retry.addBatch();
                    }
                }
            }
            sent.executeBatch();
            retry.executeBatch();
            fail.executeBatch();
            dlq.executeBatch();
            connection.commit();
        }
    }

    /** 按业务时间选月索引，并保证索引存在（跨月补发时自动建）。 */
    private String ensureIndexFor(String family, Instant eventTime) throws IOException {
        YearMonth month = YearMonth.from(eventTime.atZone(ZONE));
        String index = EsIndexAdmin.monthlyIndex(family, month);
        if (!ensuredMonths.containsKey(index)) {
            admin.ensureMonth(family, month);
            ensuredMonths.put(index, Boolean.TRUE);
        }
        return index;
    }

    /**
     * 批量预取缺失 payload 的文档。
     *
     * <p>原实现每行一次 {@code SELECT * WHERE pk=?}，在 800 万行、pk 无索引时会退化成
     * 全表扫描，333 行就足以把 relay 卡死数分钟。改为按索引族分组、每 500 个主键一次
     * {@code IN} 查询：一次批次最多 3 条 SQL，且都走主键索引。</p>
     *
     * @return family -> (pk -> 文档 JSON)
     */
    private Map<String, Map<String, String>> prefetchMissingPayloads(List<Row> rows) throws SQLException {
        Map<String, List<String>> grouped = new LinkedHashMap<String, List<String>>();
        for (Row row : rows) {
            if ("D".equalsIgnoreCase(row.op)) {
                continue;
            }
            if (row.payload != null && !row.payload.trim().isEmpty()) {
                continue;
            }
            String family = SearchDocBuilder.familyOf(row.tableName);
            if (family == null) {
                continue;
            }
            grouped.computeIfAbsent(family, k -> new ArrayList<String>()).add(row.pk);
        }
        Map<String, Map<String, String>> result = new LinkedHashMap<String, Map<String, String>>();
        for (Map.Entry<String, List<String>> entry : grouped.entrySet()) {
            result.put(entry.getKey(), loadDocuments(entry.getKey(), entry.getValue()));
        }
        return result;
    }

    /** 按主键批量回查源表并构建检索文档。 */
    private Map<String, String> loadDocuments(String family, List<String> pks) throws SQLException {
        Map<String, String> docs = new LinkedHashMap<String, String>();
        String table;
        String pkColumn;
        if (SearchDocBuilder.TABLE_SNAPSHOT.equals(family)) {
            table = "ods_rt_szdn_snapshot_flow_addcode";
            pkColumn = "big_id";
        } else if (SearchDocBuilder.TABLE_FEE.equals(family)) {
            table = "ods_lwzxsfsj_fee_records_01";
            pkColumn = "big_id";
        } else {
            table = "zdata_trail_fitting";
            pkColumn = "cid";
        }
        for (int offset = 0; offset < pks.size(); offset += LOOKUP_CHUNK) {
            List<String> chunk = pks.subList(offset, Math.min(offset + LOOKUP_CHUNK, pks.size()));
            StringBuilder placeholders = new StringBuilder();
            for (int i = 0; i < chunk.size(); i++) {
                placeholders.append(i == 0 ? "?" : ",?");
            }
            String sql = "SELECT * FROM " + config.schema() + "." + table
                    + " WHERE " + pkColumn + " IN (" + placeholders + ")";
            try (PreparedStatement ps = connection.prepareStatement(sql)) {
                for (int i = 0; i < chunk.size(); i++) {
                    ps.setString(i + 1, chunk.get(i));
                }
                try (ResultSet rs = ps.executeQuery()) {
                    while (rs.next()) {
                        Map<String, Object> values = new LinkedHashMap<String, Object>();
                        for (int i = 1; i <= rs.getMetaData().getColumnCount(); i++) {
                            values.put(rs.getMetaData().getColumnLabel(i), rs.getObject(i));
                        }
                        Map<String, Object> doc = docBuilder.build(table, values);
                        if (doc != null) {
                            docs.put(String.valueOf(values.get(pkColumn)), Json.write(doc));
                        }
                    }
                }
            }
        }
        return docs;
    }

    private Connection connection() throws SQLException {
        if (connection == null || connection.isClosed()) {
            connection = DriverManager.getConnection(config.jdbcUrl(), config.jdbcUser(), config.jdbcPassword());
            connection.setAutoCommit(false);
        }
        return connection;
    }

    private String statsJson() {
        Map<String, Long> stats = new LinkedHashMap<String, Long>();
        for (Map.Entry<String, AtomicLong> entry : perTable.entrySet()) {
            stats.put(entry.getKey(), entry.getValue().get());
        }
        return Json.write(stats);
    }

    private void sleep(long millis) {
        try {
            TimeUnit.MILLISECONDS.sleep(millis);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            running = false;
        }
    }

    private String truncate(String text) {
        if (text == null) {
            return "unknown";
        }
        return text.length() > 900 ? text.substring(0, 900) : text;
    }

    public long readRows() {
        return readRows.get();
    }

    public long indexedDocs() {
        return indexedDocs.get();
    }

    public long failedRows() {
        return failedRows.get();
    }

    @Override
    public void close() throws Exception {
        if (connection != null && !connection.isClosed()) {
            connection.rollback();
            connection.close();
        }
    }

    /** outbox 行。 */
    private static final class Row {
        private long id;
        private String eventId;
        private String tableName;
        private String pk;
        private String op;
        private Instant eventTime;
        private String payload;
        private long version;
        private int retryCount;
        private String error;
    }

    /** 便于日志定位：把表名归一成小写短名。 */
    static String shortName(String tableName) {
        if (tableName == null) {
            return "";
        }
        String name = tableName.toLowerCase(Locale.ROOT);
        int dot = name.lastIndexOf('.');
        return dot >= 0 ? name.substring(dot + 1) : name;
    }
}
