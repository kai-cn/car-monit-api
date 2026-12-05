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
    }

    public void run() throws Exception {
        LOG.info("Outbox relay(v2) 已启动，batch={}", batch);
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
        LOG.info("Outbox relay(v2) 已停止");
    }

    @SuppressWarnings("unchecked")
    private int pollOnce() throws Exception {
        // version 一起读出来：版本号在**写入侧**由 DEFAULT nextval(version_seq) 分配，
        // relay 只透传、绝不自取。为什么必须这样——
        // ① 若在 relay 取号：FOR UPDATE SKIP LOCKED 把一批行切给多个实例后，取号顺序
        //    与提交顺序无关，同一 pk 的 id=6 可能拿到比 id=5 更小的版本，旧内容覆盖新内容；
        // ② 若用 epoch*10^12+id：outbox 表被 TRUNCATE/DROP 重建后 id 从 1 重来，
        //    版本原地重复，ES 全 409 且被并进 dedup_drop，零告警；
        // ③ 写入侧分配则天然与事务提交同序，且序列不随表重建重置。
        String sql = "SELECT id,event_id,table_name,pk,op,event_time,payload,\"version\" FROM " + schema
                + ".search_sync_outbox_v2 WHERE status='PENDING' ORDER BY id LIMIT ? FOR UPDATE SKIP LOCKED";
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
