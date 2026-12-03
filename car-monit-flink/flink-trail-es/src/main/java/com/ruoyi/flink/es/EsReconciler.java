/*
 * @description GaussDB ↔ ES 对账与定向补写。ES 是派生索引，允许分钟级最终一致，但不允许
 *              「静默长期缺失」：按时间桶比对两侧条数，差异超阈值即落库告警，并可把差异桶内的
 *              主键重新投递到 outbox 由 relay 幂等补写。冲突永远以 GaussDB 为准，ES 不允许反向覆盖。
 * @author claude-sonnet-4.5
 * @date 2026-12-03
 */
package com.ruoyi.flink.es;

import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.es.SearchDocBuilder;
import com.ruoyi.flink.common.time.TimeSupport;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Duration;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.List;

/**
 * 对账器。
 *
 * <p>为什么按桶而不是按天：日增 70 万的三张表按天对账只能发现「少了一整天的量级问题」，
 * 分钟/小时桶才能定位到「某次 ES 抖动、某个分区写失败」。桶大小可配，默认 24 小时（历史回溯），
 * 生产在线对账建议 5~60 分钟。</p>
 */
public class EsReconciler {

    private static final Logger LOG = LoggerFactory.getLogger(EsReconciler.class);
    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");

    private final EsConfig config;
    private final EsHttpClient client;

    public EsReconciler(EsConfig config, EsHttpClient client) {
        this.config = config;
        this.client = client;
    }

    /** 对账结果行。 */
    public static final class BucketResult {
        private final String table;
        private final Instant start;
        private final Instant end;
        private final long dbCount;
        private final long esCount;
        private final boolean ok;

        BucketResult(String table, Instant start, Instant end, long dbCount, long esCount, boolean ok) {
            this.table = table;
            this.start = start;
            this.end = end;
            this.dbCount = dbCount;
            this.esCount = esCount;
            this.ok = ok;
        }

        public String table() {
            return table;
        }

        public Instant start() {
            return start;
        }

        public Instant end() {
            return end;
        }

        public long dbCount() {
            return dbCount;
        }

        public long esCount() {
            return esCount;
        }

        public long diff() {
            return dbCount - esCount;
        }

        public boolean ok() {
            return ok;
        }
    }

    /**
     * 执行对账。
     *
     * @param families 需要核对的索引族；为空表示三张表全查
     */
    public List<BucketResult> run(List<String> families) throws Exception {
        long days = config.getLong("reconcile.days");
        long bucketHours = config.getLong("reconcile.bucket.hours");
        double driftRatio = Double.parseDouble(config.get("reconcile.drift.ratio"));
        boolean repair = config.getBoolean("reconcile.repair");

        Instant end = LocalDate.now(ZONE).plusDays(1).atStartOfDay(ZONE).toInstant();
        Instant start = end.minus(Duration.ofDays(days));
        List<BucketResult> results = new ArrayList<BucketResult>();

        Class.forName("org.postgresql.Driver");
        try (Connection conn = DriverManager.getConnection(config.jdbcUrl(), config.jdbcUser(), config.jdbcPassword())) {
            // 结果落库与补写投递都走显式事务，避免 executeUpdate 后 commit 抛
            // 「Cannot commit when autoCommit is enabled」，也避免半条结果落库
            conn.setAutoCommit(false);
            for (String family : families) {
                EsBackfill.TableMeta meta = EsBackfill.TableMeta.of(family);
                String alias = EsIndexAdmin.readAlias(family);
                for (Instant bucketStart = start; bucketStart.isBefore(end);
                     bucketStart = bucketStart.plus(Duration.ofHours(bucketHours))) {
                    Instant bucketEnd = bucketStart.plus(Duration.ofHours(bucketHours));
                    long dbCount = countDb(conn, meta, bucketStart, bucketEnd);
                    long esCount = countEs(alias, meta, bucketStart, bucketEnd);
                    long diff = dbCount - esCount;
                    double ratio = dbCount == 0 ? (esCount == 0 ? 0d : 1d) : Math.abs((double) diff) / dbCount;
                    boolean ok = ratio <= driftRatio;
                    results.add(new BucketResult(family, bucketStart, bucketEnd, dbCount, esCount, ok));
                    saveResult(conn, family, bucketStart, bucketEnd, dbCount, esCount, diff, ratio, ok);
                    if (!ok) {
                        LOG.warn("对账漂移: 表={} 桶=[{}, {}) DB={} ES={} 差异={} 比例={}",
                                family, bucketStart, bucketEnd, dbCount, esCount, diff, String.format("%.4f", ratio));
                        if (repair) {
                            int requeued = requeue(conn, meta, bucketStart, bucketEnd);
                            LOG.info("已重新投递 {} 条到 outbox 待补写（表 {} 桶 {}）", requeued, family, bucketStart);
                        }
                    }
                }
            }
        }
        return results;
    }

    private long countDb(Connection conn, EsBackfill.TableMeta meta, Instant start, Instant end) throws SQLException {
        String sql = "SELECT count(*) FROM " + config.schema() + "." + meta.physicalTable
                + " WHERE " + meta.timeColumn + " >= ? AND " + meta.timeColumn + " < ?";
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setTimestamp(1, Timestamp.from(start));
            ps.setTimestamp(2, Timestamp.from(end));
            try (java.sql.ResultSet rs = ps.executeQuery()) {
                return rs.next() ? rs.getLong(1) : 0L;
            }
        }
    }

    private long countEs(String alias, EsBackfill.TableMeta meta, Instant start, Instant end) throws Exception {
        String query = "{\"bool\":{\"filter\":[{\"range\":{\"" + meta.timeColumn + "\":{"
                + "\"gte\":\"" + TimeSupport.formatPointTime(start) + "\","
                + "\"lt\":\"" + TimeSupport.formatPointTime(end) + "\"}}}]}}";
        try {
            return client.count(alias, query);
        } catch (java.io.IOException e) {
            // 别名不存在（尚未建索引）按 0 处理，让对账把差异暴露出来，而不是整体失败
            LOG.warn("ES 计数失败（按 0 处理）: {} {}", alias, e.getMessage());
            return 0L;
        }
    }

    private void saveResult(Connection conn, String family, Instant start, Instant end, long dbCount,
                            long esCount, long diff, double ratio, boolean ok) {
        String sql = "INSERT INTO " + config.schema() + ".search_sync_reconcile"
                + " (table_name, bucket_start, bucket_end, gauss_count, es_count, diff, drift_ratio, status)"
                + " VALUES (?,?,?,?,?,?,?,?)";
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setString(1, family);
            ps.setTimestamp(2, Timestamp.from(start));
            ps.setTimestamp(3, Timestamp.from(end));
            ps.setLong(4, dbCount);
            ps.setLong(5, esCount);
            ps.setLong(6, diff);
            ps.setBigDecimal(7, java.math.BigDecimal.valueOf(ratio));
            ps.setString(8, ok ? "OK" : "DRIFT");
            ps.executeUpdate();
            conn.commit();
        } catch (SQLException e) {
            // 落库失败不阻断对账主流程，但必须回滚，否则后续语句会落在已中止的事务里
            try {
                conn.rollback();
            } catch (SQLException ignored) {
                LOG.debug("回滚对账事务失败", ignored);
            }
            LOG.warn("对账结果落库失败（不阻断对账）: {}", e.getMessage());
        }
    }

    /**
     * 定向补写：把桶内主键重新投递到 outbox。
     *
     * <p>用 {@code ON CONFLICT (event_id) DO UPDATE} 重置为 PENDING，payload 置空让 relay 回查源表，
     * 避免用旧 payload 覆盖新数据。</p>
     */
    private int requeue(Connection conn, EsBackfill.TableMeta meta, Instant start, Instant end) throws SQLException {
        String sql = "INSERT INTO " + config.schema() + ".search_sync_outbox"
                + " (event_id, table_name, pk, op, event_time, payload, schema_version, status, \"version\")"
                + " SELECT '" + meta.physicalTable + ":' || " + meta.pkColumn + ", '" + meta.physicalTable + "', "
                + meta.pkColumn + ", 'U', " + meta.timeColumn + ", NULL, 1, 'PENDING',"
                + " nextval('" + config.schema() + ".search_sync_outbox_version_seq')"
                + " FROM " + config.schema() + "." + meta.physicalTable
                + " WHERE " + meta.timeColumn + " >= ? AND " + meta.timeColumn + " < ?"
                + " ON CONFLICT (event_id) DO UPDATE SET status='PENDING', payload=NULL,"
                + " retry_count=0, last_error=NULL,"
                + " \"version\"=nextval('" + config.schema() + ".search_sync_outbox_version_seq')";
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setTimestamp(1, Timestamp.from(start));
            ps.setTimestamp(2, Timestamp.from(end));
            int affected = ps.executeUpdate();
            conn.commit();
            return affected;
        }
    }

    /** 便捷方法：解析索引族名。 */
    public static List<String> allFamilies() {
        List<String> families = new ArrayList<String>();
        families.add(SearchDocBuilder.TABLE_SNAPSHOT);
        families.add(SearchDocBuilder.TABLE_FEE);
        families.add(SearchDocBuilder.TABLE_TRAIL);
        return families;
    }
}
