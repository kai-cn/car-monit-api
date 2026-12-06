/*
 * @description 一致性对账 CLI（Spec §8 / 验收 A7、A9）。四种模式：
 *              count  —— 单次扫描按小时分桶，DB 与 ES 桶计数比对（能发现整段缺失/基数漂移）；
 *              ids    —— 双向批量成员检查（DB→ES 用 _search + ids 查询，ES→DB 用 PIT + search_after），
 *                        不做排序归并，天然规避 int8 数值序与 keyword 字典序不一致；
 *              sample —— 随机时间点取样 + 字段级比对（发现字段错误/类型错误）；
 *              repair —— 按 ids 结果补写缺失文档 / 删除多余文档，修完必须重跑 ids 归零。
 *
 *              设计取舍：
 *              1) 不复用 es-backfill 的「按天分段」——对账要的是同一时间窗内的一次性视图，
 *                 分段会让边界上的差异被重复统计；
 *              2) 不用 `_mget` 做 DB→ES 存在性判定：ES 8 的 `_mget` 只接受单个具体索引，
 *                 路径里的通配/逗号列表会被当成字面索引名，逐条返回 index_not_found_exception，
 *                 把全量数据误报成「ES 缺失」（v0.3 实测 ES 8.11.3 复现，会触发 repair 全表重写）。
 *                 改用 `_search` + ids 查询：支持通配，返回命中集合，未命中即缺失；
 *              3) 差异列表有上限（--max-diff，默认 10000），超限置 truncated=true 并返回 4，
 *                 与「真的有差异」的 2 区分开——CI 里这两种情况的处置完全不同；
 *              4) 内存必须真的是 O(batch)：轨迹表按 cid 去重下沉到 SQL（DISTINCT），
 *                 不在进程里攒 Set —— 963 万主键的 Set 约 1.2 GB，与 `-Xmx1500m` 的启动参数冲突。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 * @usage
 *   java -jar flink-trail-tools.jar consistency --mode=count --table=trail \
 *        --jdbc-url=... --es=http://127.0.0.1:9200 --from=2026-12-01 --to=2026-12-02
 *   java -jar flink-trail-tools.jar consistency --mode=ids --table=all --report=out/ids.json
 */
package com.ruoyi.flink.tools;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;
import com.ruoyi.flink.common.search.EsHttpClient;
import com.ruoyi.flink.common.search.SearchDocumentMapper;
import com.ruoyi.flink.common.search.SearchTables;
import com.ruoyi.flink.common.search.TableSpec;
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
import java.sql.Statement;
import java.sql.Timestamp;
import java.time.Instant;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Random;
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

    /**
     * ES 文档里有、但 GaussDB 侧没有对应物理列、因而 DB 投影不会产生的字段。
     * <p>这些字段由 Flink sink / SearchDocumentMapper 从轨迹点或收费站列派生
     * （route_gantries、route_sections、route_roads、route_orgs、route_tolls、route_truncated），
     * 抽样比对时必须跳过——否则「派生字段有值」会被误判成「DB 与 ES 字段不一致」。
     * 注意：它们**有生产者**（不是无主字段）；白名单的判据是「DB 无对应列」，不是「没人写」。
     * route_roads/route_orgs/route_tolls 此前漏登记，只是因为当时数据集里这些数组都为空才没暴露。
     */
    private static final Set<String> ES_ONLY_FIELDS = new LinkedHashSet<String>(java.util.Arrays.asList(
            "route_gantries", "route_sections", "route_roads", "route_orgs",
            "route_tolls", "route_truncated"));

    private ConsistencyCli() {
    }

    public static int run(Map<String, String> opts) {
        try {
            return execute(opts);
        } catch (Throwable t) {
            // 必须收敛成 3：ToolCli 是 `System.exit(run(opts))`，异常逃出去会让 JVM 以 1 退出，
            // 而 1 在 CI 里没有约定，会被当成「未知失败」而不是「环境/参数问题」。
            LOG.error("对账执行失败: {}", t.getMessage(), t);
            return RC_ERROR;
        }
    }

    private static int execute(Map<String, String> opts) throws Exception {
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
        // 固定种子便于复现；但反复用同一个种子会永远抽同一批行，CI 里应轮换
        long seed = Long.parseLong(opts.getOrDefault("seed", "20261205"));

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
            // 时间列是无时区 timestamp（语义上是 Asia/Shanghai 墙上时间），date_trunc 本身不看会话时区；
            // 这里显式设置是为了防御 timestamptz 列与函数默认值，并让同会话内的 to_char/区间比较口径一致。
            try (Statement st = conn.createStatement()) {
                st.execute("SET TIME ZONE 'Asia/Shanghai'");
            }
            conn.setAutoCommit(false);
            for (TableSpec spec : specs) {
                long begin = System.currentTimeMillis();
                Report report;
                if ("count".equals(mode)) {
                    report = countMode(client, conn, spec, schema, from, to);
                } else if ("ids".equals(mode)) {
                    report = idsMode(client, conn, spec, schema, from, to, batch, maxDiff);
                } else if ("sample".equals(mode)) {
                    report = sampleMode(client, conn, spec, schema, from, to, sampleSize, maxDiff, seed);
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
                                    Instant from, Instant to) throws Exception {
        Report report = new Report(spec.logicalName(), "count");
        String timeColumn = spec.timeColumn();
        String pk = spec.keyColumn();
        // 轨迹表按 cid 幂等，但历史数据可能一个 cid 多行（跨日重发时旧分区那行删不掉）。
        // ES 只有一份文档，所以 DB 侧必须去重计数，否则这几对重复会让 count 永远报漂移。
        boolean trail = "trail".equals(spec.logicalName());
        // 轨迹表按 cid 幂等，但历史数据可能一个 cid 多行（跨日重发时旧分区那行删不掉）。
        // 桶内 DISTINCT 只能消掉同小时内的重复；跨桶重复仍会让 dbCount 略大于 ids 的去重数。
        // duplicateKeys 统计的是**桶内**重复（与 dbCount 同口径），用于判断漂移是否由数据重复引起；
        // 跨桶重复只能靠 ids 模式发现（那里是窗口级 DISTINCT）。
        String countExpr = trail ? "count(DISTINCT " + quote(pk) + ")" : "count(*)";
        String rowsExpr = "count(*)";
        String sql = "SELECT date_trunc('hour', " + quote(timeColumn) + ") AS bucket, " + countExpr
                + " AS c, " + rowsExpr + " AS r FROM "
                + quote(schema) + "." + quote(spec.physicalTable())
                + " WHERE " + quote(timeColumn) + " >= ? AND " + quote(timeColumn) + " < ? AND "
                + quote(pk) + " IS NOT NULL GROUP BY 1";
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
                    long rows = rs.getLong(3);
                    dbBuckets.put(key, count);
                    dbTotal += count;
                    report.duplicateKeys += (rows - count);
                }
            }
        }
        // 主键为空的行无法同步（投影必然返回 null），单列出来，不能计入「一致率」分母
        report.unsyncable = countUnsyncable(conn, spec, schema, from, to);

        String timeField = SearchDocumentMapper.timeFieldOf(spec);
        ObjectNode body = Json.newObject();
        body.put("size", 0);
        body.put("track_total_hits", true);
        ObjectNode query = body.putObject("query").putObject("bool");
        ArrayNode filters = query.putArray("filter");
        filters.addObject().putObject("term").put("source_table", spec.logicalName());
        filters.add(Json.readTree(rangeFilter(timeField, from, to)));
        ObjectNode histogram = body.putObject("aggs").putObject("h").putObject("date_histogram");
        histogram.put("field", timeField);
        histogram.put("fixed_interval", "1h");
        histogram.put("time_zone", "+08:00");
        histogram.put("min_doc_count", 0);

        EsHttpClient.Response response = client.postJson(
                "/" + spec.indexPrefix() + "-*/_search?ignore_unavailable=true", Json.write(body));
        if (!response.ok()) {
            throw new IllegalStateException("ES count 查询失败: " + response.errorSummary());
        }
        Map<Long, Long> esBuckets = new TreeMap<Long, Long>();
        JsonNode root = Json.readTree(response.body());
        long esTotal = root.path("hits").path("total").path("value").asLong(0L);
        for (JsonNode bucket : root.path("aggregations").path("h").path("buckets")) {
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

    /** 窗口内主键为空的行数：这些行永远进不了 ES，必须单列。 */
    private static long countUnsyncable(Connection conn, TableSpec spec, String schema,
                                        Instant from, Instant to) throws Exception {
        String sql = "SELECT count(*) FROM " + quote(schema) + "." + quote(spec.physicalTable())
                + " WHERE " + quote(spec.timeColumn()) + " >= ? AND " + quote(spec.timeColumn()) + " < ? AND "
                + quote(spec.keyColumn()) + " IS NULL";
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setTimestamp(1, Timestamp.valueOf(LocalDateTime.ofInstant(from, ZONE)));
            ps.setTimestamp(2, Timestamp.valueOf(LocalDateTime.ofInstant(to, ZONE)));
            try (ResultSet rs = ps.executeQuery()) {
                return rs.next() ? rs.getLong(1) : 0L;
            }
        }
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
        // 轨迹表一个 cid 可能多行，去重下沉到 SQL；其余表主键唯一，DISTINCT 只会白白多一次排序
        String select = "trail".equals(spec.logicalName())
                ? "SELECT DISTINCT " + quote(pk)
                : "SELECT " + quote(pk);
        String sql = select + " FROM " + quote(schema) + "." + quote(spec.physicalTable())
                + " WHERE " + quote(timeColumn) + " >= ? AND " + quote(timeColumn) + " < ?";
        long dbTotal = 0L;
        long nullKeys = 0L;
        List<String> buffer = new ArrayList<String>(batch);
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setFetchSize(batch);
            ps.setTimestamp(1, Timestamp.valueOf(LocalDateTime.ofInstant(from, ZONE)));
            ps.setTimestamp(2, Timestamp.valueOf(LocalDateTime.ofInstant(to, ZONE)));
            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) {
                    String key = rs.getString(1);
                    if (key == null) {
                        nullKeys++;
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
        // DISTINCT 会把多个 NULL 折叠成 1 行：只有真的扫到 NULL 才补一次精确计数
        report.unsyncable = nullKeys > 0 ? countUnsyncable(conn, spec, schema, from, to) : 0L;

        // ---------- 反向：ES → DB ----------
        String pkType = pkType(conn, schema, spec.physicalTable(), spec.keyColumn());
        long esTotal = reverseScan(client, conn, spec, schema, indexPattern, from, to, batch, report, maxDiff, pkType);
        report.esCount = esTotal;
        return report;
    }

    /** DB→ES：一批主键查一次 _search(ids)，缺失者计入 missingInEs。 */
    private static void mgetMissing(EsHttpClient client, TableSpec spec, String indexPattern,
                                    List<String> keys, Report report, int maxDiff) throws Exception {
        List<String> docIds = new ArrayList<String>(keys.size());
        for (String key : keys) {
            docIds.add(spec.logicalName() + ":" + key);
        }
        Map<String, JsonNode> found = fetchExisting(client, indexPattern, docIds, false);
        for (String key : collectMissing(keys, docIds, found.keySet())) {
            recordMissing(report, key, maxDiff);
        }
    }

    /**
     * 按文档 _id 批量取回已存在的文档。
     *
     * <p>为什么不用 _mget：ES 8 的 _mget 只接受**单个具体索引**，路径里的通配符或逗号列表
     * 会被当成字面索引名，逐条返回 index_not_found_exception（实测 ES 8.11.3：
     * 请求 {@code /snapshot-flow-v2-*}{@code /_mget} 与 {@code /a,b/_mget} 均报 no such index）。
     * 若只看 {@code found} 字段而不看 {@code error}，会把全量数据误判为「ES 缺失」——
     * 这个误报会直接触发 repair 重写全表。改用 _search + ids 查询：它支持通配与多索引，
     * 返回的是命中集合，未命中的即缺失。
     *
     * @param withSource 是否需要 _source（sample 模式要比字段，ids 模式只要存在性）
     * @return 文档 _id → _source（withSource=false 时为 NullNode）
     */
    static Map<String, JsonNode> fetchExisting(EsHttpClient client, String indexPattern,
                                               List<String> docIds, boolean withSource) throws Exception {
        Map<String, JsonNode> found = new LinkedHashMap<String, JsonNode>();
        // terms 查询体积随 id 数线性增长，单批上限 2000：5000 个 _id 的 body 约 300 KB，
        // 再大容易撞到 http.max_content_length 且收益有限。
        int chunk = 2000;
        for (int start = 0; start < docIds.size(); start += chunk) {
            List<String> slice = docIds.subList(start, Math.min(start + chunk, docIds.size()));
            EsHttpClient.Response response = client.postJson("/" + indexPattern + "/_search",
                    Json.write(idsQueryBody(slice, withSource)));
            if (response.status() == 404) {
                // 索引尚未创建是「ES 侧完全没同步」的合法状态，不能当成执行错误
                LOG.warn("索引 {} 不存在，本批全部记为缺失", indexPattern);
                continue;
            }
            if (!response.ok()) {
                throw new IllegalStateException("_search(ids) 失败: " + response.errorSummary());
            }
            JsonNode hits = Json.readTree(response.body()).path("hits").path("hits");
            if (hits.size() > slice.size()) {
                throw new IllegalStateException("_search(ids) 命中 " + hits.size() + " 条，超过请求 " + slice.size());
            }
            for (JsonNode hit : hits) {
                found.put(hit.path("_id").asText(), hit.path("_source"));
            }
        }
        return found;
    }

    /** 构造 ids 查询体：只取 _id，不要排序与总数（对账不关心顺序，关掉能省一次全量计数）。 */
    static ObjectNode idsQueryBody(List<String> docIds, boolean withSource) {
        ObjectNode body = Json.newObject();
        body.put("size", docIds.size());
        body.put("track_total_hits", false);
        body.put("_source", withSource);
        ArrayNode values = body.putObject("query").putObject("ids").putArray("values");
        for (String id : docIds) {
            values.add(id);
        }
        return body;
    }

    /**
     * 从请求主键里挑出 ES 未命中的那些（按 DB 侧主键返回，便于 repair 直接回写）。
     *
     * @param keys   DB 侧主键
     * @param docIds 与 keys 一一对应的 ES 文档 _id
     * @param found  实际命中的文档 _id 集合
     */
    static List<String> collectMissing(List<String> keys, List<String> docIds, java.util.Set<String> found) {
        List<String> missing = new ArrayList<String>();
        for (int i = 0; i < keys.size(); i++) {
            if (!found.contains(docIds.get(i))) {
                missing.add(keys.get(i));
            }
        }
        return missing;
    }

    private static void recordMissing(Report report, String key, int maxDiff) {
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
                                    Report report, int maxDiff, String pkType) throws Exception {
        EsHttpClient.Response pit = client.postJson("/" + indexPattern + "/_pit?keep_alive=5m", "");
        if (pit.status() == 404) {
            LOG.warn("索引 {} 不存在，跳过反向扫描", indexPattern);
            return 0L;
        }
        if (!pit.ok()) {
            throw new IllegalStateException("打开 PIT 失败: " + pit.errorSummary());
        }
        String pitId = Json.readTree(pit.body()).path("id").asText();

        String timeField = SearchDocumentMapper.timeFieldOf(spec);
        long total = 0L;
        List<String> ids = new ArrayList<String>(batch);
        // search_after 的取值是 sort 数组本身（`[12345]`），拼 body 时不能再包一层 []，
        // 否则变成 [[12345]]，ES 会解析成 null 游标并报 400——超过一批就必然触发。
        String searchAfter = null;
        try {
            while (true) {
                ObjectNode body = Json.newObject();
                body.put("size", batch);
                body.put("track_total_hits", false);
                body.put("_source", false);
                ObjectNode query = body.putObject("query").putObject("bool");
                ArrayNode filters = query.putArray("filter");
                filters.addObject().putObject("term").put("source_table", spec.logicalName());
                filters.add(Json.readTree(rangeFilter(timeField, from, to)));
                body.putArray("sort").addObject().put("_shard_doc", "asc");
                ObjectNode pitNode = body.putObject("pit");
                pitNode.put("id", pitId);
                pitNode.put("keep_alive", "5m");
                if (searchAfter != null) {
                    body.set("search_after", Json.readTree(searchAfter));
                }
                EsHttpClient.Response response = client.postJson("/_search", Json.write(body));
                if (!response.ok()) {
                    throw new IllegalStateException("PIT search 失败: " + response.errorSummary());
                }
                JsonNode root = Json.readTree(response.body());
                String nextPit = root.path("pit_id").asText(null);
                if (nextPit != null && !nextPit.isEmpty()) {
                    pitId = nextPit;
                }
                JsonNode hits = root.path("hits").path("hits");
                if (hits.size() == 0) {
                    break;
                }
                ids.clear();
                for (JsonNode hit : hits) {
                    ids.add(hit.path("_id").asText());
                    searchAfter = hit.path("sort").toString();
                }
                total += ids.size();
                checkExtra(conn, spec, schema, ids, report, maxDiff, pkType);
                if (hits.size() < batch) {
                    break;
                }
            }
        } finally {
            // ES 关闭 PIT 要求 DELETE + body({"id":...})；不带 body 会 400。
            // 必须放在 finally：抛异常时泄漏的 PIT 会一直占着 shard 的 search context。
            try {
                ObjectNode close = Json.newObject();
                close.put("id", pitId);
                EsHttpClient.Response r = client.deleteJson("/_pit", Json.write(close));
                if (!r.ok()) {
                    LOG.warn("PIT 释放失败（{}）: {}", pitId, r.errorSummary());
                }
            } catch (Exception e) {
                LOG.warn("PIT 释放异常（{}）: {}", pitId, e.getMessage());
            }
        }
        return total;
    }

    /** 一批 ES _id 回 DB 判存在，不存在者计入 extraInEs。 */
    private static void checkExtra(Connection conn, TableSpec spec, String schema, List<String> ids,
                                   Report report, int maxDiff, String pkType) throws Exception {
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
        String sql = "SELECT " + quote(spec.keyColumn()) + "::text FROM " + quote(schema) + "."
                + quote(spec.physicalTable()) + " WHERE " + quote(spec.keyColumn()) + " = ANY(?)";
        Set<String> existing = new LinkedHashSet<String>();
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setArray(1, (java.sql.Array) ("bigint".equals(pkType)
                    ? conn.createArrayOf("bigint", toLongArray(keys))
                    : conn.createArrayOf("varchar", keys.toArray(new String[0]))));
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
    // sample：随机时间点取样 + 字段级比对
    // ==================================================================================

    private static Report sampleMode(EsHttpClient client, Connection conn, TableSpec spec, String schema,
                                     Instant from, Instant to, int sampleSize, int maxDiff, long seed) throws Exception {
        Report report = new Report(spec.logicalName(), "sample");
        List<Map<String, Object>> rows = randomRows(conn, spec, schema, from, to, sampleSize, seed);
        report.dbCount = rows.size();
        if (rows.isEmpty()) {
            return report;
        }
        List<String> ids = new ArrayList<String>();
        Map<String, Map<String, Object>> byId = new LinkedHashMap<String, Map<String, Object>>();
        for (Map<String, Object> row : rows) {
            Map<String, Object> doc = SearchDocumentMapper.toDocument(spec, row);
            if (doc == null) {
                report.unsyncable++;
                continue;
            }
            String id = SearchDocumentMapper.docId(spec, doc);
            ids.add(id);
            byId.put(id, doc);
        }
        if (ids.isEmpty()) {
            return report;
        }
        // 同样不能用 _mget（不吃通配），走 _search(ids) 并取回 _source 做字段比对
        Map<String, JsonNode> docs = fetchExisting(client, spec.indexPrefix() + "-*", ids, true);
        for (String id : ids) {
            if (!docs.containsKey(id)) {
                report.missingInEs++;
                if (report.missingSample.size() < maxDiff) {
                    report.missingSample.add(id);
                } else {
                    report.truncated = true;
                }
                continue;
            }
            @SuppressWarnings("unchecked")
            Map<String, Object> esDoc = Json.mapper().convertValue(docs.get(id), Map.class);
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
        // sample 模式的 esCount 语义是「实际取回并比对过的文档数」，
        // 留 0 会让报告看起来像「ES 是空的」，与 missingInEs=0 自相矛盾。
        report.esCount = ids.size() - report.missingInEs;
        return report;
    }

    /** 随机取 N 行：随机时间点 + 时间索引上取第一条，避免 `ORDER BY random()` 全表扫。 */
    private static List<Map<String, Object>> randomRows(Connection conn, TableSpec spec, String schema,
                                                        Instant from, Instant to, int sampleSize, long seed) throws Exception {
        long span = to.toEpochMilli() - from.toEpochMilli();
        Random random = new Random(seed);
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
        // 上下界都必须有：只写下界会取到窗口之外的第一行，那些行本来就没回灌，会报成假缺失
        String sql = "SELECT " + cols + " FROM " + quote(schema) + "." + quote(spec.physicalTable())
                + " WHERE " + quote(spec.timeColumn()) + " >= ? AND " + quote(spec.timeColumn()) + " < ?"
                + " ORDER BY " + quote(spec.timeColumn()) + " LIMIT 1";
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setFetchSize(1);
            for (int n = 0; n < sampleSize; n++) {
                Instant point = Instant.ofEpochMilli(from.toEpochMilli() + (long) (random.nextDouble() * span));
                ps.setTimestamp(1, Timestamp.valueOf(LocalDateTime.ofInstant(point, ZONE)));
                ps.setTimestamp(2, Timestamp.valueOf(LocalDateTime.ofInstant(to, ZONE)));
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
     *
     * <p>已知边界：`route_gantries` / `route_tolls` 等派生数组由 Flink 写入 ES，
     * GaussDB 侧没有对应物理列，故列入白名单不做逐字段比对（白名单判据是「DB 无对应列」，
     * 这些字段都有生产者）；`route_truncated=true` 时只比前 200 个的规则待实现（见 11 文档 §6）。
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

    static String compareValue(String field, Object dbValue, Object esValue) {
        if (dbValue == null || esValue == null) {
            return dbValue == esValue ? null : field + ": db=" + dbValue + " es=" + esValue;
        }
        boolean dbNumber = dbValue instanceof Number;
        boolean esNumber = esValue instanceof Number;
        if (dbNumber != esNumber) {
            // 类型错误必须报出来：Spec §8.3 明确「"0" 与 0 视为不等」，
            // 统一 String.valueOf 会把这类映射错误洗成「一致」，sample 就失去意义了。
            return field + ": type mismatch db=" + dbValue.getClass().getSimpleName()
                    + "(" + dbValue + ") es=" + esValue.getClass().getSimpleName() + "(" + esValue + ")";
        }
        if (dbNumber) {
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
        if (before.truncated) {
            LOG.warn("差异超过 --max-diff={}，本轮只修前 {} 条；剩余差异需要调大上限后重跑",
                    maxDiff, before.missingSample.size());
        }
        int[] repaired = new int[]{0, 0};
        int deletedExtra = 0;

        if (!before.missingSample.isEmpty()) {
            repaired = writeMissing(client, conn, spec, schema, before.missingSample);
        }
        if (deleteExtra && !before.extraSample.isEmpty()) {
            deletedExtra = deleteExtraDocs(client, conn, spec, schema, before.extraSample);
        }
        if (!before.missingSample.isEmpty() || deletedExtra > 0) {
            // ES 是近实时：bulk 写完默认要等 refresh_interval（1s）才可搜。
            // 不显式刷新就立刻重跑 ids，会把刚补好的文档又判成缺失（实测 100 条里 35 条误报）。
            EsHttpClient.Response refreshed = client.postJson("/" + spec.indexPrefix() + "-*/_refresh", "");
            if (!refreshed.ok()) {
                LOG.warn("refresh 失败，修复后复查可能含近实时误报: {}", refreshed.errorSummary());
            }
        }
        // 修复后重跑：这是唯一能证明「修好了」的证据，不能只看写入计数
        Report after = idsMode(client, conn, spec, schema, from, to, batch, maxDiff);
        after.mode = "repair";
        after.repairedMissing = repaired[0];
        after.repairFailed = repaired[1];
        after.deletedExtra = deletedExtra;
        after.beforeMissingInEs = before.missingInEs;
        after.beforeExtraInEs = before.extraInEs;
        after.unsyncable = Math.max(after.unsyncable, before.unsyncable);
        return after;
    }

    /**
     * 从 DB 读整行重投影后补写。
     *
     * <p>首选 version=0 + external_gte：只补缺失，不会覆盖已有文档。
     * 但被删除过的文档在 ES 里留有墓碑版本（current version 高于 0），external_gte 会拒绝，
     * 因此对 409 的条目再查一次 ES：确实不存在的用无条件 index 重建（无在线文档可覆盖），
     * 仍存在的才算真正的并发冲突。
     *
     * @return [成功写入数, 失败数]；成功数不能把 409/失败算进去，否则报告会虚报修复量
     */
    private static int[] writeMissing(EsHttpClient client, Connection conn, TableSpec spec, String schema,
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
        List<String> docIds = new ArrayList<String>(keys.size());
        List<String> docIndexes = new ArrayList<String>(keys.size());
        List<String> docBodies = new ArrayList<String>(keys.size());
        int written = 0;
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setFetchSize(2000);
            ps.setArray(1, (java.sql.Array) ("bigint".equals(pkType)
                    ? conn.createArrayOf("bigint", toLongArray(keys))
                    : conn.createArrayOf("varchar", keys.toArray(new String[0]))));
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
                    String body = Json.write(doc);
                    bulk.append("{\"index\":{\"_index\":\"").append(index).append("\",\"_id\":")
                            .append(Json.write(id)).append(",\"version\":0,\"version_type\":\"external_gte\"}}\n");
                    bulk.append(body).append('\n');
                    docIds.add(id);
                    docIndexes.add(index);
                    docBodies.add(body);
                    written++;
                }
            }
        }
        if (written == 0) {
            return new int[]{0, 0};
        }
        EsHttpClient.Response response = client.bulk(bulk.toString());
        if (!response.ok()) {
            throw new IllegalStateException("补写 bulk 失败: " + response.errorSummary());
        }
        EsHttpClient.BulkResult result = EsHttpClient.parseBulk(response.body());
        if (result.getParseError() != null || result.getItems().size() != written) {
            // 解析失败时 items 为空，会把「一条都没写」算成全部成功——这正是不能虚报的路径
            throw new IllegalStateException("补写 bulk 响应异常: " + (result.getParseError() == null
                    ? "items=" + result.getItems().size() + " 与提交 " + written + " 不一致"
                    : result.getParseError()));
        }
        int failedFirst = 0;
        int conflict = 0;
        List<Integer> conflicted = new ArrayList<Integer>();
        int pos = 0;
        for (EsHttpClient.BulkItemResult item : result.getItems()) {
            if (item.isVersionConflict()) {
                conflicted.add(pos);
            } else if (!item.isSuccess()) {
                failedFirst++;
            }
            pos++;
        }
        // 409 有两种完全不同的含义，必须分开：
        //   a) 在线写入抢先 → 文档真的在，算冲突，不能重复写；
        //   b) 墓碑版本冲突 → 文档被删过，ES 保留删除时的版本号（current version 1），
        //      而 repair 固定提交 version=0，external_gte 判定 0 < 1 直接拒绝。
        //      这种情况文档其实不存在，不重建就永远修不好（且会误报「已存在」）。
        // 判据只能是再查一次 ES：真不存在的，用无条件 index 重建（此时没有在线文档可覆盖）。
        int restored = 0;
        int retryFailed = 0;
        if (!conflicted.isEmpty()) {
            List<String> conflictedIds = new ArrayList<String>(conflicted.size());
            for (Integer p : conflicted) {
                conflictedIds.add(docIds.get(p));
            }
            Map<String, JsonNode> alive = fetchExisting(client, spec.indexPrefix() + "-*", conflictedIds, false);
            StringBuilder retry = new StringBuilder();
            int retryCount = 0;
            for (Integer p : conflicted) {
                if (alive.containsKey(docIds.get(p))) {
                    conflict++;
                    continue;
                }
                retry.append("{\"index\":{\"_index\":\"").append(docIndexes.get(p)).append("\",\"_id\":")
                        .append(Json.write(docIds.get(p))).append("}}\n");
                retry.append(docBodies.get(p)).append('\n');
                retryCount++;
            }
            if (retryCount > 0) {
                EsHttpClient.Response retryResponse = client.bulk(retry.toString());
                if (!retryResponse.ok()) {
                    throw new IllegalStateException("墓碑重建 bulk 失败: " + retryResponse.errorSummary());
                }
                EsHttpClient.BulkResult retryResult = EsHttpClient.parseBulk(retryResponse.body());
                if (retryResult.getParseError() != null || retryResult.getItems().size() != retryCount) {
                    throw new IllegalStateException("墓碑重建响应异常: items=" + retryResult.getItems().size()
                            + " 与提交 " + retryCount + " 不一致");
                }
                for (EsHttpClient.BulkItemResult item : retryResult.getItems()) {
                    if (item.isSuccess()) {
                        restored++;
                    } else {
                        retryFailed++;
                    }
                }
            }
        }
        int failed = failedFirst + retryFailed;
        int success = written - conflicted.size() - failedFirst + restored;
        LOG.info("补写完成: 读到 {} 条，新建 {}，墓碑重建 {}，已存在(409) {}，失败 {}",
                written, success - restored, restored, conflict, failed);
        return new int[]{success, failed};
    }

    /**
     * 删除 ES 多余文档。
     *
     * <p>三个必须的约束：
     * 1) bulk 的 item 级 `_index` 只接受**具体索引名**，通配表达式不会被展开（会 404），
     *    而 `_id` 里只有逻辑表名、算不出月份 → 改用 `_delete_by_query` 的 ids 查询跨索引删除；
     * 2) 复核必须走 `pk = ANY(?)` + 类型化数组：`setString` 查 bigint 列会直接抛
     *    `operator does not exist: bigint = character varying`（实测 pgjdbc 42.7.3），
     *    本库 9 张表里 prov/station/service/fee_enter 四张的主键就是 bigint；
     * 3) 复核命中只**跳过该条并计数**，不中止整批：CDC 在线写入时，「反向扫描 → 复核」
     *    之间新增的行会被判成「确实存在」，中止整批会让 repair 永远跑不完。
     */
    private static int deleteExtraDocs(EsHttpClient client, Connection conn, TableSpec spec, String schema,
                                       List<String> ids) throws Exception {
        String pkType = pkType(conn, schema, spec.physicalTable(), spec.keyColumn());
        String sql = "SELECT " + quote(spec.keyColumn()) + "::text FROM " + quote(schema) + "."
                + quote(spec.physicalTable()) + " WHERE " + quote(spec.keyColumn()) + " = ANY(?)";
        Set<String> stillExists = new LinkedHashSet<String>();
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setArray(1, (java.sql.Array) ("bigint".equals(pkType)
                    ? conn.createArrayOf("bigint", toLongArray(ids))
                    : conn.createArrayOf("varchar", ids.toArray(new String[0]))));
            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) {
                    stillExists.add(rs.getString(1));
                }
            }
        }
        List<String> rechecked = new ArrayList<String>();
        for (String key : ids) {
            if (stillExists.contains(key)) {
                // 扫描之后才写入的行：不是「多余」，跳过
                continue;
            }
            rechecked.add(spec.logicalName() + ":" + key);
        }
        if (stillExists.size() > 0) {
            LOG.warn("复核发现 {} 条在 DB 中确实存在（多为扫描后新增），已跳过不删", stillExists.size());
        }
        // 系统性误判保护：若大半「多余」其实都存在，说明 extraInEs 的判定口径出了问题
        // （主键类型/文本格式/schema），此时继续删就是数据销毁。宁可整批拒绝。
        if (ids.size() >= 10 && stillExists.size() * 2 > ids.size()) {
            throw new IllegalStateException("拒绝删除：复核命中 " + stillExists.size() + "/" + ids.size()
                    + " 条，超过半数，疑似 extraInEs 判定口径错误。整批已中止");
        }
        if (rechecked.isEmpty()) {
            return 0;
        }
        ObjectNode body = Json.newObject();
        ArrayNode values = body.putObject("query").putObject("ids").putArray("values");
        for (String id : rechecked) {
            values.add(id);
        }
        body.put("conflicts", "proceed");
        EsHttpClient.Response response = client.postJson(
                "/" + spec.indexPrefix() + "-*/_delete_by_query?refresh=true&ignore_unavailable=true",
                Json.write(body));
        if (!response.ok()) {
            throw new IllegalStateException("_delete_by_query 失败: " + response.errorSummary());
        }
        int deleted = Json.readTree(response.body()).path("deleted").asInt(0);
        LOG.info("删除多余文档 {} 条（提交 {} 条）", deleted, rechecked.size());
        return deleted;
    }

    // ==================================================================================
    // 工具
    // ==================================================================================

    static String rangeFilter(String timeField, Instant from, Instant to) {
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
                    return "varchar";
                }
            }
        }
        // 查不到就报错：静默降级成 varchar 会让 bigint 列走隐式转换（全表扫），
        // 更糟的是在 delete-extra 路径上把「存在」判成「多余」。
        throw new IllegalStateException("无法确定主键类型: " + schema + "." + table + "." + column);
    }

    static Instant parseInstant(String text, Instant defaultValue) {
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
            throw new IllegalArgumentException("无法解析时间: " + text
                    + "（支持 yyyy-MM-dd / yyyy-MM-dd HH:mm:ss / epoch millis）", e);
        }
    }

    private static String quote(String identifier) {
        return "\"" + identifier.replace("\"", "\"\"") + "\"";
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
        /** 各模式语义不同：count=行数(轨迹为去重 cid)、ids/repair=去重主键数、sample=抽样行数。 */
        private long dbCount;
        private long esCount;
        private long missingInEs;
        private long extraInEs;
        private long fieldMismatch;
        /** 主键为空、投影必然失败的行；单列出来，不计入一致率分母。 */
        private long unsyncable;
        private long elapsedMs;
        private boolean truncated;
        private long driftBuckets;
        private long driftDelta;
        /** 轨迹表：同一小时桶内「行数 − 去重 cid 数」之和。跨桶重复不计入（需 ids 模式判定）。 */
        private long duplicateKeys;
        private int repairedMissing;
        private int repairFailed;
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
                if (duplicateKeys > 0) {
                    map.put("duplicateKeys", duplicateKeys);
                }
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
            if ("sample".equals(mode) && !fieldDiffs.isEmpty()) {
                map.put("fieldDiffs", fieldDiffs);
            }
            if ("repair".equals(mode)) {
                map.put("beforeMissingInEs", beforeMissingInEs);
                map.put("beforeExtraInEs", beforeExtraInEs);
                map.put("repairedMissing", repairedMissing);
                map.put("repairFailed", repairFailed);
                map.put("deletedExtra", deletedExtra);
            }
            return map;
        }

        private static List<String> head(List<String> values, int n) {
            return values.size() <= n ? new ArrayList<String>(values) : new ArrayList<String>(values.subList(0, n));
        }
    }
}
