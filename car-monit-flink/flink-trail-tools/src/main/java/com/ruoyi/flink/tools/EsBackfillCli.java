/*
 * @description 历史数据回灌：按业务时间分天、服务端游标流式读取，投影后 bulk 写入 ES。
 *              与 CDC 的分工：回灌只负责「某个时间点之前的存量」，version=0；
 *              增量由 CDC/Outbox 以更大的 sourceSeq 覆盖，二者不会互相倒退。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.tools;

import com.ruoyi.flink.common.search.EsHttpClient;
import com.ruoyi.flink.common.search.SearchDocumentMapper;
import com.ruoyi.flink.common.search.SearchTables;
import com.ruoyi.flink.common.search.TableSpec;
import com.ruoyi.flink.common.util.Json;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.FileOutputStream;
import java.io.OutputStreamWriter;
import java.io.Writer;
import java.nio.charset.StandardCharsets;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.ResultSetMetaData;
import java.sql.Timestamp;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * es-backfill 子命令。
 */
public final class EsBackfillCli {

    private static final Logger LOG = LoggerFactory.getLogger(EsBackfillCli.class);
    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");

    private EsBackfillCli() {
    }

    public static int run(Map<String, String> opts) throws Exception {
        String es = opts.getOrDefault("es", "http://127.0.0.1:9200");
        String jdbcUrl = opts.get("jdbc-url");
        if (jdbcUrl == null) {
            throw new IllegalArgumentException("缺少 --jdbc-url");
        }
        String user = opts.getOrDefault("jdbc-user", "gaussdb");
        String password = opts.getOrDefault("jdbc-password", "");
        String schema = opts.getOrDefault("schema", "jl_data01");
        String tableName = opts.getOrDefault("table", "all");
        int batch = Integer.parseInt(opts.getOrDefault("batch", "1000"));
        int chunkDays = Integer.parseInt(opts.getOrDefault("chunk-days", "1"));
        boolean dryRun = Boolean.parseBoolean(opts.getOrDefault("dry-run", "false"));
        // 默认落盘：回灌与 capture 并行时最容易撞 429，没有错误文件就等于静默丢
        String errorFile = opts.getOrDefault("error-file", "out/es-backfill-errors.ndjson");

        LocalDate to = parseDate(opts.get("to"), LocalDate.now(ZONE).plusDays(1));
        LocalDate from = parseDate(opts.get("from"), to.minusDays(1));

        List<TableSpec> specs = new ArrayList<TableSpec>();
        if ("all".equals(tableName)) {
            specs.addAll(SearchTables.all());
        } else {
            TableSpec spec = SearchTables.byLogical(tableName);
            if (spec == null) {
                throw new IllegalArgumentException("未知表: " + tableName + "，可选: " + SearchTables.logicalNames());
            }
            specs.add(spec);
        }

        EsHttpClient client = new EsHttpClient(es, opts.get("es-user"), opts.get("es-password"));
        java.io.File errorTarget = new java.io.File(errorFile);
        if (errorTarget.getParentFile() != null) {
            errorTarget.getParentFile().mkdirs();
        }
        Writer errors = new OutputStreamWriter(new FileOutputStream(errorTarget, true), StandardCharsets.UTF_8);

        long totalRows = 0;
        long totalErrors = 0;
        try {
            for (TableSpec spec : specs) {
                LOG.info("回灌 {} [{}, {})", spec.logicalName(), from, to);
                for (LocalDate day = from; day.isBefore(to); day = day.plusDays(chunkDays)) {
                    LocalDate end = day.plusDays(chunkDays);
                    if (end.isAfter(to)) {
                        end = to;
                    }
                    long[] stat = backfillChunk(client, spec, schema, jdbcUrl, user, password,
                            day, end, batch, dryRun, errors);
                    totalRows += stat[0];
                    totalErrors += stat[1];
                    LOG.info("  {} [{}, {}) rows={} errors={}", spec.logicalName(), day, end, stat[0], stat[1]);
                }
            }
        } finally {
            if (errors != null) {
                errors.close();
            }
        }
        LOG.info("回灌完成：rows={} errors={}", totalRows, totalErrors);
        return totalErrors == 0 ? 0 : 2;
    }

    private static long[] backfillChunk(EsHttpClient client, TableSpec spec, String schema,
                                        String jdbcUrl, String user, String password,
                                        LocalDate from, LocalDate to, int batch, boolean dryRun,
                                        Writer errors) throws Exception {
        // 标识符必须加双引号：weight 的业务时间列是驼峰 "checkTime"，不加引号 PG 会折叠成 checktime 直接报错。
        // 只取投影需要的列 + 主键/时间列：SELECT * 会把 trailpoints(text[]) 这类大字段整条读回来，
        // 2000 万行下纯属浪费内存和网络。
        StringBuilder cols = new StringBuilder();
        java.util.LinkedHashSet<String> needed = new java.util.LinkedHashSet<String>();
        needed.add(spec.keyColumn());
        needed.add(spec.timeColumn());
        needed.addAll(spec.fieldMap().keySet());
        if (spec.plateColumn() != null) {
            needed.add(spec.plateColumn());
        }
        if ("trail".equals(spec.logicalName())) {
            // 轨迹文档要 point_count/首末点时间，但只需要数组长度和两端，不读整列
            cols.append("coalesce(array_length(trailpoints,1),0) as point_count,")
                    .append("(trailpoints[1]::json->>'captureTime') as first_capture_time,")
                    .append("(trailpoints[array_length(trailpoints,1)]::json->>'captureTime') as last_capture_time,");
        }
        for (String c : needed) {
            cols.append(quote(c)).append(',');
        }
        cols.setLength(cols.length() - 1);
        String sql = "SELECT " + cols + " FROM " + quote(schema) + "." + quote(spec.physicalTable())
                + " WHERE " + quote(spec.timeColumn()) + " >= ? AND " + quote(spec.timeColumn()) + " < ?";
        if ("trail".equals(spec.logicalName())) {
            // 轨迹表按 cid 正常只有一行（幂等 upsert），但历史数据/跨月修订可能留下多行。
            // external_gte 下同版本可覆盖，bulk 又按请求顺序应用，所以必须让**最新那行排在最后**：
            // 按 extime 升序 → 后写的覆盖先写的，最终留下最新一行（§5.3）。
            sql += " ORDER BY " + quote(spec.keyColumn()) + ", " + quote(spec.timeColumn()) + " ASC";
        }
        long rows = 0;
        long failed = 0;
        StringBuilder bulk = new StringBuilder();
        int pending = 0;

        try (Connection conn = DriverManager.getConnection(jdbcUrl, user, password)) {
            conn.setAutoCommit(false);
            // 回填也必须写**能压过 ES 里现有版本**的版本号。
            // 原实现写 `version:0 + external_gte`：目标文档已存在时 _version >= 1，必然 409，
            // 而 flush() 又把 409 当成功 → errors=0、rc=0，运维以为修好了，实际一条都没写进去。
            // 取号源与在线写入相同（outbox 的 version 序列），保证回填版本 > 任何历史版本。
            VersionSeq versions = new VersionSeq(conn, schema);
            try (PreparedStatement ps = conn.prepareStatement(sql)) {
                ps.setFetchSize(2000);
                ps.setTimestamp(1, Timestamp.valueOf(from.atStartOfDay()));
                ps.setTimestamp(2, Timestamp.valueOf(to.atStartOfDay()));
                try (ResultSet rs = ps.executeQuery()) {
                    ResultSetMetaData md = rs.getMetaData();
                    int columns = md.getColumnCount();
                    while (rs.next()) {
                        rows++;
                        Map<String, Object> row = new LinkedHashMap<String, Object>();
                        for (int i = 1; i <= columns; i++) {
                            row.put(md.getColumnLabel(i), rs.getObject(i));
                        }
                        Map<String, Object> doc = SearchDocumentMapper.toDocument(spec, row);
                        if (doc == null) {
                            failed++;
                            if (errors != null) {
                                errors.write(Json.write(errorRecord(spec, row, "missing key or business_time")) + "\n");
                            }
                            continue;
                        }
                        Long time = SearchDocumentMapper.businessTimeOf(spec, row);
                        if (time == null) {
                            failed++;
                            if (errors != null) {
                                errors.write(Json.write(errorRecord(spec, row, "missing business_time")) + "\n");
                            }
                            continue;
                        }
                        String index = SearchDocumentMapper.indexName(spec, time);
                        // _id 必须与 CDC 一致（logical:pk），否则同一行会写出两份文档
                        String id = SearchDocumentMapper.docId(spec, doc);
                        if (dryRun) {
                            if (rows <= 3) {
                                LOG.info("dry-run doc: index={} id={} doc={}", index, id, Json.write(doc));
                            }
                            continue;
                        }
                        bulk.append("{\"index\":{\"_index\":\"").append(index).append("\",\"_id\":\"")
                                .append(escape(id)).append("\",\"version\":").append(versions.next())
                                .append(",\"version_type\":\"external_gte\"}}\n");
                        bulk.append(Json.write(doc)).append('\n');
                        pending++;
                        if (pending >= batch) {
                            failed += flush(client, bulk, errors);
                            bulk.setLength(0);
                            pending = 0;
                            if (rows % 50000 == 0) {
                                LOG.info("  ... {} rows", rows);
                            }
                        }
                    }
                }
            } finally {
                conn.rollback();
            }
        }
        if (pending > 0) {
            failed += flush(client, bulk, errors);
        }
        return new long[]{rows, failed};
    }

    private static int flush(EsHttpClient client, StringBuilder bulk, Writer errors) throws Exception {
        EsHttpClient.BulkResult result = null;
        long backoff = 500L;
        for (int attempt = 1; attempt <= 5; attempt++) {
            EsHttpClient.Response r = client.bulk(bulk.toString());
            if (r.status() == 429 || r.status() >= 500) {
                // 与 capture 并行回灌时 429 很常见；整批重发是安全的（同批同版本 + external_gte，重复写收敛）
                LOG.warn("bulk 限流/服务端错误 {}，{}ms 后重试 {}/5", r.status(), backoff, attempt);
                Thread.sleep(backoff);
                backoff = Math.min(backoff * 2, 8000L);
                continue;
            }
            if (!r.ok()) {
                throw new IllegalStateException("bulk 失败: " + r.errorSummary());
            }
            result = EsHttpClient.parseBulk(r.body());
            if (result.getParseError() != null) {
                throw new IllegalStateException("bulk 响应无法解析: " + result.getParseError());
            }
            boolean retryable = false;
            for (EsHttpClient.BulkItemResult item : result.getItems()) {
                retryable = retryable || item.isRetryable();
            }
            if (!retryable) {
                break;
            }
            LOG.warn("bulk 含可重试失败项，{}ms 后整批重试 {}/5", backoff, attempt);
            Thread.sleep(backoff);
            backoff = Math.min(backoff * 2, 8000L);
            result = null;
        }
        if (result == null) {
            throw new IllegalStateException("bulk 重试 5 次仍失败（429/5xx），请降低 --batch 或错峰重跑");
        }
        int failed = 0;
        for (EsHttpClient.BulkItemResult item : result.getItems()) {
            // 409 不再当成功：回填的版本来自单调序列，正常**不可能**出现 version_conflict；
            // 一旦出现说明序列被重置过（版本回退），必须让调用方看到非 0 退出码，而不是 errors=0 静默通过。
            if (!item.isSuccess()) {
                failed++;
                errors.write(Json.write(item) + "\n");
            }
        }
        return failed;
    }

    /**
     * 版本号发号器：批量从 {@code search_sync_outbox_v2_version_seq} 取值。
     *
     * <p>为什么回填要动这个序列：ES 的 external_gte 只接受「版本 >= 当前」的写入。
     * 回填的语义是「用库里的最新行覆盖 ES」，必须赢过任何在线写入留下的版本，
     * 因此只能用同一个单调源发号。副作用是回填过的文档 {@code _version} 不再等于源端 sourceSeq，
     * 所以 §8 对账只比字段、不比版本号。
     *
     * <p>一次取 512 个，避免每行一次 round-trip（960 万行下差 20 分钟）。
     */
    private static final class VersionSeq {
        private final Connection conn;
        private final String sequence;
        private long[] cache = new long[0];
        private int pos = 0;

        VersionSeq(Connection conn, String schema) {
            this.conn = conn;
            this.sequence = quote(schema) + ".search_sync_outbox_v2_version_seq";
        }

        long next() throws Exception {
            if (pos >= cache.length) {
                cache = fetch(512);
                pos = 0;
            }
            return cache[pos++];
        }

        private long[] fetch(int n) throws Exception {
            try (PreparedStatement ps = conn.prepareStatement(
                    "SELECT nextval('" + sequence + "') FROM generate_series(1,?)")) {
                ps.setInt(1, n);
                try (ResultSet rs = ps.executeQuery()) {
                    long[] values = new long[n];
                    int i = 0;
                    while (rs.next()) {
                        values[i++] = rs.getLong(1);
                    }
                    long[] trimmed = new long[i];
                    System.arraycopy(values, 0, trimmed, 0, i);
                    return trimmed;
                }
            } catch (java.sql.SQLException e) {
                throw new IllegalStateException("取不到版本序列 " + sequence
                        + "（先执行 deploy/sql/05-outbox-v2.sql）。"
                        + "回填必须写比 ES 现有版本更大的版本号，否则会 409 静默不写入: " + e.getMessage(), e);
            }
        }
    }

    private static String quote(String identifier) {
        return "\"" + identifier.replace("\"", "\"\"") + "\"";
    }

    private static Map<String, Object> errorRecord(TableSpec spec, Map<String, Object> row, String reason) {
        Map<String, Object> e = new LinkedHashMap<String, Object>();
        e.put("table", spec.logicalName());
        e.put("reason", reason);
        e.put("row", row);
        return e;
    }

    private static String escape(String text) {
        return text.replace("\\", "\\\\").replace("\"", "\\\"");
    }

    private static LocalDate parseDate(String text, LocalDate defaultValue) {
        if (text == null || text.trim().isEmpty()) {
            return defaultValue;
        }
        String v = text.trim();
        if (v.length() == 10) {
            return LocalDate.parse(v);
        }
        return LocalDateTime.parse(v.replace(' ', 'T')).toLocalDate();
    }
}
