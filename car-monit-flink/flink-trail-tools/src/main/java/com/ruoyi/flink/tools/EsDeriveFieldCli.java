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
 * @author deepseek-v4.1-flash
 * @date 2026-12-06
 */
package com.ruoyi.flink.tools;

import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.search.EsHttpClient;
import com.ruoyi.flink.common.search.SearchDocumentMapper;
import com.ruoyi.flink.common.util.Json;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.IOException;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * es-derive 子命令：给存量 ES 文档补派生字段，版本号保持不变。
 *
 * <p>用法：
 * <pre>
 *   ToolCli es-derive --es=http://127.0.0.1:9200 --index=trail-fitting-v2-* \
 *     --table=trail --field=route_tolls --slice=0/4 --batch=1000
 * </pre>
 *
 * <p>切片：`--slice=i/n` 把 scroll 切成 n 份并行跑（每个进程一份），互不重叠；
 * 不传则单进程全量。写完用 `_count` 校验：带该字段的文档数应等于应有条数。
 */
public final class EsDeriveFieldCli {

    private static final Logger LOG = LoggerFactory.getLogger(EsDeriveFieldCli.class);

    /** 单次 scroll 的存活时间：进程崩了 ES 也能自己回收上下文。 */
    private static final String SCROLL_KEEP = "5m";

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

        if (!"trail".equals(table) || !"route_tolls".equals(field)) {
            throw new IllegalArgumentException(
                    "目前只支持 --table=trail --field=route_tolls（其它字段请先实现派生规则）");
        }

        EsHttpClient client = new EsHttpClient(es,
                opts.getOrDefault("es-user", ""), opts.getOrDefault("es-password", ""));
        Stats stats = new Stats();
        String scrollId = null;
        try {
            Page page = openScroll(client, index, batch, slice);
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
                    List<String> tolls = SearchDocumentMapper.tollNames(source);
                    if (tolls == null) {
                        // 两列都空：不写空数组，避免「无收费站信息」被当成「已派生」
                        stats.empty++;
                        continue;
                    }
                    if (!hit.has("_version")) {
                        // 连版本都没返回，说明写入侧/查询参数不对；宁可报错让人看见
                        stats.failed++;
                        LOG.warn("响应缺少 _version（检查 version:true）: index={} id={}", docIndex, id);
                        continue;
                    }
                    pending.add(new Doc(docIndex, id, version, withField(source, field, tolls)));
                }
                if (liveGuard && !dryRun && !pending.isEmpty()) {
                    // 写回前按 _id 复核当前版本：期间若有别的 writer（回灌/repair）写过，
                    // 版本会变，这批文档本轮跳过，杜绝相等版本域内的旧 source 覆盖。
                    filterVersionChanged(client, pending, stats);
                }
                if (!dryRun && !pending.isEmpty()) {
                    stats.updated += writeBatch(client, pending, stats);
                } else {
                    stats.updated += pending.size();
                }
                LOG.info("已扫描 {}，写入 {}，跳过(已有) {}，空值 {}，失败 {}",
                        stats.scanned, stats.updated, stats.already, stats.empty, stats.failed);
                if (limit > 0 && stats.scanned >= limit) {
                    break;
                }
                page = nextScroll(client, page.scrollId);
                scrollId = page == null ? scrollId : page.scrollId;
            }
        } finally {
            clearScroll(client, scrollId);
        }

        LOG.info("es-derive 完成：table={} field={} 扫描={} 写入={} 已有={} 空值={} 冲突={} 失败={} 批次={}",
                table, field, stats.scanned, stats.updated, stats.already, stats.empty,
                stats.conflict, stats.failed, stats.batches);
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

    /**
     * 开启 scroll。注意：ES 的开启响应里**已经带了第一批命中**，
     * 只取 scroll_id 会把第一批文档整批漏掉（表现为「总有一部分文档没补字段」）。
     */
    private static Page openScroll(EsHttpClient client, String index, int batch, String slice)
            throws IOException {
        StringBuilder body = new StringBuilder(160);
        body.append("{\"size\":").append(batch)
                .append(",\"version\":true,\"sort\":[\"_doc\"],\"query\":{\"match_all\":{}}");
        if (slice != null && !slice.isEmpty()) {
            String[] parts = slice.split("/");
            if (parts.length != 2) {
                throw new IllegalArgumentException("--slice 格式应为 i/n，例如 0/4");
            }
            body.append(",\"slice\":{\"id\":").append(Integer.parseInt(parts[0].trim()))
                    .append(",\"max\":").append(Integer.parseInt(parts[1].trim())).append('}');
        }
        body.append('}');

        EsHttpClient.Response resp = client.postJson("/" + index + "/_search?scroll=" + SCROLL_KEEP,
                body.toString());
        if (!resp.ok()) {
            throw new IOException("开启 scroll 失败: " + resp.errorSummary());
        }
        JsonNode root = Json.readTree(resp.body());
        long total = root.path("hits").path("total").path("value").asLong(-1L);
        LOG.info("scroll 已开启：index={} 命中 {} 条，batch={}，slice={}",
                index, total < 0 ? "未知" : String.valueOf(total), batch, slice);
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

    private static long writeBatch(EsHttpClient client, List<Doc> docs, Stats stats)
            throws IOException {
        StringBuilder bulk = new StringBuilder(docs.size() * 1024);
        for (Doc doc : docs) {
            bulk.append("{\"index\":{\"_index\":\"").append(doc.index).append("\",\"_id\":\"")
                    .append(escape(doc.id)).append("\",\"version\":").append(doc.version)
                    .append(",\"version_type\":\"external_gte\"}}\n");
            bulk.append(Json.write(doc.source)).append('\n');
        }
        EsHttpClient.Response resp = client.bulk(bulk.toString());
        if (!resp.ok()) {
            stats.failed += docs.size();
            LOG.error("bulk 失败（{} 条）: {}", docs.size(), resp.errorSummary());
            return 0;
        }
        EsHttpClient.BulkResult result = EsHttpClient.parseBulk(resp.body());
        if (result.getParseError() != null) {
            stats.failed += docs.size();
            LOG.error("bulk 响应无法解析: {}", result.getParseError());
            return 0;
        }
        long ok = 0;
        for (EsHttpClient.BulkItemResult item : result.getItems()) {
            if (item.isSuccess()) {
                ok++;
            } else if (item.isVersionConflict()) {
                // 迁移期间 CDC 已写入更新的版本：以新版本为准，重跑本工具即可补上派生字段
                stats.conflict++;
            } else {
                stats.failed++;
                LOG.warn("写入失败 id={} status={} reason={}",
                        item.getId(), item.getStatus(), item.getErrorReason());
            }
        }
        return ok;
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

    private static final class Stats {
        long scanned;
        long updated;
        long already;
        long empty;
        long failed;
        long conflict;
        long batches;
    }
}
