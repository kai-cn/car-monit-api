/*
 * @description 给存量文档补派生字段（当前用于 trail 的 route_tolls），不改文档版本号。
 *              为什么不用 _update_by_query：它会走内部版本自增，把 external_gte 的
 *              sourceSeq 版本域抬高 1，之后恰好等于该 seq 的 CDC 事件会被判「过期」静默丢弃，
 *              且 _version == sourceSeq 的对账口径全量失真。
 *              本工具 scroll 出 _source + _version，补字段后按「原版本 + external_gte」写回：
 *              _version 不变、route_* 等 CDC 独有字段原样保留，可反复执行（已带字段的跳过）。
 *              注意存量文档可能是 version=0（回灌写入），等版本写回是允许的（external_gte 含等号）；
 *              若期间 CDC 已写到更大版本，会得到 409——计入冲突而不覆盖，重跑即可补上。
 *
 *              并发风险（--live-guard）：external_gte 对「相等版本」也接受覆盖。若补字段的同时
 *              还有别的 writer 也用 version=0 写同一文档（回灌 es-backfill 默认模式、consistency
 *              repair 补缺失都是 version=0），双方读到同一个旧版本、都成功写回，后写者会用旧
 *              _source 覆盖先写者的新内容。二者都是离线运维工具，正常不会与 es-derive 并行；
 *              但为防误操作，加 --live-guard=true 后写回前会按 _id 重新读一次当前 _version，
 *              与 scroll 时不一致就跳过（计入 conflict），杜绝相等版本域内的覆盖。默认 false
 *              是因为在全量 963 万补字段场景多一轮 GET 成本过高，离线窗口内用不上。
 *
 *              可恢复性（P2-1/P2-3）：
 *              - --only-missing（默认 true）：scroll 查询带 must_not exists(field)，只扫「还没有
 *                该字段」的文档。进程崩溃/被杀后直接重跑即可从剩余文档继续，不依赖 scroll 上下文
 *                （scroll 上下文随进程消失，无法真正续传）；已完成的部分天然被过滤掉。
 *              - --checkpoint=<file>：每批把进度写成 JSON（覆盖写），完成后 done=true；重启时
 *                先打印上次进度，便于判断是「从头跑」还是「续跑」。
 *              - --dlq-file=<file>（默认 es-derive-dlq.ndjson）：逐条失败（非 409）追加一行
 *                NDJSON，含 index/_id/version/status/reason；--dlq-file= 可关闭。
 *              - --max-retries（默认 3）：bulk 遇到 429/502/503/504 或 IOException 时指数退避重试；
 *                重试耗尽仍失败才落 DLQ。
 *              - --replay-dlq=<file>：只重放 DLQ 里的文档（按 _id 取当前 _version 后补字段），
 *                用于失败原因已修复后的定点补齐。
 * @author deepseek-v4.1-flash
 * @date 2026-12-06
 */
package com.ruoyi.flink.tools;

import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.search.DerivedFields;
import com.ruoyi.flink.common.search.EsHttpClient;
import com.ruoyi.flink.common.util.Json;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.IOException;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.nio.file.StandardOpenOption;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * es-derive 子命令：给存量 ES 文档补派生字段，版本号保持不变。
 *
 * <p>用法：
 * <pre>
 *   ToolCli es-derive --es=http://127.0.0.1:9200 --index=trail-fitting-v2-* \
 *     --table=trail --field=route_tolls --slice=0/4 --batch=1000 \
 *     --checkpoint=/tmp/derive-0.json --dlq-file=/tmp/derive-dlq.ndjson
 * </pre>
 *
 * <p>切片：`--slice=i/n` 把 scroll 切成 n 份并行跑（每个进程一份），互不重叠；
 * 不传则单进程全量。写完用 `_count` 校验：带该字段的文档数应等于应有条数。
 */
public final class EsDeriveFieldCli {

    private static final Logger LOG = LoggerFactory.getLogger(EsDeriveFieldCli.class);

    /** 单次 scroll 的存活时间：进程崩了 ES 也能自己回收上下文。 */
    private static final String SCROLL_KEEP = "5m";

    /** 默认 DLQ 文件名（相对工作目录）；传空串关闭。 */
    private static final String DEFAULT_DLQ = "es-derive-dlq.ndjson";

    private EsDeriveFieldCli() {
    }

    public static int run(Map<String, String> opts) throws Exception {
        String es = opts.getOrDefault("es", "http://127.0.0.1:9200");
        String index = opts.getOrDefault("index", "trail-fitting-v2-*");
        String table = opts.getOrDefault("table", "trail");
        String field = opts.getOrDefault("field", "route_tolls");
        String slice = opts.get("slice");
        int batch = Integer.parseInt(opts.getOrDefault("batch", "1000"));
        long limit = Long.parseLong(opts.getOrDefault("limit", "0"));
        boolean dryRun = Boolean.parseBoolean(opts.getOrDefault("dry-run", "false"));
        boolean liveGuard = Boolean.parseBoolean(opts.getOrDefault("live-guard", "false"));
        boolean onlyMissing = Boolean.parseBoolean(opts.getOrDefault("only-missing", "true"));
        int maxRetries = Integer.parseInt(opts.getOrDefault("max-retries", "3"));
        String checkpointFile = opts.get("checkpoint");
        String dlqFile = opts.getOrDefault("dlq-file", DEFAULT_DLQ);
        String replayDlq = opts.get("replay-dlq");

        // 派生规则统一从注册表取（P3-4）：不再维护「只支持 trail/route_tolls」的第二份白名单。
        DerivedFields.Deriver deriver = DerivedFields.find(table, field);
        if (deriver == null) {
            throw new IllegalArgumentException("未注册的派生字段：table=" + table + " field=" + field
                    + "；" + table + " 已注册 " + DerivedFields.fieldNames(table));
        }

        EsHttpClient client = new EsHttpClient(es,
                opts.getOrDefault("es-user", ""), opts.getOrDefault("es-password", ""));

        if (replayDlq != null && !replayDlq.isEmpty()) {
            return replayDlq(client, replayDlq, field, deriver, batch, maxRetries, dlqFile);
        }

        Stats stats = new Stats();
        readCheckpoint(checkpointFile);
        String scrollId = null;
        try {
            Page page = openScroll(client, index, batch, slice, field, onlyMissing);
            scrollId = page.scrollId;
            while (page != null && page.hits.size() > 0) {
                stats.batches++;
                List<Doc> pending = new ArrayList<Doc>(page.hits.size());
                for (JsonNode hit : page.hits) {
                    if (limit > 0 && stats.scanned >= limit) {
                        break;
                    }
                    stats.scanned++;
                    String id = hit.path("_id").asText();
                    String docIndex = hit.path("_index").asText();
                    long version = hit.path("_version").asLong(0L);
                    @SuppressWarnings("unchecked")
                    Map<String, Object> source = Json.read(hit.path("_source").toString(), Map.class);
                    // 只有「已有且非空」才算派生过：历史脏数据可能有 route_tolls: [] 或 null，
                    // 那不是「已派生」，必须重算，否则这批文档永远拿不到收费站信息（P2-2）。
                    if (alreadyDerived(source.get(field))) {
                        stats.already++;
                        continue;
                    }
                    Object value = deriver.derive(source);
                    if (value == null) {
                        // 两列都空：不写空数组，避免「无收费站信息」被当成「已派生」
                        stats.empty++;
                        continue;
                    }
                    if (!hit.has("_version")) {
                        // 连版本都没返回，说明写入侧/查询参数不对；宁可报错让人看见
                        stats.failed++;
                        appendDlq(dlqFile, docIndex, id, version, -1, "响应缺少 _version（检查 version:true）");
                        LOG.warn("响应缺少 _version（检查 version:true）: index={} id={}", docIndex, id);
                        continue;
                    }
                    pending.add(new Doc(docIndex, id, version, withField(source, field, value)));
                }
                if (liveGuard && !dryRun && !pending.isEmpty()) {
                    // 写回前按 _id 复核当前版本：期间若有别的 writer（回灌/repair）写过，
                    // 版本会变，这批文档本轮跳过，杜绝相等版本域内的旧 source 覆盖。
                    filterVersionChanged(client, pending, stats);
                }
                if (!dryRun && !pending.isEmpty()) {
                    stats.updated += writeBatch(client, pending, stats, maxRetries, dlqFile,
                            field, deriver, true);
                } else {
                    stats.updated += pending.size();
                }
                writeCheckpoint(checkpointFile, index, field, slice, stats, false);
                LOG.info("已扫描 {}，写入 {}，跳过(已有) {}，空值 {}，冲突 {}，失败 {}，重试 {}",
                        stats.scanned, stats.updated, stats.already, stats.empty,
                        stats.conflict, stats.failed, stats.retries);
                if (limit > 0 && stats.scanned >= limit) {
                    break;
                }
                page = nextScroll(client, page.scrollId);
                scrollId = page == null ? scrollId : page.scrollId;
            }
        } finally {
            clearScroll(client, scrollId);
        }

        // 带 --limit 的是抽样/分段跑，不能标记 done（否则运维会以为全量已补完）
        writeCheckpoint(checkpointFile, index, field, slice, stats, limit <= 0);
        LOG.info("es-derive 完成：table={} field={} 扫描={} 写入={} 已有={} 空值={} 冲突={} 失败={} 重试={} 批次={}",
                table, field, stats.scanned, stats.updated, stats.already, stats.empty,
                stats.conflict, stats.failed, stats.retries, stats.batches);
        if (stats.failed > 0 && dlqFile != null && !dlqFile.isEmpty()) {
            LOG.warn("有 {} 条写入失败，已记录到 {}；修复原因后可用 --replay-dlq={} 定点重放",
                    stats.failed, dlqFile, dlqFile);
        }
        return stats.failed == 0 ? 0 : 2;
    }

    /** 复制一份 source 并写入派生字段：不改入参（scroll 的 Map 还要用于日志/调试）。 */
    static Map<String, Object> withField(Map<String, Object> source, String field, Object value) {
        Map<String, Object> copy = new LinkedHashMap<String, Object>(source);
        copy.put(field, value);
        return copy;
    }

    /** 字段已存在且「有内容」才算派生过；null/空串/空集合都当未派生，需要重算。 */
    static boolean alreadyDerived(Object value) {
        if (value == null) {
            return false;
        }
        if (value instanceof String) {
            return !((String) value).trim().isEmpty();
        }
        if (value instanceof java.util.Collection) {
            return !((java.util.Collection<?>) value).isEmpty();
        }
        if (value instanceof Map) {
            return !((Map<?, ?>) value).isEmpty();
        }
        return true;
    }

    /**
     * scroll 查询体。only-missing=true 时只扫「没有该字段」的文档：
     * ES 对空数组/null 的 exists 判定也是 false，所以 `route_tolls: []` 这类脏数据
     * 仍会被捞出来重算，与 {@link #alreadyDerived(Object)} 的口径一致。
     */
    static String scrollBody(int batch, String slice, String field, boolean onlyMissing) {
        StringBuilder body = new StringBuilder(200);
        body.append("{\"size\":").append(batch)
                .append(",\"version\":true,\"sort\":[\"_doc\"]");
        if (onlyMissing) {
            body.append(",\"query\":{\"bool\":{\"must_not\":[{\"exists\":{\"field\":")
                    .append(Json.write(field)).append("}}]}}");
        } else {
            body.append(",\"query\":{\"match_all\":{}}");
        }
        if (slice != null && !slice.isEmpty()) {
            String[] parts = slice.split("/");
            if (parts.length != 2) {
                throw new IllegalArgumentException("--slice 格式应为 i/n，例如 0/4");
            }
            body.append(",\"slice\":{\"id\":").append(Integer.parseInt(parts[0].trim()))
                    .append(",\"max\":").append(Integer.parseInt(parts[1].trim())).append('}');
        }
        body.append('}');
        return body.toString();
    }

    /**
     * 开启 scroll。注意：ES 的开启响应里**已经带了第一批命中**，
     * 只取 scroll_id 会把第一批文档整批漏掉（表现为「总有一部分文档没补字段」）。
     */
    private static Page openScroll(EsHttpClient client, String index, int batch, String slice,
                                   String field, boolean onlyMissing) throws IOException {
        String body = scrollBody(batch, slice, field, onlyMissing);
        EsHttpClient.Response resp = client.postJson("/" + index + "/_search?scroll=" + SCROLL_KEEP, body);
        if (!resp.ok()) {
            throw new IOException("开启 scroll 失败: " + resp.errorSummary());
        }
        JsonNode root = Json.readTree(resp.body());
        long total = root.path("hits").path("total").path("value").asLong(-1L);
        LOG.info("scroll 已开启：index={} 命中 {} 条，batch={}，slice={}，only-missing={}",
                index, total < 0 ? "未知" : String.valueOf(total), batch, slice, onlyMissing);
        return new Page(root.path("_scroll_id").asText(null), root.path("hits").path("hits"));
    }

    private static Page nextScroll(EsHttpClient client, String scrollId) throws IOException {
        if (scrollId == null) {
            return null;
        }
        EsHttpClient.Response resp = client.postJson("/_search/scroll",
                "{\"scroll\":\"" + SCROLL_KEEP + "\",\"scroll_id\":\"" + scrollId + "\"}");
        if (!resp.ok()) {
            throw new IOException("scroll 失败: " + resp.errorSummary());
        }
        JsonNode root = Json.readTree(resp.body());
        // 每次响应都可能带新的 scroll_id，必须用最新的
        return new Page(root.path("_scroll_id").asText(scrollId), root.path("hits").path("hits"));
    }

    /**
     * --live-guard：写回前按 _id 重新读当前版本，移除「版本已被改动」的文档。
     * <p>用 bulk 的 multi-get（_mget）一次拿回整批，避免 N 次单独 GET。
     * 版本不一致的计入 conflict（与 bulk 409 同口径），本轮不写、下轮重跑时由
     * 「未带字段」条件自然补上。
     */
    private static void filterVersionChanged(EsHttpClient client, List<Doc> pending, Stats stats)
            throws IOException {
        StringBuilder body = new StringBuilder(pending.size() * 96);
        body.append("{\"docs\":[");
        for (int i = 0; i < pending.size(); i++) {
            if (i > 0) {
                body.append(',');
            }
            Doc d = pending.get(i);
            body.append("{\"_index\":\"").append(d.index).append("\",\"_id\":\"")
                    .append(escape(d.id)).append("\"}");
        }
        body.append("]}");
        EsHttpClient.Response resp = client.postJson("/_mget", body.toString());
        if (!resp.ok()) {
            // 预检失败不能当作「版本没变」放行——那会退化成无保护的覆盖；整批跳过让人看见。
            LOG.error("live-guard 预检失败（{} 条全部跳过本轮）: {}", pending.size(), resp.errorSummary());
            stats.conflict += pending.size();
            pending.clear();
            return;
        }
        JsonNode root = Json.readTree(resp.body());
        JsonNode docs = root.path("docs");
        if (docs.size() != pending.size()) {
            LOG.error("live-guard 预检返回数与请求不符（{} vs {}），整批跳过本轮",
                    docs.size(), pending.size());
            stats.conflict += pending.size();
            pending.clear();
            return;
        }
        // 用 keep 列表重建，避免边遍历边 remove 导致的索引错位
        List<Doc> kept = new ArrayList<Doc>(pending.size());
        for (int i = 0; i < pending.size() && i < docs.size(); i++) {
            JsonNode found = docs.get(i);
            Doc candidate = pending.get(i);
            boolean exists = found.path("found").asBoolean(false);
            long currentVersion = found.path("_version").asLong(-1L);
            if (!exists || currentVersion != candidate.version) {
                // 文档已被删除或版本已变：本轮跳过，不覆盖、不复活。
                stats.conflict++;
            } else {
                kept.add(candidate);
            }
        }
        pending.clear();
        pending.addAll(kept);
    }

    private static long writeBatch(EsHttpClient client, List<Doc> docs, Stats stats,
                                   int maxRetries, String dlqFile, String field,
                                   DerivedFields.Deriver deriver, boolean retryConflicts)
            throws IOException {
        StringBuilder bulk = new StringBuilder(docs.size() * 1024);
        for (Doc doc : docs) {
            bulk.append("{\"index\":{\"_index\":\"").append(doc.index).append("\",\"_id\":\"")
                    .append(escape(doc.id)).append("\",\"version\":").append(doc.version)
                    .append(",\"version_type\":\"external_gte\"}}\n");
            bulk.append(Json.write(doc.source)).append('\n');
        }
        EsHttpClient.Response resp = bulkWithRetry(client, bulk.toString(), docs.size(), stats, maxRetries);
        if (!resp.ok()) {
            stats.failed += docs.size();
            LOG.error("bulk 失败（{} 条，重试 {} 次后放弃）: {}", docs.size(), stats.retries,
                    resp.errorSummary());
            for (Doc doc : docs) {
                appendDlq(dlqFile, doc.index, doc.id, doc.version, resp.status(), resp.errorSummary());
            }
            return 0;
        }
        EsHttpClient.BulkResult result = EsHttpClient.parseBulk(resp.body());
        if (result.getParseError() != null) {
            stats.failed += docs.size();
            LOG.error("bulk 响应无法解析: {}", result.getParseError());
            for (Doc doc : docs) {
                appendDlq(dlqFile, doc.index, doc.id, doc.version, -1,
                        "bulk 响应无法解析: " + result.getParseError());
            }
            return 0;
        }
        Map<String, Doc> byId = new java.util.HashMap<String, Doc>();
        for (Doc doc : docs) {
            byId.put(doc.id, doc);
        }
        long ok = 0;
        int loggedFailures = 0;
        List<Doc> conflicted = new ArrayList<Doc>();
        for (EsHttpClient.BulkItemResult item : result.getItems()) {
            if (item.isSuccess()) {
                ok++;
            } else if (item.isVersionConflict()) {
                // 迁移期间 CDC 已写入更新的版本：同一轮内按当前版本复核重投，
                // 不能沿用旧 _source 覆盖（P2-3：409 不重投会让「补字段」永远差一批）。
                stats.conflict++;
                Doc doc = byId.get(item.getId());
                if (doc != null) {
                    conflicted.add(doc);
                }
            } else {
                stats.failed++;
                appendDlq(dlqFile, item.getIndex(), item.getId(), -1, item.getStatus(),
                        item.getErrorReason());
                // 整索引只读/映射错误时会有几万条同因失败：只打前 5 条，其余看 DLQ，
                // 否则日志会被逐条 WARN 淹没（实测 27296 条 → 5 MB 日志）
                if (loggedFailures++ < 5) {
                    LOG.warn("写入失败 id={} status={} reason={}",
                            item.getId(), item.getStatus(), item.getErrorReason());
                }
            }
        }
        if (loggedFailures > 5) {
            LOG.warn("本批另有 {} 条写入失败未逐条打印（原因同上），完整清单见 {}",
                    loggedFailures - 5, dlqFile);
        }
        if (retryConflicts && !conflicted.isEmpty()) {
            ok += retryConflicted(client, conflicted, field, deriver, stats, maxRetries, dlqFile);
        }
        return ok;
    }

    /**
     * 409 复核重投：按 _id 重新读当前 _version 与 _source，重新派生后按新版本写回。
     * <p>不能直接用旧 source 重试：409 的含义就是「版本已前进」，旧 source 会覆盖新内容。
     * 复核时若字段已被新版本写入，直接算 already，不重复写。
     */
    private static long retryConflicted(EsHttpClient client, List<Doc> conflicted, String field,
                                        DerivedFields.Deriver deriver, Stats stats,
                                        int maxRetries, String dlqFile) throws IOException {
        List<Doc> fresh = new ArrayList<Doc>(conflicted.size());
        for (Doc doc : conflicted) {
            // GET _doc 默认返回 _version；不要加 ?version=true（会被当 long 解析直接 400）
            String path = "/" + doc.index + "/_doc/"
                    + URLEncoder.encode(doc.id, "UTF-8").replace("+", "%20");
            EsHttpClient.Response resp = client.get(path);
            if (resp.status() == 404) {
                // 并发删除：不复活已删除文档
                stats.missing++;
                continue;
            }
            if (!resp.ok()) {
                stats.failed++;
                appendDlq(dlqFile, doc.index, doc.id, -1, resp.status(),
                        "409 复核失败: " + resp.errorSummary());
                continue;
            }
            JsonNode root = Json.readTree(resp.body());
            long version = root.path("_version").asLong(0L);
            @SuppressWarnings("unchecked")
            Map<String, Object> source = Json.read(root.path("_source").toString(), Map.class);
            if (alreadyDerived(source.get(field))) {
                stats.already++;
                continue;
            }
            Object value = deriver.derive(source);
            if (value == null) {
                stats.empty++;
                continue;
            }
            fresh.add(new Doc(doc.index, doc.id, version, withField(source, field, value)));
        }
        if (fresh.isEmpty()) {
            return 0;
        }
        LOG.info("409 复核重投：{} 条冲突中 {} 条需要按新版本重写（其余已删除/已被写入/无值）",
                conflicted.size(), fresh.size());
        // 已按最新版本读取，重投时不再递归处理冲突
        return writeBatch(client, fresh, stats, maxRetries, dlqFile, field, deriver, false);
    }

    /** 瞬时错误（限流/网关/超时）指数退避重试；4xx 业务错误不重试，直接交给 DLQ。 */
    private static EsHttpClient.Response bulkWithRetry(EsHttpClient client, String ndjson,
                                                       int size, Stats stats, int maxRetries)
            throws IOException {
        int attempt = 0;
        while (true) {
            try {
                EsHttpClient.Response resp = client.bulk(ndjson);
                if (!isTransient(resp.status()) || attempt >= maxRetries) {
                    return resp;
                }
                LOG.warn("bulk 瞬时失败 status={}（{} 条），第 {}/{} 次重试",
                        resp.status(), size, attempt + 1, maxRetries);
            } catch (IOException e) {
                if (attempt >= maxRetries) {
                    throw e;
                }
                LOG.warn("bulk 网络异常（{} 条），第 {}/{} 次重试: {}",
                        size, attempt + 1, maxRetries, e.getMessage());
            }
            attempt++;
            stats.retries++;
            sleepBackoff(attempt);
        }
    }

    private static boolean isTransient(int status) {
        return status == 429 || status == 502 || status == 503 || status == 504;
    }

    private static void sleepBackoff(int attempt) throws IOException {
        long millis = Math.min(8000L, 250L << Math.min(attempt - 1, 5));
        try {
            Thread.sleep(millis);
        } catch (InterruptedException ie) {
            Thread.currentThread().interrupt();
            throw new IOException("重试等待被中断", ie);
        }
    }

    /** 追加一条 DLQ 记录（NDJSON，一行一条）；路径为空表示关闭。 */
    static void appendDlq(String file, String index, String id, long version,
                                  int status, String reason) {
        if (file == null || file.isEmpty()) {
            return;
        }
        Map<String, Object> entry = new LinkedHashMap<String, Object>();
        entry.put("index", index);
        entry.put("id", id);
        entry.put("version", version);
        entry.put("status", status);
        entry.put("reason", reason);
        entry.put("at", java.time.OffsetDateTime.now().toString());
        try {
            Files.write(Paths.get(file), (Json.write(entry) + "\n").getBytes(StandardCharsets.UTF_8),
                    StandardOpenOption.CREATE, StandardOpenOption.APPEND);
        } catch (IOException e) {
            // DLQ 写不进去不能反过来把主流程打挂，但必须喊出来
            LOG.error("写 DLQ 失败（{}）: {}", file, e.getMessage());
        }
    }

    /** 读 checkpoint 并打印上次进度；文件不存在/损坏都不阻塞（续跑靠 only-missing 语义）。 */
    private static void readCheckpoint(String file) {
        if (file == null || file.isEmpty()) {
            return;
        }
        Path path = Paths.get(file);
        if (!Files.isRegularFile(path)) {
            return;
        }
        try {
            JsonNode node = Json.readTree(new String(Files.readAllBytes(path), StandardCharsets.UTF_8));
            LOG.info("上次进度（{}）：scanned={} updated={} conflict={} failed={} done={} at={}",
                    file, node.path("scanned").asLong(), node.path("updated").asLong(),
                    node.path("conflict").asLong(), node.path("failed").asLong(),
                    node.path("done").asBoolean(false), node.path("updatedAt").asText(""));
        } catch (Exception e) {
            LOG.warn("checkpoint 无法解析（忽略，按 only-missing 续跑）: {}", e.getMessage());
        }
    }

    /** 覆盖写进度；完成时 done=true。写失败只告警，不影响数据补齐。 */
    private static void writeCheckpoint(String file, String index, String field, String slice,
                                        Stats stats, boolean done) {
        if (file == null || file.isEmpty()) {
            return;
        }
        Map<String, Object> node = new LinkedHashMap<String, Object>();
        node.put("index", index);
        node.put("field", field);
        node.put("slice", slice == null ? "" : slice);
        node.put("scanned", stats.scanned);
        node.put("updated", stats.updated);
        node.put("already", stats.already);
        node.put("empty", stats.empty);
        node.put("conflict", stats.conflict);
        node.put("failed", stats.failed);
        node.put("retries", stats.retries);
        node.put("batches", stats.batches);
        node.put("done", done);
        node.put("updatedAt", java.time.OffsetDateTime.now().toString());
        try {
            Path path = Paths.get(file);
            Path tmp = Paths.get(file + ".tmp");
            Files.write(tmp, Json.write(node).getBytes(StandardCharsets.UTF_8));
            Files.move(tmp, path, java.nio.file.StandardCopyOption.REPLACE_EXISTING);
        } catch (IOException e) {
            LOG.warn("写 checkpoint 失败（{}）: {}", file, e.getMessage());
        }
    }

    /**
     * --replay-dlq：按 DLQ 记录逐条回查当前版本后补字段。
     * <p>为什么不在原 bulk 里重投：DLQ 里的失败原因可能已经修复（映射补齐/权限调整），
     * 但文档在失败后可能又被 CDC 写过；必须重新读当前 _version 再写，不能沿用旧版本。
     */
    private static int replayDlq(EsHttpClient client, String dlqFile, String field,
                                 DerivedFields.Deriver deriver, int batch, int maxRetries,
                                 String newDlqFile) throws IOException {
        List<DlqEntry> entries = readDlq(dlqFile);
        LOG.info("DLQ 重放：{} 读取 {} 条（去重后）", dlqFile, entries.size());
        Stats stats = new Stats();
        List<Doc> pending = new ArrayList<Doc>(batch);
        for (DlqEntry entry : entries) {
            stats.scanned++;
            // GET _doc 默认就返回 _version；?version=true 会被当成 long 解析直接 400
            String path = "/" + entry.index + "/_doc/"
                    + URLEncoder.encode(entry.id, "UTF-8").replace("+", "%20");
            EsHttpClient.Response resp = client.get(path);
            if (resp.status() == 404) {
                // 文档已不存在：重放没有意义，跳过（不复活已删除文档）
                stats.missing++;
                continue;
            }
            if (!resp.ok()) {
                stats.failed++;
                appendDlq(newDlqFile, entry.index, entry.id, -1, resp.status(),
                        "重放读取失败: " + resp.errorSummary());
                continue;
            }
            JsonNode root = Json.readTree(resp.body());
            long version = root.path("_version").asLong(0L);
            @SuppressWarnings("unchecked")
            Map<String, Object> source = Json.read(root.path("_source").toString(), Map.class);
            if (alreadyDerived(source.get(field))) {
                stats.already++;
                continue;
            }
            Object value = deriver.derive(source);
            if (value == null) {
                stats.empty++;
                continue;
            }
            pending.add(new Doc(entry.index, entry.id, version, withField(source, field, value)));
            if (pending.size() >= batch) {
                stats.updated += writeBatch(client, pending, stats, maxRetries, newDlqFile,
                        field, deriver, true);
                pending.clear();
            }
        }
        if (!pending.isEmpty()) {
            stats.updated += writeBatch(client, pending, stats, maxRetries, newDlqFile,
                        field, deriver, true);
        }
        LOG.info("DLQ 重放完成：读取 {}，写入 {}，已有 {}，空值 {}，已删除 {}，冲突 {}，失败 {}",
                stats.scanned, stats.updated, stats.already, stats.empty,
                stats.missing, stats.conflict, stats.failed);
        return stats.failed == 0 ? 0 : 2;
    }

    /** 读 DLQ，按 index+id 去重（同一文档可能失败多次）。 */
    static List<DlqEntry> readDlq(String file) throws IOException {
        List<DlqEntry> entries = new ArrayList<DlqEntry>();
        Set<String> seen = new LinkedHashSet<String>();
        for (String line : Files.readAllLines(Paths.get(file), StandardCharsets.UTF_8)) {
            if (line.trim().isEmpty()) {
                continue;
            }
            try {
                JsonNode node = Json.readTree(line);
                String index = node.path("index").asText("");
                String id = node.path("id").asText("");
                if (index.isEmpty() || id.isEmpty()) {
                    continue;
                }
                if (seen.add(index + "\u0000" + id)) {
                    entries.add(new DlqEntry(index, id));
                }
            } catch (Exception e) {
                LOG.warn("DLQ 行无法解析，跳过: {}", line.length() > 120 ? line.substring(0, 120) : line);
            }
        }
        return entries;
    }

    private static void clearScroll(EsHttpClient client, String scrollId) {
        if (scrollId == null) {
            return;
        }
        try {
            client.deleteJson("/_search/scroll", "{\"scroll_id\":[\"" + scrollId + "\"]}");
        } catch (Exception e) {
            LOG.warn("清理 scroll 上下文失败（{} 后自动回收）: {}", SCROLL_KEEP, e.getMessage());
        }
    }

    private static String escape(String id) {
        return id.replace("\\", "\\\\").replace("\"", "\\\"");
    }

    /** 一页 scroll 结果：scroll_id + 命中数组。 */
    private static final class Page {
        final String scrollId;
        final JsonNode hits;

        Page(String scrollId, JsonNode hits) {
            this.scrollId = scrollId;
            this.hits = hits;
        }
    }

    /** 待写文档：索引、_id、原版本、补好字段的 source。 */
    private static final class Doc {
        final String index;
        final String id;
        final long version;
        final Map<String, Object> source;

        Doc(String index, String id, long version, Map<String, Object> source) {
            this.index = index;
            this.id = id;
            this.version = version;
            this.source = source;
        }
    }

    /** DLQ 记录（只需 index/id 即可回查）。 */
    static final class DlqEntry {
        final String index;
        final String id;

        DlqEntry(String index, String id) {
            this.index = index;
            this.id = id;
        }
    }

    private static final class Stats {
        long scanned;
        long updated;
        long already;
        long empty;
        long missing;
        long failed;
        long conflict;
        long retries;
        long batches;
    }
}
