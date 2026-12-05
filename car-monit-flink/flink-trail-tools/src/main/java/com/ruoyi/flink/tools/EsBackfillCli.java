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
        String errorFile = opts.get("error-file");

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
        Writer errors = errorFile == null ? null
                : new OutputStreamWriter(new FileOutputStream(errorFile, true), StandardCharsets.UTF_8);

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
        String sql = "SELECT * FROM " + schema + "." + spec.physicalTable()
                + " WHERE " + spec.timeColumn() + " >= ? AND " + spec.timeColumn() + " < ?";
        long rows = 0;
        long failed = 0;
        StringBuilder bulk = new StringBuilder();
        int pending = 0;

        try (Connection conn = DriverManager.getConnection(jdbcUrl, user, password)) {
            conn.setAutoCommit(false);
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
                                .append(escape(id)).append("\",\"version\":0,\"version_type\":\"external_gte\"}}\n");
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
        EsHttpClient.Response r = client.bulk(bulk.toString());
        if (!r.ok()) {
            throw new IllegalStateException("bulk 失败: " + r.errorSummary());
        }
        EsHttpClient.BulkResult result = EsHttpClient.parseBulk(r.body());
        if (result.getParseError() != null) {
            throw new IllegalStateException("bulk 响应无法解析: " + result.getParseError());
        }
        int failed = 0;
        for (EsHttpClient.BulkItemResult item : result.getItems()) {
            if (!item.isSuccess() && !item.isVersionConflict()) {
                failed++;
                if (errors != null) {
                    errors.write(Json.write(item) + "\n");
                }
            }
        }
        return failed;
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
