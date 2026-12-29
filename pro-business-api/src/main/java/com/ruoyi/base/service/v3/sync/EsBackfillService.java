package com.ruoyi.base.service.v3.sync;

import com.ruoyi.base.service.v3.config.TrafficV3Properties;
import com.ruoyi.base.service.v3.es.TrafficDocumentBuilder;
import com.ruoyi.base.service.v3.model.TrafficTable;
import com.ruoyi.base.service.v3.query.TrafficTimeUtils;
import lombok.extern.slf4j.Slf4j;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.core.RowMapper;
import org.springframework.stereotype.Service;

import jakarta.annotation.PreDestroy;
import javax.sql.DataSource;
import java.sql.ResultSetMetaData;
import java.sql.Timestamp;
import java.util.ArrayList;
import java.util.Date;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

/**
 * GaussDB -> ES 受控回灌（索引重建/对账补偿/13 个月初始化）。
 *
 * <p>不是应用双写：回灌只从 SoR 读取，按 (time, pk) keyset 分页 + bulk 幂等写入；
 * 与在线写入隔离，避免全表快照锁库（设计 §5.6.2）。</p>
 */
@Slf4j
@Service
public class EsBackfillService {

    private final JdbcTemplate jdbc;
    private final TrafficDocumentBuilder documentBuilder;
    private final EsBulkIndexer bulkIndexer;
    private final TrafficV3Properties properties;

    private final ExecutorService executor;
    private final Map<String, BackfillTask> tasks = new ConcurrentHashMap<>();

    public EsBackfillService(DataSource dataSource,
                             TrafficDocumentBuilder documentBuilder,
                             EsBulkIndexer bulkIndexer,
                             TrafficV3Properties properties) {
        this.jdbc = new JdbcTemplate(dataSource);
        this.jdbc.setQueryTimeout(60);
        this.documentBuilder = documentBuilder;
        this.bulkIndexer = bulkIndexer;
        this.properties = properties;
        AtomicInteger seq = new AtomicInteger();
        this.executor = Executors.newFixedThreadPool(2, r -> {
            Thread t = new Thread(r, "v3-backfill-" + seq.incrementAndGet());
            t.setDaemon(true);
            return t;
        });
    }

    /**
     * 提交回灌任务（异步，最多 2 并发）。
     */
    public BackfillTask submit(TrafficTable table, long startMillis, long endMillis) {
        // 回灌是离线运维操作，窗口可比在线查询（365 天）略大；
        // es-init.ps1 默认回灌「13 个月历史 + 1 个月预建」，约 14 个月。
        int maxDays = Math.max(properties.getQuery().getMaxDays(),
                properties.getSync().getBackfillMaxDays());
        long maxMillis = TimeUnit.DAYS.toMillis(maxDays);
        if (endMillis <= startMillis) {
            throw new IllegalArgumentException("回灌时间范围非法：结束时间必须晚于开始时间");
        }
        if (endMillis - startMillis > maxMillis) {
            throw new IllegalArgumentException("回灌时间范围不能超过 " + maxDays + " 天");
        }
        BackfillTask task = new BackfillTask();
        task.setTaskId(UUID.randomUUID().toString().replace("-", ""));
        task.setTable(table);
        task.setStartMillis(startMillis);
        task.setEndMillis(endMillis);
        tasks.put(task.getTaskId(), task);
        executor.submit(() -> run(task));
        log.info("[V3回灌] 任务已提交: id={}, table={}, {} ~ {}",
                task.getTaskId(), table, new Date(startMillis), new Date(endMillis));
        return task;
    }

    public BackfillTask get(String taskId) {
        return tasks.get(taskId);
    }

    private void run(BackfillTask task) {
        try {
            TrafficTable table = task.getTable();
            long start = task.getStartMillis();
            long end = task.getEndMillis();
            long cursorTime = start - 1000L;
            String cursorPk = "";
            int batch = Math.max(100, properties.getSync().getBulkSize());

            while (!Thread.currentThread().isInterrupted() && task.getStatus().equals("RUNNING")) {
                List<Map<String, Object>> rows = queryChunk(
                        table, start, end, cursorTime, cursorPk, batch);
                if (rows.isEmpty()) {
                    break;
                }

                List<EsBulkIndexer.IndexDoc> docs = new ArrayList<>(rows.size());
                for (Map<String, Object> row : rows) {
                    String id = documentBuilder.docId(table, row);
                    if (id == null || id.isEmpty()) {
                        continue;
                    }
                    long eventTime = eventTime(table, row);
                    Map<String, Object> doc = documentBuilder.build(table, row);
                    docs.add(new EsBulkIndexer.IndexDoc(table, id, doc, eventTime));
                }
                int indexed = bulkIndexer.bulkIndex(docs);
                if (indexed != docs.size()) {
                    // 游标只能在本批全部写入后推进，否则失败批次会被永久跳过
                    throw new IllegalStateException("回灌批次未全部写入 ES: " + indexed + "/" + docs.size());
                }
                task.setRowsIndexed(task.getRowsIndexed() + indexed);

                Map<String, Object> last = rows.get(rows.size() - 1);
                cursorTime = eventTime(table, last);
                Object pk = last.get(table.getPkField());
                cursorPk = pk == null ? "" : String.valueOf(pk);
                task.setLastEventTime(new Date(cursorTime));

                if (rows.size() < batch) {
                    break;
                }
                log.info("[V3回灌] {} 进度: rows={}, cursor={}/{}",
                        task.getTaskId(), task.getRowsIndexed(), cursorTime, cursorPk);
            }
            task.setStatus("DONE");
            task.setFinishedAt(new Date());
            log.info("[V3回灌] 完成: id={}, rows={}", task.getTaskId(), task.getRowsIndexed());
        } catch (Exception e) {
            task.setStatus("FAILED");
            task.setError(e.getMessage());
            task.setFinishedAt(new Date());
            log.error("[V3回灌] 失败: id={}", task.getTaskId(), e);
        }
    }

    private List<Map<String, Object>> queryChunk(TrafficTable table, long start, long end,
                                                 long cursorTime, String cursorPk, int limit) {
        String time = table.getTimeField();
        String pk = table.getPkField();
        String sql;
        Object[] args;
        switch (table) {
            case SNAPSHOT:
                sql = TrafficDocumentLoader.SNAPSHOT_SELECT + TrafficDocumentLoader.SNAPSHOT_FROM
                        + "WHERE t." + time + " >= ? AND t." + time + " < ? "
                        + "AND (t." + time + " > ? OR (t." + time + " = ? AND t." + pk
                        + " > CAST(COALESCE(NULLIF(?, ''), '0') AS bigint))) "
                        + "ORDER BY t." + time + ", t." + pk + " LIMIT ?";
                args = new Object[]{
                        TrafficTimeUtils.toDbTimestamp(start), TrafficTimeUtils.toDbTimestamp(end),
                        TrafficTimeUtils.toDbTimestamp(cursorTime),
                        TrafficTimeUtils.toDbTimestamp(cursorTime),
                        cursorPk == null ? "" : cursorPk, limit
                };
                break;
            case FEE:
                sql = TrafficDocumentLoader.FEE_SELECT + TrafficDocumentLoader.FEE_FROM
                        + "WHERE t." + time + " >= ? AND t." + time + " < ? "
                        + "AND (t." + time + " > ? OR (t." + time + " = ? AND t." + pk
                        + " > CAST(COALESCE(NULLIF(?, ''), '0') AS bigint))) "
                        + "ORDER BY t." + time + ", t." + pk + " LIMIT ?";
                args = new Object[]{
                        TrafficTimeUtils.toDbTimestamp(start), TrafficTimeUtils.toDbTimestamp(end),
                        TrafficTimeUtils.toDbTimestamp(cursorTime),
                        TrafficTimeUtils.toDbTimestamp(cursorTime),
                        cursorPk == null ? "" : cursorPk, limit
                };
                break;
            case TRAIL:
                sql = TrafficDocumentLoader.TRAIL_SELECT + TrafficDocumentLoader.TRAIL_FROM
                        + "WHERE t." + time + " >= ? AND t." + time + " < ? "
                        + "AND (t." + time + " > ? OR (t." + time + " = ? AND t." + pk
                        + " > CASE WHEN ? = '' THEN '00000000-0000-0000-0000-000000000000'::uuid ELSE ?::uuid END)) "
                        + "ORDER BY t." + time + ", t." + pk + " LIMIT ?";
                String hex = cursorPk == null ? "" : cursorPk.replace("-", "");
                if (!hex.isEmpty() && !hex.matches("[0-9a-fA-F]{32}")) {
                    hex = "";
                }
                hex = hex.toLowerCase();
                args = new Object[]{
                        TrafficTimeUtils.toDbTimestamp(start), TrafficTimeUtils.toDbTimestamp(end),
                        TrafficTimeUtils.toDbTimestamp(cursorTime),
                        TrafficTimeUtils.toDbTimestamp(cursorTime),
                        hex, hex, limit
                };
                break;
            default:
                return new ArrayList<>();
        }
        RowMapper<Map<String, Object>> mapper = (rs, rowNum) -> {
            Map<String, Object> row = new LinkedHashMap<>();
            ResultSetMetaData meta = rs.getMetaData();
            for (int i = 1; i <= meta.getColumnCount(); i++) {
                String label = meta.getColumnLabel(i);
                row.put(label, rs.getObject(i));
            }
            return row;
        };
        return jdbc.query(sql, args, mapper);
    }

    private long eventTime(TrafficTable table, Map<String, Object> row) {
        Object value = row.get(table.getTimeField());
        if (value instanceof Date) {
            return ((Date) value).getTime();
        }
        if (value instanceof Number) {
            return ((Number) value).longValue();
        }
        if (value instanceof CharSequence) {
            Long millis = TrafficTimeUtils.parseDbTimestamp(value.toString());
            return millis == null ? System.currentTimeMillis() : millis;
        }
        return System.currentTimeMillis();
    }

    @PreDestroy
    public void shutdown() {
        executor.shutdownNow();
    }
}
