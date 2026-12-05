/*
 * @description 一致性对账 CLI（Spec §8 / 验收 A7、A9）。四种模式：
 *              count  —— 单次扫描按小时分桶，DB 与 ES 桶计数比对（能发现整段缺失/基数漂移）；
 *              ids    —— 双向批量成员检查（DB→ES 用 _mget，ES→DB 用 PIT + search_after），
 *                        不做排序归并，天然规避 int8 数值序与 keyword 字典序不一致；
 *              sample —— 随机主键双向抽样 + 字段级比对（发现字段错误/类型错误）；
 *              repair —— 按 ids 结果补写缺失文档 / 删除多余文档，修完必须重跑 ids 归零。
 *
 *              设计取舍：
 *              1) 不复用 es-backfill 的「按天分段」——对账要的是同一时间窗内的一次性视图，
 *                 分段会让边界上的差异被重复统计；
 *              2) `_mget` 必须打索引通配（`prefix-*`），不能打读别名：别名关联多索引时 ES 直接 400
 *                 （`alias [...] has more than one index associated with it`），这是 v0.2 的实测结论；
 *              3) 差异列表有上限（--max-diff，默认 10000），超限置 truncated=true 并返回 4，
 *                 与「真的有差异」的 2 区分开——CI 里这两种情况的处置完全不同。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 * @usage
 *   java -jar flink-trail-tools.jar consistency --mode=count --table=trail \
 *        --jdbc-url=... --es=http://127.0.0.1:9200 --from=2026-12-01 --to=2026-12-02
 *   java -jar flink-trail-tools.jar consistency --mode=ids --table=all --report=out/ids.json
 */
package com.ruoyi.flink.tools;

import com.ruoyi.flink.common.search.EsHttpClient;
import com.ruoyi.flink.common.search.SearchDocumentMapper;
import com.ruoyi.flink.common.search.SearchTables;
import com.ruoyi.flink.common.search.TableSpec;
import com.ruoyi.flink.common.time.TimeSupport;
import com.ruoyi.flink.common.util.Json;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.File;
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
import java.time.Instant;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;

/**
 * consistency 子命令：GaussDB ↔ ES 对账。
 */
public final class ConsistencyCli {

    private static final Logger LOG = LoggerFactory.getLogger(ConsistencyCli.class);
    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");
    private static final DateTimeFormatter DATE = DateTimeFormatter.ofPattern("yyyy-MM-dd");
    private static final DateTimeFormatter DATETIME = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss");

    /** ES 单次 _mget / search_after 的批大小。5000 在 10M 规模下实测内存与耗时都稳。 */
    private static final int DEFAULT_BATCH = 5000;

    /** 退出码：0 一致 / 2 有差异 / 3 执行错误 / 4 差异超上限被截断。 */
    public static final int RC_OK = 0;
    public static final int RC_DIFF = 2;
    public static final int RC_ERROR = 3;
    public static final int RC_TRUNCATED = 4;

    /** ES 文档里允许存在、但 DB 投影不会产生的字段（payload 透传字段）。 */
    private static final Set<String> ES_ONLY_FIELDS = new LinkedHashSet<String>(java.util.Arrays.asList(
            "route_gantries", "route_sections", "route_truncated"));

    private ConsistencyCli() {
    }

    public static int run(Map<String, String> opts) throws Exception {
        String mode = opts.getOrDefault("mode", "count");
        String tableName = opts.getOrDefault("table", "trail");
        String jdbcUrl = opts.get("jdbc-url");
        if (jdbcUrl == null) {
            throw new IllegalArgumentException("缺少 --jdbc-url");
        }
        String user = opts.getOrDefault("jdbc-user", "gaussdb");
        String password = opts.getOrDefault("jdbc-password", "");
        String schema = opts.getOrDefault("schema", "jl_data01");
        String es = opts.getOrDefault("es", "http://127.0.0.1:9200");
        int batch = Integer.parseInt(opts.getOrDefault("batch", String.valueOf(DEFAULT_BATCH)));
        int maxDiff = Integer.parseInt(opts.getOrDefault("max-diff", "10000"));
        boolean deleteExtra = Boolean.parseBoolean(opts.getOrDefault("delete-extra", "false"));
        int sampleSize = Integer.parseInt(opts.getOrDefault("samples", "200"));

        Instant to = parseInstant(opts.get("to"), Instant.now());
        Instant from = parseInstant(opts.get("from"), to.minusSeconds(86400L));
        if (!from.isBefore(to)) {
            throw new IllegalArgumentException("--from 必须早于 --to（当前 " + from + " / " + to + "）");
        }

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

        EsHttpClient client = new EsHttpClient(es, opts.get("es-user"), opts.get("es-password"), 5000, 120000);
        List<Report> reports = new ArrayList<Report>();
        int rc = RC_OK;

        try (Connection conn = DriverManager.getConnection(jdbcUrl, user, password)) {
            // 会话时区必须固定：不固定会让 date_trunc 的桶边界与 ES 的 +08:00 差 8 小时
            conn.createStatement().execute("SET TIME ZONE 'Asia/Shanghai'");
            conn.setAutoCommit(false);
            for (TableSpec spec : specs) {
                long begin = System.currentTimeMillis();
                Report report;
                if ("count".equals(mode)) {
                    report = countMode(client, conn, spec, schema, from, to, batch);
                } else if ("ids".equals(mode)) {
                    report = idsMode(client, conn, spec, schema, from, to, batch, maxDiff);
                } else if ("sample".equals(mode)) {
                    report = sampleMode(client, conn, spec, schema, from, to, sampleSize, maxDiff);
                } else if ("repair".equals(mode)) {
                    report = repairMode(client, conn, spec, schema, from, to, batch, maxDiff, deleteExtra);
                } else {
                    throw new IllegalArgumentException("未知 --mode=" + mode + "，可选: count|ids|sample|repair");
                }
                report.elapsedMs = System.currentTimeMillis() - begin;
                reports.add(report);
                LOG.info("{} 完成: {}", report.table, Json.write(report.toMap()));
                if (report.truncated) {
                    rc = RC_TRUNCATED;
                } else if (report.hasDiff() && rc == RC_OK) {
                    rc = RC_DIFF;
                }
            }
            conn.rollback();
        }

        String reportPath = opts.get("report");
        String payload = reports.size() == 1
                ? Json.write(reports.get(0).toMap())
                : Json.write(reportList(reports));
        if (reportPath != null) {
            File target = new File(reportPath);
            if (target.getParentFile() != null) {
                target.getParentFile().mkdirs();
            }
            Writer writer = new OutputStreamWriter(new FileOutputStream(target), StandardCharsets.UTF_8);
            try {
                writer.write(payload);
                writer.write("\n");
            } finally {
                writer.close();
            }
            LOG.info("对账报告已写入 {}", target.getAbsolutePath());
        }
        System.out.println(payload);
        return rc;
    }

    // ==================================================================================
    // count：单次扫描按小时分桶
    // ==================================================================================

    private static Report countMode(EsHttpClient client, Connection conn, TableSpec spec, String schema,
                                    Instant from, Instant to, int batch) throws Exception {
        Report report = new Report(spec.logicalName(), "count");
        String timeColumn = spec.timeColumn();
        String sql = "SELECT date_trunc('hour', " + quote(timeColumn) + ") AS bucket, count(*) AS c FROM "
                + quote(schema) + "." + quote(spec.physicalTable())
                + " WHERE " + quote(timeColumn) + " >= ? AND " + quote(timeColumn) + " < ? GROUP BY 1";
        Map<Long, Long> dbBuckets = new TreeMap<Long, Long>();
        long dbTotal = 0L;
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setFetchSize(1000);
            ps.setTimestamp(1, Timestamp.valueOf(LocalDateTime.ofInstant(from, ZONE)));
            ps.setTimestamp(2, Timestamp.valueOf(LocalDateTime.ofInstant(to, ZONE)));
            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) {
                    Timestamp bucket = rs.getTimestamp(1);
                    long key = bucket.toLocalDateTime().atZone(ZONE).toInstant().toEpochMilli();
                    long count = rs.getLong(2);
                    dbBuckets.put(key, count);
                    dbTotal += count;
                }
            }
        }

        String timeField = SearchDocumentMapper.timeFieldOf(spec);
        String body = "{\"size\":0,\"track_total_hits\":true,"
                + "\"query\":{\"bool\":{\"filter\":[{\"term\":{\"source_table\":\"" + spec.logicalName() + "\"}},"
                + rangeFilter(timeField, from, to) + "]}},"
                + "\"aggs\":{\"h\":{\"date_histogram\":{\"field\":\"" + timeField + "\","
                + "\"fixed_interval\":\"1h\",\"time_zone\":\"+08:00\",\"min_doc_count\":0}}}}";
        EsHttpClient.Response response = client.postJson("/" + spec.indexPrefix() + "-*/_search?ignore_unavailable=true", body);
        if (!response.ok()) {
            throw new IllegalStateException("ES count 查询失败: " + response.errorSummary());
        }
        Map<Long, Long> esBuckets = new TreeMap<Long, Long>();
        long esTotal = 0L;
        com.fasterxml.jackson.databind.JsonNode root = Json.readTree(response.body());
        esTotal = root.path("hits").path("total").path("value").asLong(0L);
        com.fasterxml.jackson.databind.JsonNode buckets = root.path("aggregations").path("h").path("buckets");
        for (com.fasterxml.jackson.databind.JsonNode bucket : buckets) {
            long key = bucket.path("key").asLong();
            long count = bucket.path("doc_count").asLong();
            if (count > 0) {
                esBuckets.put(key, count);
            }
        }

        report.dbCount = dbTotal;
        report.esCount = esTotal;
        Set<Long> keys = new LinkedHashSet<Long>();
        keys.addAll(dbBuckets.keySet());
        keys.addAll(esBuckets.keySet());
        for (Long key : keys) {
            long dbv = dbBuckets.containsKey(key) ? dbBuckets.get(key) : 0L;
            long esv = esBuckets.containsKey(key) ? esBuckets.get(key) : 0L;
            if (dbv != esv) {
                report.driftBuckets++;
                report.driftDelta += (esv - dbv);
                if (report.bucketDiffs.size() < 50) {
                    Map<String, Object> d = new LinkedHashMap<String, Object>();
                    d.put("bucket", DATETIME.format(LocalDateTime.ofInstant(Instant.ofEpochMilli(key), ZONE)));
                    d.put("db", dbv);
                    d.put("es", esv);
                    d.put("delta", esv - dbv);
                    report.bucketDiffs.add(d);
                }
            }
        }
        return report;
    }

    // ==================================================================================
    // ids：双向批量成员检查
    // ==================================================================================

    private static Report idsMode(EsHttpClient client, Connection conn, TableSpec spec, String schema,
                                  Instant from, Instant to, int batch, int maxDiff) throws Exception {
        Report report = new Report(spec.logicalName(), "ids");
        String indexPattern = spec.indexPrefix() + "-*";
        String timeColumn = spec.timeColumn();
        String pk = spec.keyColumn();

        // ---------- 正向：DB → ES ----------
        String sql = "SELECT " + quote(pk) + " FROM " + quote(schema) + "." + quote(spec.physicalTable())
                + " WHERE " + quote(timeColumn) + " >= ? AND " + quote(timeColumn) + " < ?";
        long dbTotal = 0L;
        List<String> buffer = new ArrayList<String>(batch);
        Set<String> seen = new LinkedHashSet<String>();
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setFetchSize(batch);
            ps.setTimestamp(1, Timestamp.valueOf(LocalDateTime.ofInstant(from, ZONE)));
            ps.setTimestamp(2, Timestamp.valueOf(LocalDateTime.ofInstant(to, ZONE)));
            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) {
                    String key = rs.getString(1);
                    if (key == null) {
                        continue;
                    }
                    // 同批去重：轨迹表历史上可能一个 cid 多行（幂等 upsert 之前的数据），
                    // ES 里只有一份文档，不去重会把「1 条缺失」放大成 N 条。
                    if (!seen.add(key)) {
                        continue;
                    }
                    dbTotal++;
                    buffer.add(key);
                    if (buffer.size() >= batch) {
                        mgetMissing(client, spec, indexPattern, buffer, report, maxDiff);
                        buffer.clear();
                    }
                }
            }
        }
        if (!buffer.isEmpty()) {
            mgetMissing(client, spec, indexPattern, buffer, report, maxDiff);
        }
        report.dbCount = dbTotal;

        // ---------- 反向：ES → DB ----------
        long esTotal = reverseScan(client, conn, spec, schema, indexPattern, from, to, batch, report, maxDiff);
        report.esCount = esTotal;
        return report;
    }

    /** DB→ES：一批主键一次 _mget，缺失者计入 missingInEs。 */
    private static void mgetMissing(EsHttpClient client, TableSpec spec, String indexPattern,
                                    List<String> keys, Report report, int maxDiff) throws Exception {
        StringBuilder body = new StringBuilder(keys.size() * 32 + 16);
        body.append("{\"ids\":[");
        for (int i = 0; i < keys.size(); i++) {
            if (i > 0) {
                body.append(',');
            }
            body.append('"').append(escape(spec.logicalName() + ":" + keys.get(i))).append('"');
        }
        body.append("]}");
        EsHttpClient.Response response = client.postJson("/" + indexPattern + "/_mget?_source=false", body.toString());
        if (!response.ok()) {
            // 索引尚未创建是「ES 侧完全没同步」的合法状态，不能当成执行错误
            if (response.status() == 404) {
                LOG.warn("索引 {} 不存在，全部记为缺失", indexPattern);
                for (String key : keys) {
                    recordMissing(report, spec, key, maxDiff);
                }
                return;
            }
            throw new IllegalStateException("_mget 失败: " + response.errorSummary());
        }
        com.fasterxml.jackson.databind.JsonNode docs = Json.readTree(response.body()).path("docs");
        int index = 0;
        for (com.fasterxml.jackson.databind.JsonNode doc : docs) {
            String key = keys.get(index++);
            if (!doc.path("found").asBoolean(false)) {
                recordMissing(report, spec, key, maxDiff);
            }
        }
    }

    private static void recordMissing(Report report, TableSpec spec, String key, int maxDiff) {
        report.missingInEs++;
        if (report.missingSample.size() < maxDiff) {
            report.missingSample.add(key);
        } else {
            report.truncated = true;
        }
    }

    /**
     * ES→DB：PIT + search_after 拉 _id，再回 DB 批量判存在。
     *
     * @return ES 侧命中的文档总数
     */
    private static long reverseScan(EsHttpClient client, Connection conn, TableSpec spec, String schema,
                                    String indexPattern, Instant from, Instant to, int batch,
                                    Report report, int maxDiff) throws Exception {
        String pitId;
        EsHttpClient.Response pit = client.postJson("/" + indexPattern + "/_pit?keep_alive=5m", "");
        if (pit.status() == 404) {
            LOG.warn("索引 {} 不存在，跳过反向扫描", indexPattern);
            return 0L;
        }
        if (!pit.ok()) {
            throw new IllegalStateException("打开 PIT 失败: " + pit.errorSummary());
        }
        pitId = Json.readTree(pit.body()).path("id").asText();

        String timeField = SearchDocumentMapper.timeFieldOf(spec);
        long total = 0L;
        List<String> ids = new ArrayList<String>(batch);
        String searchAfter = null;
        while (true) {
            StringBuilder body = new StringBuilder(512);
            body.append("{\"size\":").append(batch).append(",\"track_total_hits\":false,\"_source\":false,")
                    .append("\"query\":{\"bool\":{\"filter\":[{\"term\":{\"source_table\":\"")
                    .append(spec.logicalName()).append("\"}},")
                    .append(rangeFilter(timeField, from, to)).append("]}},")
                    .append("\"sort\":[{\"_shard_doc\":\"asc\"}],")
                    .append("\"pit\":{\"id\":\"").append(escape(pitId)).append("\",\"keep_alive\":\"5m\"}");
            if (searchAfter != null) {
                body.append(",\"search_after\":[").append(searchAfter).append(']');
            }
            body.append('}');
            EsHttpClient.Response response = client.postJson("/_search", body.toString());
            if (!response.ok()) {
                throw new IllegalStateException("PIT search 失败: " + response.errorSummary());
            }
            com.fasterxml.jackson.databind.JsonNode root = Json.readTree(response.body());
            String nextPit = root.path("pit_id").asText(null);
            if (nextPit != null && !nextPit.isEmpty()) {
                pitId = nextPit;
            }
            com.fasterxml.jackson.databind.JsonNode hits = root.path("hits").path("hits");
            if (hits.size() == 0) {
                break;
            }
            ids.clear();
            String lastSort = null;
            for (com.fasterxml.jackson.databind.JsonNode hit : hits) {
                ids.add(hit.path("_id").asText());
                lastSort = hit.path("sort").toString();
            }
            total += ids.size();
            checkExtra(conn, spec, schema, ids, report, maxDiff);
            searchAfter = lastSort;
            if (hits.size() < batch) {
                break;
            }
        }
        // 释放 PIT：失败不影响结论，只是多占 5 分钟堆外内存
        try {
            client.delete("/_pit");
        } catch (Exception ignored) {
            LOG.debug("PIT 释放失败（忽略）", ignored);
        }
        return total;
    }

    /** 一批 ES _id 回 DB 判存在，不存在者计入 extraInEs。 */
    private static void checkExtra(Connection conn, TableSpec spec, String schema, List<String> ids,
                                   Report report, int maxDiff) throws Exception {
        List<String> keys = new ArrayList<String>(ids.size());
        String prefix = spec.logicalName() + ":";
        for (String id : ids) {
            if (id.startsWith(prefix)) {
                keys.add(id.substring(prefix.length()));
            }
        }
        if (keys.isEmpty()) {
            return;
        }
        String pkType = pkType(conn, schema, spec.physicalTable(), spec.keyColumn());
        String sql = "SELECT " + quote(spec.keyColumn()) + "::text FROM " + quote(schema) + "."
                + quote(spec.physicalTable()) + " WHERE " + quote(spec.keyColumn()) + " = ANY(?)";
        Set<String> existing = new LinkedHashSet<String>();
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            Object array = "bigint".equals(pkType)
                    ? conn.createArrayOf("bigint", toLongArray(keys))
                    : conn.createArrayOf("varchar", keys.toArray(new String[0]));
            ps.setArray(1, (java.sql.Array) array);
            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) {
                    existing.add(rs.getString(1));
                }
            }
        }
        for (String key : keys) {
            if (!existing.contains(key)) {
                report.extraInEs++;
                if (report.extraSample.size() < maxDiff) {
                    report.extraSample.add(key);
                } else {
                    report.truncated = true;
                }
            }
        }
    }

    private static Long[] toLongArray(List<String> keys) {
        Long[] values = new Long[keys.size()];
        for (int i = 0; i < keys.size(); i++) {
            try {
                values[i] = Long.valueOf(keys.get(i).trim());
            } catch (NumberFormatException e) {
                // 非数值主键却落在 bigint 列上：给一个不可能命中的值，让它按「ES 多余」报出来
                values[i] = Long.MIN_VALUE;
            }
        }
        return values;
    }

    // ==================================================================================
    // sample：随机主键 + 字段级比对
    // ==================================================================================

    private static Report sampleMode(EsHttpClient client, Connection conn, TableSpec spec, String schema,
                                     Instant from, Instant to, int sampleSize, int maxDiff) throws Exception {
        Report report = new Report(spec.logicalName(), "sample");
        List<Map<String, Object>> rows = randomRows(conn, spec, schema, from, to, sampleSize);
        report.dbCount = rows.size();
        if (rows.isEmpty()) {
            return report;
        }
        List<String> ids = new ArrayList<String>();
        Map<String, Map<String, Object>> byId = new LinkedHashMap<String, Map<String, Object>>();
        for (Map<String, Object> row : rows) {
            Map<String, Object> doc = SearchDocumentMapper.toDocument(spec, row);
            if (doc == null) {
                continue;
            }
            String id = SearchDocumentMapper.docId(spec, doc);
            ids.add(id);
            byId.put(id, doc);
        }
        if (ids.isEmpty()) {
            return report;
        }
        StringBuilder body = new StringBuilder(ids.size() * 32 + 16);
        body.append("{\"ids\":[");
        for (int i = 0; i < ids.size(); i++) {
            if (i > 0) {
                body.append(',');
            }
            body.append('"').append(escape(ids.get(i))).append('"');
        }
        body.append("]}");
        EsHttpClient.Response response = client.postJson("/" + spec.indexPrefix() + "-*/_mget", body.toString());
        if (!response.ok()) {
            if (response.status() == 404) {
                report.missingInEs = ids.size();
                report.missingSample.addAll(ids);
                return report;
            }
            throw new IllegalStateException("_mget 失败: " + response.errorSummary());
        }
        com.fasterxml.jackson.databind.JsonNode docs = Json.readTree(response.body()).path("docs");
        int i = 0;
        for (com.fasterxml.jackson.databind.JsonNode docNode : docs) {
            String id = ids.get(i++);
            if (!docNode.path("found").asBoolean(false)) {
                report.missingInEs++;
                if (report.missingSample.size() < maxDiff) {
                    report.missingSample.add(id);
                } else {
                    report.truncated = true;
                }
                continue;
            }
            @SuppressWarnings("unchecked")
            Map<String, Object> esDoc = Json.mapper().convertValue(docNode.path("_source"), Map.class);
            String diff = compareFields(byId.get(id), esDoc);
            if (diff != null) {
                report.fieldMismatch++;
                if (report.fieldDiffs.size() < 50) {
                    Map<String, Object> d = new LinkedHashMap<String, Object>();
                    d.put("id", id);
                    d.put("detail", diff);
                    report.fieldDiffs.add(d);
                }
            }
        }
        return report;
    }

    /** 随机取 N 行：随机时间点 + 时间索引上取第一条，避免 `ORDER BY random()` 全表扫。 */
    private static List<Map<String, Object>> randomRows(Connection conn, TableSpec spec, String schema,
                                                        Instant from, Instant to, int sampleSize) throws Exception {
        long span = to.toEpochMilli() - from.toEpochMilli();
        java.util.Random random = new java.util.Random(20261205L);
        List<Map<String, Object>> rows = new ArrayList<Map<String, Object>>();
        StringBuilder cols = new StringBuilder();
        java.util.LinkedHashSet<String> needed = new java.util.LinkedHashSet<String>();
        needed.add(spec.keyColumn());
        needed.add(spec.timeColumn());
        needed.addAll(spec.fieldMap().keySet());
        if (spec.plateColumn() != null) {
            needed.add(spec.plateColumn());
        }
        if ("trail".equals(spec.logicalName())) {
            cols.append("coalesce(array_length(trailpoints,1),0) as point_count,")
                    .append("(trailpoints[1]::json->>'captureTime') as first_capture_time,")
                    .append("(trailpoints[array_length(trailpoints,1)]::json->>'captureTime') as last_capture_time,");
        }
        for (String c : needed) {
            cols.append(quote(c)).append(',');
        }
        cols.setLength(cols.length() - 1);
        String sql = "SELECT " + cols + " FROM " + quote(schema) + "." + quote(spec.physicalTable())
                + " WHERE " + quote(spec.timeColumn()) + " >= ? ORDER BY " + quote(spec.timeColumn())
                + " LIMIT 1";
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setFetchSize(1);
            for (int n = 0; n < sampleSize; n++) {
                Instant point = Instant.ofEpochMilli(from.toEpochMilli() + (long) (random.nextDouble() * span));
                ps.setTimestamp(1, Timestamp.valueOf(LocalDateTime.ofInstant(point, ZONE)));
                try (ResultSet rs = ps.executeQuery()) {
                    if (!rs.next()) {
                        continue;
                    }
                    ResultSetMetaData md = rs.getMetaData();
                    Map<String, Object> row = new LinkedHashMap<String, Object>();
                    for (int c = 1; c <= md.getColumnCount(); c++) {
                        row.put(md.getColumnLabel(c), rs.getObject(c));
                    }
                    rows.add(row);
                }
            }
        }
        return rows;
    }

    /**
     * 字段比对。返回 null 表示一致；否则返回首个差异描述。
     * 规则见 Spec §8.3：字符串精确（trim）、时间 epoch millis、金额容差 0.005、null 与缺失等价。
     */
    private static String compareFields(Map<String, Object> dbDoc, Map<String, Object> esDoc) {
        for (Map.Entry<String, Object> entry : dbDoc.entrySet()) {
            String field = entry.getKey();
            Object dbValue = entry.getValue();
            Object esValue = esDoc.get(field);
            String diff = compareValue(field, dbValue, esValue);
            if (diff != null) {
                return diff;
            }
        }
        for (Map.Entry<String, Object> entry : esDoc.entrySet()) {
            String field = entry.getKey();
            if (dbDoc.containsKey(field) || ES_ONLY_FIELDS.contains(field)) {
                continue;
            }
            if (entry.getValue() != null) {
                return "es-only field " + field + "=" + entry.getValue();
            }
        }
        return null;
    }

    private static String compareValue(String field, Object dbValue, Object esValue) {
        if (dbValue == null || esValue == null) {
            return dbValue == esValue ? null : field + ": db=" + dbValue + " es=" + esValue;
        }
        if (dbValue instanceof Number && esValue instanceof Number) {
            double a = ((Number) dbValue).doubleValue();
            double b = ((Number) esValue).doubleValue();
            boolean money = "fee".equals(field) || "payfee".equals(field) || "discountfee".equals(field)
                    || "feemileage".equals(field) || "enweight".equals(field) || "exweight".equals(field);
            double tolerance = money ? 0.005 : 0.0;
            return Math.abs(a - b) <= tolerance ? null : field + ": db=" + dbValue + " es=" + esValue;
        }
        if (dbValue instanceof List && esValue instanceof List) {
            List<?> a = (List<?>) dbValue;
            List<?> b = (List<?>) esValue;
            if (a.size() != b.size()) {
                return field + ": size " + a.size() + " vs " + b.size();
            }
            for (int i = 0; i < a.size(); i++) {
                String diff = compareValue(field + "[" + i + "]", a.get(i), b.get(i));
                if (diff != null) {
                    return diff;
                }
            }
            return null;
        }
        String a = String.valueOf(dbValue).trim();
        String b = String.valueOf(esValue).trim();
        return a.equals(b) ? null : field + ": db=" + a + " es=" + b;
    }

    // ==================================================================================
    // repair：补写缺失 / 删除多余
    // ==================================================================================

    private static Report repairMode(EsHttpClient client, Connection conn, TableSpec spec, String schema,
                                     Instant from, Instant to, int batch, int maxDiff,
                                     boolean deleteExtra) throws Exception {
        // 先跑一遍 ids 拿到差异清单，再动手修；修完重跑 ids，报告里同时给出「修前/修后」
        Report before = idsMode(client, conn, spec, schema, from, to, batch, maxDiff);
        int repairedMissing = 0;
        int deletedExtra = 0;

        if (!before.missingSample.isEmpty()) {
            repairedMissing = writeMissing(client, conn, spec, schema, before.missingSample);
        }
        if (deleteExtra && !before.extraSample.isEmpty()) {
            deletedExtra = deleteExtraDocs(client, spec, before.extraSample);
        }
        // 修复后重跑：这是唯一能证明「修好了」的证据，不能只看写入计数
        Report after = idsMode(client, conn, spec, schema, from, to, batch, maxDiff);
        after.mode = "repair";
        after.repairedMissing = repairedMissing;
        after.deletedExtra = deletedExtra;
        after.beforeMissingInEs = before.missingInEs;
        after.beforeExtraInEs = before.extraInEs;
        return after;
    }

    /** 从 DB 读整行重投影后补写，version=0 + external_gte：只补缺失，不会覆盖已有文档。 */
    private static int writeMissing(EsHttpClient client, Connection conn, TableSpec spec, String schema,
                                    List<String> keys) throws Exception {
        StringBuilder cols = new StringBuilder();
        java.util.LinkedHashSet<String> needed = new java.util.LinkedHashSet<String>();
        needed.add(spec.keyColumn());
        needed.add(spec.timeColumn());
        needed.addAll(spec.fieldMap().keySet());
        if (spec.plateColumn() != null) {
            needed.add(spec.plateColumn());
        }
        if ("trail".equals(spec.logicalName())) {
            cols.append("coalesce(array_length(trailpoints,1),0) as point_count,")
                    .append("(trailpoints[1]::json->>'captureTime') as first_capture_time,")
                    .append("(trailpoints[array_length(trailpoints,1)]::json->>'captureTime') as last_capture_time,");
        }
        for (String c : needed) {
            cols.append(quote(c)).append(',');
        }
        cols.setLength(cols.length() - 1);
        String pkType = pkType(conn, schema, spec.physicalTable(), spec.keyColumn());
        String sql = "SELECT " + cols + " FROM " + quote(schema) + "." + quote(spec.physicalTable())
                + " WHERE " + quote(spec.keyColumn()) + " = ANY(?)";
        StringBuilder bulk = new StringBuilder(keys.size() * 512);
        int written = 0;
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setFetchSize(2000);
            Object array = "bigint".equals(pkType)
                    ? conn.createArrayOf("bigint", toLongArray(keys))
                    : conn.createArrayOf("varchar", keys.toArray(new String[0]));
            ps.setArray(1, (java.sql.Array) array);
            try (ResultSet rs = ps.executeQuery()) {
                ResultSetMetaData md = rs.getMetaData();
                while (rs.next()) {
                    Map<String, Object> row = new LinkedHashMap<String, Object>();
                    for (int c = 1; c <= md.getColumnCount(); c++) {
                        row.put(md.getColumnLabel(c), rs.getObject(c));
                    }
                    Map<String, Object> doc = SearchDocumentMapper.toDocument(spec, row);
                    Long time = SearchDocumentMapper.businessTimeOf(spec, row);
                    if (doc == null || time == null) {
                        continue;
                    }
                    String index = SearchDocumentMapper.indexName(spec, time);
                    String id = SearchDocumentMapper.docId(spec, doc);
                    bulk.append("{\"index\":{\"_index\":\"").append(index).append("\",\"_id\":\"")
                            .append(escape(id)).append("\",\"version\":0,\"version_type\":\"external_gte\"}}\n");
                    bulk.append(Json.write(doc)).append('\n');
                    written++;
                }
            }
        }
        if (written > 0) {
            EsHttpClient.Response response = client.bulk(bulk.toString());
            if (!response.ok()) {
                throw new IllegalStateException("补写 bulk 失败: " + response.errorSummary());
            }
            EsHttpClient.BulkResult result = EsHttpClient.parseBulk(response.body());
            int failed = 0;
            for (EsHttpClient.BulkItemResult item : result.getItems()) {
                if (!item.isSuccess() && !item.isVersionConflict()) {
                    failed++;
                }
            }
            if (failed > 0) {
                LOG.warn("补写有 {} 条失败（其余已写入）", failed);
            }
            LOG.info("补写完成: 读到 {} 条，提交 {} 条，失败 {}", written, written, failed);
        }
        return written;
    }

    private static int deleteExtraDocs(EsHttpClient client, TableSpec spec, List<String> ids) throws Exception {
        StringBuilder bulk = new StringBuilder(ids.size() * 64);
        for (String id : ids) {
            bulk.append("{\"delete\":{\"_index\":\"").append(spec.indexPrefix()).append("-*\",\"_id\":\"")
                    .append(escape(id)).append("\"}}\n");
        }
        EsHttpClient.Response response = client.bulk(bulk.toString());
        if (!response.ok()) {
            throw new IllegalStateException("删除 bulk 失败: " + response.errorSummary());
        }
        int deleted = 0;
        for (EsHttpClient.BulkItemResult item : EsHttpClient.parseBulk(response.body()).getItems()) {
            if (item.isSuccess() || item.isDeleteNotFound()) {
                deleted++;
            }
        }
        LOG.info("删除多余文档 {} 条", deleted);
        return deleted;
    }

    // ==================================================================================
    // 工具
    // ==================================================================================

    private static String rangeFilter(String timeField, Instant from, Instant to) {
        return "{\"range\":{\"" + timeField + "\":{\"gte\":" + from.toEpochMilli()
                + ",\"lt\":" + to.toEpochMilli() + ",\"format\":\"epoch_millis\"}}}";
    }

    /** 主键列类型：决定回查时用 bigint[] 还是 varchar[]，避免隐式转换导致索引失效。 */
    private static String pkType(Connection conn, String schema, String table, String column) throws Exception {
        String sql = "SELECT data_type FROM information_schema.columns WHERE table_schema = ? AND table_name = ? AND column_name = ?";
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setString(1, schema);
            ps.setString(2, table);
            ps.setString(3, column);
            try (ResultSet rs = ps.executeQuery()) {
                if (rs.next()) {
                    String type = rs.getString(1);
                    if (type != null && (type.contains("int") || type.contains("numeric"))) {
                        return "bigint";
                    }
                }
            }
        }
        return "varchar";
    }

    private static Instant parseInstant(String text, Instant defaultValue) {
        if (text == null || text.trim().isEmpty()) {
            return defaultValue;
        }
        String value = text.trim();
        try {
            if (value.matches("\\d{13,}")) {
                return Instant.ofEpochMilli(Long.parseLong(value));
            }
            if (value.length() == 10) {
                return LocalDate.parse(value, DATE).atStartOfDay(ZONE).toInstant();
            }
            return LocalDateTime.parse(value.replace('T', ' '), DATETIME).atZone(ZONE).toInstant();
        } catch (RuntimeException e) {
            throw new IllegalArgumentException("无法解析时间: " + text + "（支持 yyyy-MM-dd / yyyy-MM-dd HH:mm:ss / epoch millis）", e);
        }
    }

    private static String quote(String identifier) {
        return "\"" + identifier.replace("\"", "\"\"") + "\"";
    }

    private static String escape(String text) {
        return text.replace("\\", "\\\\").replace("\"", "\\\"");
    }

    private static List<Map<String, Object>> reportList(List<Report> reports) {
        List<Map<String, Object>> list = new ArrayList<Map<String, Object>>();
        for (Report report : reports) {
            list.add(report.toMap());
        }
        return list;
    }

    /** 单表对账结果。字段名对齐 Spec §8.4 的报告契约。 */
    private static final class Report {
        private final String table;
        private String mode;
        private long dbCount;
        private long esCount;
        private long missingInEs;
        private long extraInEs;
        private long fieldMismatch;
        private long unsyncable;
        private long elapsedMs;
        private boolean truncated;
        private long driftBuckets;
        private long driftDelta;
        private int repairedMissing;
        private int deletedExtra;
        private long beforeMissingInEs;
        private long beforeExtraInEs;
        private final List<String> missingSample = new ArrayList<String>();
        private final List<String> extraSample = new ArrayList<String>();
        private final List<Map<String, Object>> bucketDiffs = new ArrayList<Map<String, Object>>();
        private final List<Map<String, Object>> fieldDiffs = new ArrayList<Map<String, Object>>();

        Report(String table, String mode) {
            this.table = table;
            this.mode = mode;
        }

        boolean hasDiff() {
            return missingInEs > 0 || extraInEs > 0 || fieldMismatch > 0 || driftBuckets > 0;
        }

        Map<String, Object> toMap() {
            Map<String, Object> map = new LinkedHashMap<String, Object>();
            map.put("table", table);
            map.put("mode", mode);
            map.put("dbCount", dbCount);
            map.put("esCount", esCount);
            map.put("missingInEs", missingInEs);
            map.put("extraInEs", extraInEs);
            map.put("fieldMismatch", fieldMismatch);
            map.put("unsyncable", unsyncable);
            map.put("elapsedMs", elapsedMs);
            map.put("truncated", truncated);
            if ("count".equals(mode)) {
                map.put("driftBuckets", driftBuckets);
                map.put("driftDelta", driftDelta);
                if (!bucketDiffs.isEmpty()) {
                    map.put("bucketDiffs", bucketDiffs);
                }
            }
            if ("ids".equals(mode) || "repair".equals(mode)) {
                if (!missingSample.isEmpty()) {
                    map.put("missingSample", head(missingSample, 20));
                }
                if (!extraSample.isEmpty()) {
                    map.put("extraSample", head(extraSample, 20));
                }
            }
            if ("sample".equals(mode)) {
                if (!fieldDiffs.isEmpty()) {
                    map.put("fieldDiffs", fieldDiffs);
                }
            }
            if ("repair".equals(mode)) {
                map.put("beforeMissingInEs", beforeMissingInEs);
                map.put("beforeExtraInEs", beforeExtraInEs);
                map.put("repairedMissing", repairedMissing);
                map.put("deletedExtra", deletedExtra);
            }
            return map;
        }

        private static List<String> head(List<String> values, int n) {
            return values.size() <= n ? new ArrayList<String>(values) : new ArrayList<String>(values.subList(0, n));
        }
    }
}
