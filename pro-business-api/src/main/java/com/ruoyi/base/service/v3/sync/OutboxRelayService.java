package com.ruoyi.base.service.v3.sync;

import com.alibaba.fastjson2.JSON;
import com.ruoyi.base.service.v3.config.TrafficV3Properties;
import com.ruoyi.base.service.v3.es.TrafficDocumentBuilder;
import com.ruoyi.base.service.v3.model.TrafficTable;
import lombok.extern.slf4j.Slf4j;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;

import javax.sql.DataSource;
import java.sql.Timestamp;
import java.util.List;
import java.util.Map;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import com.ruoyi.base.scheduler.LeaderOnly;
import com.ruoyi.base.scheduler.SchedulerUnit;

/**
 * Outbox Relay：轮询 {@code search_sync_outbox}，发送到 Kafka {@code search-sync}。
 *
 * <p>设计 §5.6.2：业务事实行与 outbox 行同事务写入；relay 只读 outbox，
 * 不反向写业务表，也不在业务代码中双写 ES。若 payload 为空，消费者按 pk 回查。</p>
 *
 * <p>默认关闭（{@code traffic.sync.enabled=false}），避免本地误连 Kafka。</p>
 */
@Slf4j
@Service
public class OutboxRelayService {

    private final JdbcTemplate jdbc;
    private final KafkaTemplate<String, Object> kafkaTemplate;
    private final TrafficV3Properties properties;
    private final TrafficDocumentLoader documentLoader;
    private final TrafficDocumentBuilder documentBuilder;
    private final AtomicBoolean running = new AtomicBoolean(false);

    public OutboxRelayService(DataSource dataSource,
                              KafkaTemplate<String, Object> kafkaTemplate,
                              TrafficV3Properties properties,
                              TrafficDocumentLoader documentLoader,
                              TrafficDocumentBuilder documentBuilder) {
        this.jdbc = new JdbcTemplate(dataSource);
        this.jdbc.setQueryTimeout(10);
        this.kafkaTemplate = kafkaTemplate;
        this.properties = properties;
        this.documentLoader = documentLoader;
        this.documentBuilder = documentBuilder;
    }

    @LeaderOnly(SchedulerUnit.SCHEDULER)
    @Scheduled(fixedDelayString = "${traffic.sync.poll-interval-ms:5000}")
    public void relay() {
        if (!properties.getSync().isEnabled()) {
            return;
        }
        if (!running.compareAndSet(false, true)) {
            return;
        }
        try {
            List<Map<String, Object>> rows = jdbc.queryForList(
                    "SELECT o.id, o.event_id::text AS event_id, "
                            + "(SELECT cm.raw_value FROM jl_data01.opt2_code_map cm WHERE cm.domain='outbox_table' AND cm.code=o.table_name LIMIT 1) AS table_name, "
                            + "o.pk, (SELECT cm.raw_value FROM jl_data01.opt2_code_map cm WHERE cm.domain='outbox_op' AND cm.code=o.op LIMIT 1) AS op, "
                            + "o.event_time, o.payload, o.schema_version "
                            + "FROM jl_data01.search_sync_outbox o "
                            + "WHERE o.status = (SELECT cm.code FROM jl_data01.opt2_code_map cm WHERE cm.domain='outbox_status' AND cm.raw_value='PENDING' LIMIT 1) "
                            + "ORDER BY o.id LIMIT ?",
                    properties.getSync().getBatchSize());
            for (Map<String, Object> row : rows) {
                handle(row);
            }
        } catch (Exception e) {
            log.warn("[V3 Outbox] 轮询失败（表可能未创建，请执行 004_sync_tables.sql）: {}", e.getMessage());
        } finally {
            running.set(false);
        }
    }

    private void handle(Map<String, Object> row) {
        long id = ((Number) row.get("id")).longValue();
        // outbox.table_name 存的是物理表名（opt2_code_map 原值，如 zdata_trail_fitting），
        // 而同步消费者（Flink SearchSyncJob / EventParseFunction）按逻辑表名（trail/snapshot/fee）
        // 校验并路由索引；不做这一步映射会被判 invalid_event 进 DLQ（P1-7 端到端实测发现）。
        String tableName = logicalTableName(String.valueOf(row.get("table_name")));
        String pk = String.valueOf(row.get("pk"));
        String op = row.get("op") == null ? "I" : String.valueOf(row.get("op"));
        Timestamp eventTime = (Timestamp) row.get("event_time");
        long millis = eventTime == null ? System.currentTimeMillis() : eventTime.getTime();

        SearchSyncEvent event = new SearchSyncEvent();
        event.setEventId(String.valueOf(row.get("event_id")));
        event.setSource("outbox");
        event.setTable(tableName);
        // 契约 v2（与 Flink ChangeEvent 同一 schema）：op 码 I/U/D 归一成 INSERT/UPDATE/DELETE，
        // pk→primaryKey，event_time→eventTimeMillis，自增 id→sourceSeq（ES external_gte 版本）。
        event.setOperation(SearchSyncEvent.toOperation(op));
        event.setPrimaryKey(pk);
        event.setEventTimeMillis(millis);
        event.setSourceSeq(id);
        event.setCommitTime(new java.sql.Timestamp(millis).toInstant().toString());
        event.setSchemaVersion(2);

        String payload = row.get("payload") == null ? null : String.valueOf(row.get("payload"));
        if (payload != null && !payload.trim().isEmpty()) {
            try {
                event.setPayload(JSON.parseObject(payload, Map.class));
            } catch (Exception e) {
                log.warn("[V3 Outbox] payload 不是 JSON，改为按主键回查: id={}", id);
            }
        }
        boolean delete = "D".equalsIgnoreCase(op);
        if (event.getPayload() == null && !delete) {
            TrafficTable table = TrafficTable.fromSourceTableOrParam(tableName);
            Map<String, Object> source = documentLoader.loadByPk(table, pk, millis);
            // 回查拿到的是原始行（轨迹还带 trailpoints 数组）：必须过一遍文档白名单，
            // 否则 payload 里的 trailpoints 会被 ES 的 dynamic:strict 拒收（P1-7 实测
            // strict_dynamic_mapping_exception），而且数组会撑大 Kafka 报文。
            // 中继统一构建成 v4 紧凑文档后，Flink SearchSyncJob 与 API 消费者写的是同一份 JSON。
            event.setPayload(source == null ? null : documentBuilder.build(table, source));
        }
        // P1-6：删除事件即使 payload 为空也要发 tombstone，由消费者按 _id 删除；
        // 不能因为“回查无数据”把删除事件标 FAILED 卡在 outbox 里。
        if (event.getPayload() == null && !delete) {
            markFailed(id, "payload 为空且回查无数据");
            return;
        }

        try {
            kafkaTemplate.send(properties.getSync().getTopic(), event.getEventId(), event)
                    .get(10, TimeUnit.SECONDS);
            jdbc.update("UPDATE jl_data01.search_sync_outbox "
                    + "SET status=(SELECT cm.code FROM jl_data01.opt2_code_map cm WHERE cm.domain='outbox_status' AND cm.raw_value='SENT' LIMIT 1), sent_at=now(), retry_count=0, last_error=NULL WHERE id=?", id);
        } catch (Exception e) {
            int retry = incrementRetry(id, e.getMessage());
            if (retry >= properties.getSync().getMaxRetry()) {
                markFailed(id, e.getMessage());
            }
            log.warn("[V3 Outbox] 发送失败 id={}, retry={}: {}", id, retry, e.getMessage());
        }
    }

    /** 物理表名 → 同步消费者使用的逻辑表名；未登记的保持原值（由消费者判 DLQ）。 */
    private static String logicalTableName(String physical) {
        if (physical == null) {
            return "";
        }
        for (TrafficTable table : TrafficTable.values()) {
            String source = table.getSourceTable();
            int dot = source == null ? -1 : source.lastIndexOf('.');
            String simple = dot >= 0 ? source.substring(dot + 1) : source;
            // outbox 码表 raw_value 只存裸表名（zdata_trail_fitting），TrafficTable.sourceTable
            // 带 schema 前缀（jl_data01.zdata_trail_fitting），必须按裸名比较，否则映射不中。
            if (physical.equals(simple)
                    || physical.equals(table.getParamName())
                    || physical.endsWith("." + simple)) {
                return table.getParamName();
            }
        }
        return physical;
    }

    private int incrementRetry(long id, String error) {
        try {
            jdbc.update("UPDATE jl_data01.search_sync_outbox "
                            + "SET retry_count = retry_count + 1, last_error = ? WHERE id = ?",
                    truncate(error), id);
            Integer retry = jdbc.queryForObject(
                    "SELECT retry_count FROM jl_data01.search_sync_outbox WHERE id = ?",
                    Integer.class, id);
            return retry == null ? 1 : retry;
        } catch (Exception e) {
            log.debug("[V3 Outbox] 更新重试次数失败: {}", e.getMessage());
            return 1;
        }
    }

    private void markFailed(long id, String error) {
        try {
            jdbc.update("UPDATE jl_data01.search_sync_outbox "
                    + "SET status=(SELECT cm.code FROM jl_data01.opt2_code_map cm WHERE cm.domain='outbox_status' AND cm.raw_value='FAILED' LIMIT 1), last_error=? WHERE id=?", truncate(error), id);
            jdbc.update("INSERT INTO jl_data01.search_sync_dlq "
                            + "(event_id, table_name, pk, op, event_time, payload, error_message, retry_count) "
                            + "SELECT o.event_id::text, "
                            + "(SELECT cm.raw_value FROM jl_data01.opt2_code_map cm WHERE cm.domain='outbox_table' AND cm.code=o.table_name LIMIT 1), "
                            + "o.pk, (SELECT cm.raw_value FROM jl_data01.opt2_code_map cm WHERE cm.domain='outbox_op' AND cm.code=o.op LIMIT 1), "
                            + "o.event_time, o.payload, ?, o.retry_count "
                            + "FROM jl_data01.search_sync_outbox o WHERE o.id = ?",
                    truncate(error), id);
        } catch (Exception e) {
            log.debug("[V3 Outbox] 标记失败状态/落 DLQ 异常: {}", e.getMessage());
        }
    }

    private String truncate(String value) {
        String s = value == null ? "unknown" : value;
        return s.length() > 500 ? s.substring(0, 500) : s;
    }
}
