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
import com.ruoyi.flink.common.search.Opt2ProjectionSource;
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

    /** 默认模式下「文档已存在」被跳过的条数（409），与真正的错误分开统计。 */
    private static long skipped = 0L;
    /** 墓碑/版本冲突后抬版本重试成功的条数（只在结束时汇总打印，避免每批刷屏）。 */
    private static long retried = 0L;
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
        // 回填有两种语义，必须显式区分（详见 VersionPlanner 的注释）：
        //   默认 false：version=0 + external_gte，只补「ES 里还没有」的文档，绝不覆盖 —— 上线期与 capture 并行用；
        //   true（--overwrite）：按「当前 _version + 1」写，用于修复已存在的坏文档。
        boolean overwrite = Boolean.parseBoolean(opts.getOrDefault("overwrite", "false"));
        // 采样上限（0=不限）：对比测试/小窗口验证时只回填前 N 行，避免为几十万行以外的数据浪费时间
        long limit = Long.parseLong(opts.getOrDefault("limit", "0"));
        if (overwrite) {
            LOG.warn("已启用 --overwrite：将按「当前 _version+1」覆盖已存在文档。"
                    + "只能在停写窗口使用——与 capture/sync 并行跑会用旧快照盖掉更新的在线写入（§6.5）");
        }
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
                    long remaining = limit <= 0 ? 0 : limit - totalRows;
                    long[] stat = backfillChunk(client, spec, schema, jdbcUrl, user, password,
                            day, end, batch, dryRun, overwrite, errors, remaining);
                    totalRows += stat[0];
                    totalErrors += stat[1];
                    LOG.info("  {} [{}, {}) rows={} errors={}", spec.logicalName(), day, end, stat[0], stat[1]);
                    if (limit > 0 && totalRows >= limit) {
                        break;
                    }
                }
            }
        } finally {
            if (errors != null) {
                errors.close();
            }
        }
        LOG.info("回灌完成：rows={} errors={} skipped(已存在)={} retried(墓碑抬版本)={}",
                totalRows, totalErrors, skipped, retried);
        if (totalRows == 0) {
            // 空窗口是最容易误读的一种「成功」：rc=0、errors=0，但一行都没读。
            // 多半是 --from/--to 写错（--to 是开区间，且默认是「明天」）。
            LOG.warn("本次回灌一行都没读到（from={} to={} table={}）。--to 是开区间，请确认时间窗与表名",
                    from, to, tableName);
        }
        if (skipped > 0 && totalErrors == 0) {
            LOG.info("说明：默认模式只补 ES 里缺失的文档，已存在的 {} 条按版本规则跳过（不是失败）。"
                    + "要覆盖已存在文档请加 --overwrite（按当前 _version+1 重写）", skipped);
        }
        return totalErrors == 0 ? 0 : 2;
    }

    private static long[] backfillChunk(EsHttpClient client, TableSpec spec, String schema,
                                        String jdbcUrl, String user, String password,
                                        LocalDate from, LocalDate to, int batch, boolean dryRun,
                                        boolean overwrite, Writer errors, long limit) throws Exception {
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
        if (spec.colorCodeColumn() != null) {
            needed.add(spec.colorCodeColumn());
        }
        if ("trail".equals(spec.logicalName())) {
            // 首末点时间改为 Java 侧解码（见 SearchDocumentMapper#fillTrailCaptureTimes）：
            // SQL 里的 opt2_trailpoints_json 是 plpgsql 逐点解码，2.7ms/行，1M 行要 45 分钟。
            needed.add("trailpoints_bin");
        }
        for (String c : needed) {
            cols.append(quote(c)).append(',');
        }
        cols.setLength(cols.length() - 1);
        String sql = "SELECT " + cols + " FROM " + Opt2ProjectionSource.fromClause(spec, schema)
                + " WHERE " + quote(spec.timeColumn()) + " >= ? AND " + quote(spec.timeColumn()) + " < ?";
        if ("trail".equals(spec.logicalName())) {
            // 轨迹表按 cid 正常只有一行（幂等 upsert），但历史数据/跨月修订可能留下多行。
            // external_gte 下同版本可覆盖，bulk 又按请求顺序应用，所以必须让**最新那行排在最后**：
            // 按 extime 升序 → 后写的覆盖先写的，最终留下最新一行（§5.3）。
            sql += " ORDER BY " + quote(spec.keyColumn()) + ", " + quote(spec.timeColumn()) + " ASC";
        }
        long rows = 0;
        long failed = 0;
        List<String[]> buf = new ArrayList<String[]>();
        List<String> docs = new ArrayList<String>();
        int pending = 0;
        // 版本策略见 run() 的 --overwrite 说明：默认 0（只补缺失，绝不覆盖），
        // 修复模式按「当前 _version + 1」发号（保留原有版本域，不会把 CDC 的 LSN 版本永久压死）。
        VersionPlanner versions = new VersionPlanner(client, overwrite);

        try (Connection conn = DriverManager.getConnection(jdbcUrl, user, password)) {
            conn.setAutoCommit(false);
            try (PreparedStatement ps = conn.prepareStatement(sql)) {
                ps.setFetchSize(2000);
                ps.setTimestamp(1, Timestamp.valueOf(from.atStartOfDay()));
                ps.setTimestamp(2, Timestamp.valueOf(to.atStartOfDay()));
                try (ResultSet rs = ps.executeQuery()) {
                    ResultSetMetaData md = rs.getMetaData();
                    int columns = md.getColumnCount();
                    while (rs.next() && (limit <= 0 || rows < limit)) {
                        rows++;
                        Map<String, Object> row = new LinkedHashMap<String, Object>();
                        for (int i = 1; i <= columns; i++) {
                            row.put(md.getColumnLabel(i), rs.getObject(i));
                        }
                        if ("trail".equals(spec.logicalName())) {
                            SearchDocumentMapper.fillTrailCaptureTimes(row);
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
                        // 先攒「索引/ID/文档」，到批边界再统一取版本、拼 bulk：
                        // 修复模式要按批 mget 当前版本，逐条 mget 会把回填拖慢一个数量级。
                        buf.add(new String[]{index, id});
                        docs.add(Json.write(doc));
                        pending++;
                        if (pending >= batch) {
                            failed += writeBatch(client, versions, buf, docs, errors);
                            buf.clear();
                            docs.clear();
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
            failed += writeBatch(client, versions, buf, docs, errors);
        }
        return new long[]{rows, failed};
    }

    /**
     * 攒够一批后：取版本 → 拼 bulk → 发送。
     * 修复模式在这里做一次 `_mget`（批大小个 id，一次请求），默认模式不发请求。
     */
    private static int writeBatch(EsHttpClient client, VersionPlanner versions,
                                  List<String[]> buf, List<String> docs, Writer errors) throws Exception {
        versions.prefetch(buf);
        List<Integer> pending = new ArrayList<Integer>(buf.size());
        for (int i = 0; i < buf.size(); i++) {
            pending.add(Integer.valueOf(i));
        }
        int failed = 0;
        // 墓碑重试：ES 删除文档后只在段里留 tombstone，_mget 对墓碑返回 found=false，
        // 于是「当前+1」会退化成 1，写入继续 409 —— 也就是说「先删再回灌」永远修不好。
        // 墓碑的真实版本只出现在 409 的 reason 里（current version [N]），所以只能「撞一次再抬版本」。
        for (int round = 0; round < 4 && !pending.isEmpty(); round++) {
            StringBuilder bulk = new StringBuilder(pending.size() * 400);
            for (Integer idx : pending) {
                String index = buf.get(idx)[0];
                String id = buf.get(idx)[1];
                bulk.append("{\"index\":{\"_index\":\"").append(index).append("\",\"_id\":\"")
                        .append(escape(id)).append("\",\"version\":").append(versions.versionOf(index, id))
                        .append(",\"version_type\":\"external_gte\"}}\n");
                bulk.append(docs.get(idx)).append('\n');
            }
            EsHttpClient.BulkResult result = send(client, bulk, versions.overwrite);
            List<Integer> retry = new ArrayList<Integer>();
            List<EsHttpClient.BulkItemResult> items = result.getItems();
            for (int k = 0; k < pending.size(); k++) {
                int idx = pending.get(k).intValue();
                EsHttpClient.BulkItemResult item = k < items.size() ? items.get(k) : null;
                if (item == null) {
                    failed++;
                    continue;
                }
                if (item.isSuccess()) {
                    continue;
                }
                if (item.isVersionConflict()) {
                    long current = currentVersionOf(item, versions.versionOf(buf.get(idx)[0], buf.get(idx)[1]));
                    if (versions.overwrite) {
                        // 抬到「墓碑/在线写入的真实版本 + 1」后重发
                        versions.remember(buf.get(idx)[0], buf.get(idx)[1], current);
                        retry.add(Integer.valueOf(idx));
                        retried++;
                    } else {
                        // 默认模式写 version=0：文档（或墓碑）已存在 → 409 是预期，只补缺失，不算失败
                        skipped++;
                    }
                    continue;
                }
                failed++;
                errors.write(Json.write(item) + "\n");
            }
            pending = retry;
        }
        // 4 轮后仍冲突：真实失败，必须让调用方看到
        for (Integer idx : pending) {
            failed++;
            errors.write("{\"reason\":\"version conflict after retries\",\"id\":\""
                    + escape(buf.get(idx)[1]) + "\"}\n");
        }
        return failed;
    }

    /**
     * 从 409 的 reason 里取出真实当前版本：{@code version conflict, current version [7] is higher ...}。
     * 解析失败时退回调用方给的兜底值——宁可多试一轮，也不要静默当作成功。
     */
    private static long currentVersionOf(EsHttpClient.BulkItemResult item, long fallback) {
        String reason = item.getErrorReason();
        if (reason != null) {
            int start = reason.indexOf("current version [");
            if (start >= 0) {
                int from = start + "current version [".length();
                int to = reason.indexOf(']', from);
                if (to > from) {
                    try {
                        return Long.parseLong(reason.substring(from, to).trim());
                    } catch (NumberFormatException ignored) {
                        // 落到兜底
                    }
                }
            }
        }
        return fallback;
    }

    /** 发送一批 bulk，429/5xx 整批退避重试；返回可解析的 BulkResult。 */
    private static EsHttpClient.BulkResult send(EsHttpClient client, StringBuilder bulk, boolean overwrite)
            throws Exception {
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
            EsHttpClient.BulkResult result = EsHttpClient.parseBulk(r.body());
            if (result.getParseError() != null) {
                throw new IllegalStateException("bulk 响应无法解析: " + result.getParseError());
            }
            boolean retryable = false;
            for (EsHttpClient.BulkItemResult item : result.getItems()) {
                retryable = retryable || item.isRetryable();
            }
            if (!retryable) {
                return result;
            }
            LOG.warn("bulk 含可重试失败项，{}ms 后整批重试 {}/5", backoff, attempt);
            Thread.sleep(backoff);
            backoff = Math.min(backoff * 2, 8000L);
        }
        throw new IllegalStateException("bulk 重试 5 次仍失败（429/5xx），请降低 --batch 或错峰重跑");
    }

    /**
     * 版本号规划：回填有**两种语义**，必须分开，否则一定出事。
     *
     * <p>**默认（`--overwrite=false`）**：`version=0 + external_gte`。
     * ES 只接受「版本 ≥ 当前」的写入，0 永远小于已有文档的版本 → 只对**不存在的文档**生效。
     * 这正是「上线期与 capture 并行回填」需要的：回填不可能用旧快照覆盖刚写进去的新值（§6.5）。
     * 代价：它修不了已存在的文档（这正是修复场景需要下面那种模式的原因）。
     *
     * <p>**修复（`--overwrite=true`）**：先用 `_mget` 读当前 `_version`，再写 `当前+1`。
     * 为什么不用「从 outbox 的 version 序列取一个 1e14 的大号」——那是 v0.3.5 第一版的错误做法：
     * CDC 腿的 `sourceSeq` 是 WAL LSN（~3.5e11 量级），回填 fee/flow 后所有后续在线事件的版本都比 1e14 小，
     * 会被 external_gte 永久拒掉（要追平得等 100TB WAL）。「当前+1」保留原有版本域，
     * 既能覆盖目标文档，又不会把在线事件挡在门外。
     *
     * <p>修复模式仍是「尽力」语义：如果在我们 mget 之后有更新的在线写入落地，写入会 409，
     * 计为失败并落 error-file——**看得见的失败**，不是静默空操作。
     */
    private static final class VersionPlanner {
        private final EsHttpClient client;
        private final boolean overwrite;
        /** 本批「索引/ID → 当前版本」，由 prefetch 填充，避免逐条 mget。 */
        private final Map<String, Long> current = new java.util.HashMap<String, Long>();

        VersionPlanner(EsHttpClient client, boolean overwrite) {
            this.client = client;
            this.overwrite = overwrite;
        }

        /** 默认模式恒返回 0；修复模式按批 mget 当前版本，返回「当前+1」（不存在则 1）。 */
        long versionOf(String index, String id) {
            if (!overwrite) {
                return 0L;
            }
            Long v = current.get(index + "/" + id);
            return v == null ? 1L : v.longValue() + 1L;
        }

        /** 记录一次「真实当前版本」，供墓碑重试抬版本用。 */
        void remember(String index, String id, long version) {
            current.put(index + "/" + id, Long.valueOf(version));
        }

        /** 一批文档写之前刷新它们的当前版本（修复模式才发请求）。 */
        void prefetch(List<String[]> docs) throws Exception {
            // 每批先清空：960 万行全量修复时，缓存不清会一路涨到 OOM
            current.clear();
            if (!overwrite || docs.isEmpty()) {
                return;
            }
            StringBuilder body = new StringBuilder("{\"docs\":[");
            for (int i = 0; i < docs.size(); i++) {
                if (i > 0) {
                    body.append(',');
                }
                body.append("{\"_index\":\"").append(docs.get(i)[0]).append("\",\"_id\":\"")
                        .append(escape(docs.get(i)[1])).append("\",\"_source\":false}");
            }
            body.append("]}");
            EsHttpClient.Response r = client.postJson("/_mget", body.toString());
            if (!r.ok()) {
                throw new IllegalStateException("_mget 取当前版本失败: " + r.errorSummary());
            }
            Map<String, Object> root = Json.mapper().readValue(r.body(), Map.class);
            Object docsNode = root.get("docs");
            if (!(docsNode instanceof List)) {
                throw new IllegalStateException("_mget 响应缺少 docs[]");
            }
            int i = 0;
            for (Object node : (List<?>) docsNode) {
                if (i >= docs.size()) {
                    break;
                }
                String key = docs.get(i)[0] + "/" + docs.get(i)[1];
                i++;
                if (!(node instanceof Map)) {
                    continue;
                }
                Map<?, ?> doc = (Map<?, ?>) node;
                Object version = doc.get("_version");
                if (Boolean.TRUE.equals(doc.get("found")) && version instanceof Number) {
                    current.put(key, ((Number) version).longValue());
                } else {
                    current.remove(key);
                }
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
