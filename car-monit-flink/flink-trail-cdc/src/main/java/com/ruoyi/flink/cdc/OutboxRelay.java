/*
 * @description Outbox Relay（v2）：轮询 search_sync_outbox_v2，发 Kafka，成功后置 SENT。
 *              与 legacy 的 OutboxRelayService 物理隔离（不同表），避免两个 relay 抢单。
 *              至少一次：先 send().get() 成功，再更新状态；崩溃重放由版本幂等吸收。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.cdc;

import com.ruoyi.flink.common.cdc.ChangeEvent;
import com.ruoyi.flink.common.cdc.ChangeEventBuilder;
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
    private volatile boolean running = true;

    public OutboxRelay(String jdbcUrl, String user, String password, String schema, int batch,
                       EventPublisher publisher) throws Exception {
        this.connection = DriverManager.getConnection(jdbcUrl, user, password);
        this.connection.setAutoCommit(false);
        this.schema = schema;
        this.batch = batch;
        this.publisher = publisher;
    }

    public void run() throws Exception {
        LOG.info("Outbox relay(v2) 已启动，batch={}", batch);
        while (running) {
            int n = pollOnce();
            if (n == 0) {
                Thread.sleep(200);
            }
        }
    }

    @SuppressWarnings("unchecked")
    private int pollOnce() throws Exception {
        String sql = "SELECT id,event_id,table_name,pk,op,event_time,payload FROM " + schema
                + ".search_sync_outbox_v2 WHERE status='PENDING' ORDER BY id LIMIT ? FOR UPDATE SKIP LOCKED";
        List<Object[]> rows = new ArrayList<Object[]>();
        try (PreparedStatement ps = connection.prepareStatement(sql)) {
            ps.setInt(1, batch);
            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) {
                    rows.add(new Object[]{rs.getLong(1), rs.getString(2), rs.getString(3), rs.getString(4),
                            rs.getString(5), rs.getTimestamp(6), rs.getString(7)});
                }
            }
        }
        if (rows.isEmpty()) {
            connection.commit();
            return 0;
        }
        int sent = 0;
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
            long commitMs = eventTime == null ? System.currentTimeMillis() : eventTime.getTime();
            ChangeEvent event = ChangeEventBuilder.build(spec, doc, op, id, commitMs, "outbox",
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
                event.setSourceSeq(id);
                if (!"DELETE".equals(op)) {
                    markFailed(id, "payload cannot be projected");
                    continue;
                }
            }
            try {
                publisher.publish(event);
                markSent(id);
                sent++;
            } catch (Exception e) {
                connection.rollback();
                LOG.error("发送失败 id={}: {}", id, e.getMessage());
                throw e;
            }
        }
        connection.commit();
        if (sent > 0) {
            LOG.info("Outbox relay 发送 {} 条", sent);
        }
        return sent;
    }

    private void markSent(long id) throws Exception {
        try (PreparedStatement ps = connection.prepareStatement("UPDATE " + schema
                + ".search_sync_outbox_v2 SET status='SENT', sent_at=now() WHERE id=?")) {
            ps.setLong(1, id);
            ps.executeUpdate();
        }
    }

    private void markFailed(long id, String error) throws Exception {
        try (PreparedStatement ps = connection.prepareStatement("UPDATE " + schema
                + ".search_sync_outbox_v2 SET status='FAILED', retry_count=retry_count+1, last_error=? WHERE id=?")) {
            ps.setString(1, error.length() > 480 ? error.substring(0, 480) : error);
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
        try {
            connection.close();
        } catch (Exception ignored) {
            // ignore
        }
    }
}
