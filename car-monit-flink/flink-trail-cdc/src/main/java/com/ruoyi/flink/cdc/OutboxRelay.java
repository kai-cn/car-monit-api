/*
 * @description Outbox Relay（opt2）：轮询 opt2 search_sync_outbox（smallint 码表），发 Kafka，成功后置 SENT。
 *              table_name/op/status 经 opt2_code_map 反查/映射；幂等键为确定性 UUID event_id，id 作版本序。
 *              至少一次：先 send().get() 成功，再更新状态；崩溃重放由版本幂等吸收。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.cdc;

import com.ruoyi.flink.common.cdc.ChangeEvent;
import com.ruoyi.flink.common.cdc.ChangeEventBuilder;
import com.ruoyi.flink.common.search.SearchDocumentMapper;
import com.ruoyi.flink.common.search.SearchTables;
import com.ruoyi.flink.common.search.TableSpec;
import com.ruoyi.flink.common.util.Json;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.Timestamp;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * v2 Outbox 转发器。
 */
public final class OutboxRelay implements AutoCloseable {

    private static final Logger LOG = LoggerFactory.getLogger(OutboxRelay.class);

    private final Connection connection;
    private final String schema;
    private final int batch;
    private final EventPublisher publisher;
    /** 预解析并字面量内联状态码：避免 InitPlan 导致 WHERE status=0 部分索引失效（实测每次扫描 54 万行）。 */
    private final int pendingStatus;
    private final int sentStatus;
    private final int failedStatus;
    private volatile boolean running = true;
    /**
     * 是否正在一次 poll 之内。close() 要等它落回 false 再关连接：
     * 否则连接在 pollOnce 中间被关掉，commit() 抛 "This connection has been closed"，
     * 线程里的 catch 会 System.exit(2)，一次正常停机就变成了异常退出码。
     */
    private volatile boolean inPoll = false;

    public OutboxRelay(String jdbcUrl, String user, String password, String schema, int batch,
                       EventPublisher publisher) throws Exception {
        this.connection = DriverManager.getConnection(jdbcUrl, user, password);
        this.connection.setAutoCommit(false);
        this.schema = schema;
        this.batch = batch;
        this.publisher = publisher;
        this.pendingStatus = loadStatusCode("PENDING", 0);
        this.sentStatus = loadStatusCode("SENT", 1);
        this.failedStatus = loadStatusCode("FAILED", 2);
    }

    private int loadStatusCode(String rawValue, int fallback) {
        String sql = "SELECT code FROM " + schema + ".opt2_code_map WHERE domain='outbox_status' AND raw_value=? LIMIT 1";
        try (PreparedStatement ps = connection.prepareStatement(sql)) {
            ps.setString(1, rawValue);
            try (ResultSet rs = ps.executeQuery()) {
                if (rs.next()) {
                    return rs.getInt(1);
                }
            }
        } catch (Exception e) {
            LOG.warn("查询 outbox_status({}) 失败，使用默认码 {}: {}", rawValue, fallback, e.getMessage());
        }
        return fallback;
    }

    public void run() throws Exception {
        LOG.info("Outbox relay(opt2) 已启动，batch={}", batch);
        while (running) {
            int n;
            inPoll = true;
            try {
                n = pollOnce();
            } catch (Exception e) {
                // 停机导致的失败不是故障：close() 已经置 running=false，安静退出即可
                if (!running) {
                    break;
                }
                throw e;
            } finally {
                inPoll = false;
            }
            if (n == 0) {
                Thread.sleep(200);
            }
        }
        LOG.info("Outbox relay(opt2) 已停止");
    }

    @SuppressWarnings("unchecked")
    private int pollOnce() throws Exception {
        // opt2 search_sync_outbox：table_name/op/status 为 smallint 码，经 opt2_code_map 反查原始值；
        // id 为写入侧分配的雪花 ID（单调且唯一），直接作为 external version 与 sourceSeq。
        String sql = "SELECT o.id, o.event_id::text, tm.raw_value, o.pk, om.raw_value, o.event_time, o.payload, o.id"
                + " FROM " + schema + ".search_sync_outbox o"
                + " JOIN " + schema + ".opt2_code_map tm ON tm.domain='outbox_table' AND tm.code=o.table_name"
                + " LEFT JOIN " + schema + ".opt2_code_map om ON om.domain='outbox_op' AND om.code=o.op"
                + " WHERE o.status = " + pendingStatus
                + " ORDER BY o.id LIMIT ? FOR UPDATE OF o SKIP LOCKED";
        List<Object[]> rows = new ArrayList<Object[]>();
        try (PreparedStatement ps = connection.prepareStatement(sql)) {
            ps.setInt(1, batch);
            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) {
                    rows.add(new Object[]{rs.getLong(1), rs.getString(2), rs.getString(3), rs.getString(4),
                            rs.getString(5), rs.getTimestamp(6), rs.getString(7), rs.getLong(8)});
                }
            }
        }
        if (rows.isEmpty()) {
            connection.commit();
            return 0;
        }
        int sent = 0;
        List<Long> sentIds = new ArrayList<Long>();
        for (Object[] row : rows) {
            long id = (Long) row[0];
            String tableName = (String) row[2];
            String pk = (String) row[3];
            String op = mapOp((String) row[4]);
            Timestamp eventTime = (Timestamp) row[5];
            String payload = (String) row[6];

            TableSpec spec = SearchTables.byPhysical(tableName);
            if (spec == null) {
                markFailed(id, "unknown table: " + tableName);
                continue;
            }
            Map<String, Object> doc = payload == null ? null : Json.mapper().readValue(payload, Map.class);
            // 版本号来自写入侧（列 DEFAULT 已分配），这里只读不改，见方法开头的 SELECT 注释
            long version = (Long) row[7];
            // 必须按业务时区解释：event_time 是 timestamp without time zone，Timestamp.getTime()
            // 走 JVM 默认时区，relay 跑在 UTC 容器里会整体偏 8 小时（与 R5 同一类缺陷）。
            Long parsed = SearchDocumentMapper.toEpochMillis(eventTime);
            long commitMs = parsed == null ? System.currentTimeMillis() : parsed.longValue();
            ChangeEvent event = ChangeEventBuilder.build(spec, doc, op, version, commitMs, "outbox",
                    "outbox:" + row[1]);
            if (event == null) {
                event = new ChangeEvent();
                event.setEventId("outbox:" + row[1]);
                event.setSource("outbox");
                event.setTable(spec.logicalName());
                event.setOperation(op);
                event.setPrimaryKey(pk);
                event.setEventTimeMillis(commitMs);
                event.setEventTime(java.time.Instant.ofEpochMilli(commitMs).toString());
                event.setCommitTime(java.time.Instant.ofEpochMilli(commitMs).toString());
                event.setSourceSeq(version);
                if (!"DELETE".equals(op)) {
                    markFailed(id, "payload cannot be projected");
                    continue;
                }
            }
            try {
                publisher.publish(event);
                sentIds.add(id);
                sent++;
            } catch (Exception e) {
                connection.rollback();
                LOG.error("发送失败 id={}: {}", id, e.getMessage());
                throw e;
            }
        }
        markSentBatch(sentIds);
        try {
            // 所有 SENT 标记与 Kafka 发送在同一事务边界对齐：确认 producer 本批全部 ACK 后再提交 PG 事务
            publisher.flush();
        } catch (Exception e) {
            connection.rollback();
            LOG.error("Outbox Kafka 批量刷写失败，回滚 SENT 标记: {}", e.getMessage());
            throw e;
        }
        connection.commit();
        if (sent > 0) {
            LOG.info("Outbox relay 发送 {} 条", sent);
        }
        return sent;
    }

    private void markSentBatch(List<Long> ids) throws Exception {
        for (int from = 0; from < ids.size(); from += 500) {
            int to = Math.min(ids.size(), from + 500);
            StringBuilder sql = new StringBuilder("UPDATE " + schema
                    + ".search_sync_outbox SET status=" + sentStatus
                    + ", sent_at=now(), retry_count=0, last_error=NULL WHERE id IN (");
            for (int i = from; i < to; i++) {
                if (i > from) sql.append(',');
                sql.append('?');
            }
            sql.append(')');
            try (PreparedStatement ps = connection.prepareStatement(sql.toString())) {
                for (int i = from; i < to; i++) {
                    ps.setLong(i - from + 1, ids.get(i));
                }
                ps.executeUpdate();
            }
        }
    }

    private void markFailed(long id, String error) throws Exception {
        try (PreparedStatement ps = connection.prepareStatement("UPDATE " + schema
                + ".search_sync_outbox SET status=" + failedStatus + ","
                + " retry_count=retry_count+1, last_error=? WHERE id=?")) {
            ps.setString(1, error.length() > 180 ? error.substring(0, 180) : error);
            ps.setLong(2, id);
            ps.executeUpdate();
        }
    }

    private static String mapOp(String op) {
        if (op == null) {
            return "UPDATE";
        }
        String v = op.trim().toUpperCase();
        if ("I".equals(v) || "INSERT".equals(v) || "C".equals(v)) {
            return "INSERT";
        }
        if ("D".equals(v) || "DELETE".equals(v)) {
            return "DELETE";
        }
        return "UPDATE";
    }

    @Override
    public void close() {
        running = false;
        // 等当前这批发完再关连接：中途关连接会让 commit 抛异常，进而 System.exit(2)，
        // 正常停机被记成异常退出（容器 restart 策略会因此误重启）。
        long deadline = System.currentTimeMillis() + 5000L;
        while (inPoll && System.currentTimeMillis() < deadline) {
            try {
                Thread.sleep(50L);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
                break;
            }
        }
        try {
            connection.close();
        } catch (Exception ignored) {
            // ignore
        }
    }
}
