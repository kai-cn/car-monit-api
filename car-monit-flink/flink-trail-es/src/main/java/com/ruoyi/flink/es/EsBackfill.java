/*
 * @description ES 全量回灌。三种场景必须用到它：1) 首次建索引；2) 索引模板变更后重建；
 *              3) 对账发现漂移后的定向补写。回灌按「业务时间 + 主键」游标分页，不依赖 OFFSET，
 *              避免深分页在 8 亿级分区表上退化为全表扫描。
 * @author claude-sonnet-4.5
 * @date 2026-12-03
 */
package com.ruoyi.flink.es;

import com.ruoyi.flink.common.es.SearchDocBuilder;
import com.ruoyi.flink.common.time.TimeSupport;
import com.ruoyi.flink.common.util.Json;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Instant;
import java.time.LocalDate;
import java.time.YearMonth;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 从 GaussDB 回灌 ES。
 *
 * <p>游标为 {@code (business_time, pk)} 复合键：同一天内主键单调推进，
 * 跨天时业务时间推进，因此不需要 OFFSET，也不会因为并发写入漏行（漏掉的行由增量 outbox 补上）。</p>
 */
public class EsBackfill {

    private static final Logger LOG = LoggerFactory.getLogger(EsBackfill.class);
    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");

    private final EsConfig config;
    private final EsHttpClient client;
    private final EsIndexAdmin admin;
    private final SearchDocBuilder docBuilder = new SearchDocBuilder();

    public EsBackfill(EsConfig config, EsHttpClient client, EsIndexAdmin admin) {
        this.config = config;
        this.client = client;
        this.admin = admin;
    }

    /**
     * 执行回灌。
     *
     * @return 已写入文档数
     */
    public long run() throws Exception {
        String family = config.get("backfill.table", SearchDocBuilder.TABLE_SNAPSHOT);
        TableMeta meta = TableMeta.of(family);
        Instant from = parseBound(config.get("backfill.from"), LocalDate.now(ZONE).minusDays(
                config.getLong("backfill.days")).atStartOfDay(ZONE).toInstant());
        Instant to = parseBound(config.get("backfill.to"), LocalDate.now(ZONE).plusDays(1).atStartOfDay(ZONE).toInstant());
        long limit = config.getLong("backfill.limit");
        int batch = config.getInt("backfill.batch.size");

        // 预建区间内所有月索引：跨月回灌时若索引不存在，bulk 会整批失败
        admin.ensureRange(family, YearMonth.from(from.atZone(ZONE)), YearMonth.from(to.minusSeconds(1).atZone(ZONE)));

        long written = 0;
        Instant cursorTime = from;
        String cursorPk = "";
        Class.forName("org.postgresql.Driver");
        try (Connection conn = DriverManager.getConnection(config.jdbcUrl(), config.jdbcUser(), config.jdbcPassword())) {
            conn.setAutoCommit(false);
            while (true) {
                if (limit > 0 && written >= limit) {
                    break;
                }
                int size = limit > 0 ? (int) Math.min(batch, limit - written) : batch;
                List<Map<String, Object>> rows = fetchBatch(conn, meta, from, to, cursorTime, cursorPk, size);
                if (rows.isEmpty()) {
                    break;
                }
                List<EsHttpClient.BulkItem> items = new ArrayList<EsHttpClient.BulkItem>(rows.size());
                Map<String, List<Map<String, Object>>> byIndex = new LinkedHashMap<String, List<Map<String, Object>>>();
                for (Map<String, Object> row : rows) {
                    Map<String, Object> doc = docBuilder.build(meta.physicalTable, row);
                    if (doc == null) {
                        continue;
                    }
                    Object bizTime = doc.get("biz_time");
                    Instant instant = bizTime == null ? cursorTime : TimeSupport.parse(String.valueOf(bizTime));
                    String index = EsIndexAdmin.monthlyIndex(family, YearMonth.from(instant.atZone(ZONE)));
                    items.add(new EsHttpClient.BulkItem(index, String.valueOf(doc.get("id")), null,
                            Json.write(doc), false));
                }
                if (!items.isEmpty()) {
                    EsHttpClient.BulkResult result = client.bulk(items, config.getInt("es.bulk.max-retries"));
                    written += result.succeeded();
                    if (!result.rejectedIds().isEmpty()) {
                        LOG.warn("回灌存在被拒文档 {} 条，样例: {}", result.rejectedIds().size(),
                                result.errors().isEmpty() ? "" : result.errors().get(0));
                    }
                }
                Map<String, Object> last = rows.get(rows.size() - 1);
                cursorTime = toInstant(last.get(meta.timeColumn));
                cursorPk = String.valueOf(last.get(meta.pkColumn));
                if (written % 100000 < batch) {
                    LOG.info("回灌进度: {} 条, 游标 {} / {}", written, cursorTime, cursorPk);
                }
            }
        }
        // 回灌结束后强制刷新，否则紧接着的计数核对会因 refresh_interval=5s 读到旧值
        client.refresh(EsIndexAdmin.readAlias(family));
        LOG.info("回灌完成: 表 {} 区间 [{}, {}) 写入 {} 条", family, from, to, written);
        return written;
    }

    private List<Map<String, Object>> fetchBatch(Connection conn, TableMeta meta, Instant from, Instant to,
                                                 Instant cursorTime, String cursorPk, int size) throws SQLException {
        String sql = "SELECT * FROM " + config.schema() + "." + meta.physicalTable
                + " WHERE " + meta.timeColumn + " >= ? AND " + meta.timeColumn + " < ?"
                + " AND (" + meta.timeColumn + ", " + meta.pkColumn + ") > (?, ?)"
                + " ORDER BY " + meta.timeColumn + ", " + meta.pkColumn + " LIMIT ?";
        List<Map<String, Object>> rows = new ArrayList<Map<String, Object>>(size);
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setTimestamp(1, Timestamp.from(from));
            ps.setTimestamp(2, Timestamp.from(to));
            ps.setTimestamp(3, Timestamp.from(cursorTime));
            ps.setString(4, cursorPk);
            ps.setInt(5, size);
            ps.setFetchSize(size);
            try (ResultSet rs = ps.executeQuery()) {
                int columns = rs.getMetaData().getColumnCount();
                while (rs.next()) {
                    Map<String, Object> row = new LinkedHashMap<String, Object>(columns);
                    for (int i = 1; i <= columns; i++) {
                        row.put(rs.getMetaData().getColumnLabel(i), rs.getObject(i));
                    }
                    rows.add(row);
                }
            }
        }
        return rows;
    }

    private Instant parseBound(String value, Instant defaultValue) {
        if (value == null || value.trim().isEmpty()) {
            return defaultValue;
        }
        Instant parsed = TimeSupport.parse(value);
        return parsed == null ? defaultValue : parsed;
    }

    private Instant toInstant(Object value) {
        if (value instanceof Timestamp) {
            return ((Timestamp) value).toInstant();
        }
        if (value instanceof Instant) {
            return (Instant) value;
        }
        Instant parsed = TimeSupport.parse(String.valueOf(value));
        return parsed == null ? Instant.EPOCH : parsed;
    }

    /** 三张表的回灌元数据。 */
    static final class TableMeta {
        final String family;
        final String physicalTable;
        final String timeColumn;
        final String pkColumn;

        private TableMeta(String family, String physicalTable, String timeColumn, String pkColumn) {
            this.family = family;
            this.physicalTable = physicalTable;
            this.timeColumn = timeColumn;
            this.pkColumn = pkColumn;
        }

        static TableMeta of(String family) {
            if (SearchDocBuilder.TABLE_SNAPSHOT.equals(family)) {
                return new TableMeta(family, "ods_rt_szdn_snapshot_flow_addcode", "snapshottime", "big_id");
            }
            if (SearchDocBuilder.TABLE_FEE.equals(family)) {
                return new TableMeta(family, "ods_lwzxsfsj_fee_records_01", "transtime", "big_id");
            }
            if (SearchDocBuilder.TABLE_TRAIL.equals(family)) {
                return new TableMeta(family, "zdata_trail_fitting", "extime", "cid");
            }
            throw new IllegalArgumentException("未知索引族: " + family);
        }
    }
}
