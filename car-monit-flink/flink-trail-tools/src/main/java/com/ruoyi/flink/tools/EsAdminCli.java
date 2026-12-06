/*
 * @description ES 索引运维：安装 index template、按月建索引、维护读别名。
 *              模板文件与 deploy/es/*.json 同源，避免代码里再抄一份 mapping。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.tools;

import com.ruoyi.flink.common.search.EsHttpClient;
import com.ruoyi.flink.common.search.SearchTables;
import com.ruoyi.flink.common.search.TableSpec;
import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.util.Json;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.time.YearMonth;
import java.time.ZoneId;
import java.util.LinkedHashSet;
import java.util.Map;
import java.util.Set;

/**
 * es-admin 子命令。
 */
public final class EsAdminCli {

    /** ES 用 400 + resource_already_exists_exception 表示「索引已存在」。 */
    private static boolean isAlreadyExists(EsHttpClient.Response r) {
        return r.body() != null && r.body().contains("resource_already_exists_exception");
    }

    private static final Logger LOG = LoggerFactory.getLogger(EsAdminCli.class);
    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");

    private EsAdminCli() {
    }

    public static int run(Map<String, String> opts) throws Exception {
        String es = opts.getOrDefault("es", "http://127.0.0.1:9200");
        String templates = opts.getOrDefault("templates", "deploy/es");
        int months = Integer.parseInt(opts.getOrDefault("months", "3"));
        boolean skipTemplates = Boolean.parseBoolean(opts.getOrDefault("skip-templates", "false"));
        boolean syncMapping = Boolean.parseBoolean(opts.getOrDefault("sync-mapping", "false"));

        EsHttpClient client = new EsHttpClient(es, opts.get("es-user"), opts.get("es-password"));
        if (!skipTemplates) {
            installTemplates(client, templates);
        }
        Set<String> prefixes = new LinkedHashSet<String>();
        for (TableSpec spec : SearchTables.all()) {
            prefixes.add(spec.indexPrefix());
        }
        YearMonth now = YearMonth.now(ZONE);
        for (String prefix : prefixes) {
            for (int i = 0; i < months; i++) {
                String index = prefix + "-" + now.minusMonths(i).toString().replace("-", "");
                EsHttpClient.Response r = client.putJson("/" + index, "{}");
                if (r.ok()) {
                    LOG.info("索引已创建: {}", index);
                } else if (r.status() == 400 && isAlreadyExists(r)) {
                    // 只有「已存在」可以当成功；其它 400（mapping 写错、参数非法）必须失败，
                    // 否则模板有问题时这里会打印「索引就绪」，真正的原因被吞掉。
                    LOG.info("索引已存在: {}", index);
                } else {
                    LOG.error("建索引失败 {} ({}): {}", index, r.status(), r.errorSummary());
                    return 3;
                }
            }
            String alias = prefix + "-read";
            // 只给「本次建的月」挂别名不够：backfill/bulk 会自动创建更早月份的索引，
            // 这些索引不在别名里 → 查询与对账都看不到，删除也会漏。这里以索引名通配枚举后统一挂。
            java.util.TreeSet<String> aliasTargets = new java.util.TreeSet<String>();
            for (int i = 0; i < months; i++) {
                aliasTargets.add(prefix + "-" + now.minusMonths(i).toString().replace("-", ""));
            }
            EsHttpClient.Response existing = client.get("/" + prefix + "-*");
            if (existing.ok()) {
                aliasTargets.addAll(Json.mapper().readValue(existing.body(), Map.class).keySet());
            }
            StringBuilder actions = new StringBuilder("{\"actions\":[");
            boolean first = true;
            for (String index : aliasTargets) {
                if (!first) {
                    actions.append(',');
                }
                actions.append("{\"add\":{\"index\":\"").append(index).append("\",\"alias\":\"").append(alias).append("\"}}");
                first = false;
            }
            actions.append("]}");
            EsHttpClient.Response r = client.postJson("/_aliases", actions.toString());
            if (!r.ok()) {
                LOG.error("别名失败 {}: {}", alias, r.errorSummary());
                return 3;
            }
            LOG.info("别名就绪: {} → {} 个索引", alias, aliasTargets.size());
        }
        if (syncMapping) {
            // 必须在「建索引 + 挂别名」之后：模板只对新建索引生效，已存在的月索引不会自动
            // 长出新增字段；v2 模板 dynamic=strict，少一个字段就是 400、事件整条进 DLQ。
            // 放在这里也保证补映射时索引一定已存在。
            int rc = syncMappings(client, templates);
            if (rc != 0) {
                return rc;
            }
        }
        LOG.info("es-admin 完成：{} 个索引前缀 × {} 个月", prefixes.size(), months);
        return verifyIlmNotManaged(client);
    }

    /**
     * 把模板里的字段补到**已存在**的月索引上。
     * <p>只做「新增字段」：PUT 整份 properties 对同名同定义的字段是幂等的；
     * 若有人改了已有字段的 type/index 选项，ES 会拒绝并在这里报错——这正是我们要的，
     * 因为那种改动必须走重建索引，不能靠这条命令糊过去。
     */
    private static int syncMappings(EsHttpClient client, String dir) throws Exception {
        File[] files = new File(dir).listFiles((d, name) -> name.endsWith(".json"));
        if (files == null || files.length == 0) {
            throw new IllegalArgumentException("模板目录为空: " + dir);
        }
        int rc = 0;
        for (File f : files) {
            JsonNode template = Json.readTree(
                    new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8));
            JsonNode properties = template.path("template").path("mappings").path("properties");
            if (!properties.isObject()) {
                continue;
            }
            for (JsonNode pattern : template.path("index_patterns")) {
                String indexPattern = pattern.asText();
                // 用 _cat/indices 只拿「具体索引名」：GET /{pattern} 在部分 ES 版本/配置下
                // 会把同名的读别名（如 xxx-read）也作为顶层 key 返回，对别名 PUT _mapping
                // 可能失败或被拒绝。补映射必须落在真实索引上。
                //
                // 必须显式 format=json：EsHttpClient 带 Accept: application/json，
                // _cat 会因此返回 JSON 数组（[{"index":"..."}]）而不是纯文本行；按行解析会
                // 把整段 JSON 当成一个索引名，PUT /[{...}]/_mapping 直接 400
                // （"Cross-cluster calls are not supported ... remote indices were requested"）。
                EsHttpClient.Response existing = client.get(
                        "/_cat/indices/" + indexPattern + "?h=index&expand_wildcards=open&format=json");
                if (!existing.ok()) {
                    LOG.info("没有匹配 {} 的索引，跳过补映射", indexPattern);
                    continue;
                }
                for (String index : parseCatIndices(existing.body())) {
                    String body = "{\"properties\":" + properties.toString() + "}";
                    EsHttpClient.Response r = client.putJson("/" + index + "/_mapping", body);
                    if (r.ok()) {
                        LOG.info("映射已同步: {}", index);
                    } else {
                        // 已有字段定义冲突/索引只读等：必须失败，不能静默跳过
                        LOG.error("补映射失败 {} ({}): {}", index, r.status(), r.errorSummary());
                        rc = 3;
                    }
                }
            }
        }
        return rc;
    }

    /**
     * 解析 {@code _cat/indices?format=json} 的响应，返回真实索引名。
     * <p>兼容两种形态：JSON 数组（format=json）与纯文本行（某些代理会忽略 format）。
     * 空数组/空行返回空列表；无法解析时抛 IllegalArgumentException，让调用方失败而不是
     * 把整段响应当索引名去 PUT。
     */
    static java.util.List<String> parseCatIndices(String body) {
        java.util.List<String> indices = new java.util.ArrayList<String>();
        if (body == null || body.trim().isEmpty()) {
            return indices;
        }
        String text = body.trim();
        if (text.startsWith("[")) {
            JsonNode array = Json.readTree(text);
            for (JsonNode node : array) {
                String index = node.path("index").asText("").trim();
                if (!index.isEmpty()) {
                    indices.add(index);
                }
            }
            return indices;
        }
        for (String line : text.split("\\r?\\n")) {
            String index = line.trim();
            if (!index.isEmpty() && !"index".equals(index)) {
                indices.add(index);
            }
        }
        return indices;
    }

    private static void installTemplates(EsHttpClient client, String dir) throws Exception {        File[] files = new File(dir).listFiles((d, name) -> name.endsWith(".json"));
        if (files == null || files.length == 0) {
            throw new IllegalArgumentException("模板目录为空: " + dir);
        }
        for (File f : files) {
            String name = f.getName().substring(0, f.getName().length() - 5);
            String body = new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8);
            // 校验 JSON，避免把坏模板装进集群
            Json.readTree(body);
            if (body.contains("index.lifecycle.name")) {
                // 单节点没有 data:warm，且 v2 索引的保留策略与 legacy 不同：
                // 带 ILM 会让索引进入永久 error 态，策略一旦被补建还可能按 legacy 保留期删数据
                throw new IllegalStateException("模板 " + name + " 不允许设置 index.lifecycle.name（§5.5）");
            }
            EsHttpClient.Response r = client.putJson("/_index_template/" + name, body);
            if (!r.ok()) {
                throw new IllegalStateException("安装模板失败 " + name + ": " + r.errorSummary());
            }
            LOG.info("模板已安装: {}", name);
        }
    }

    /**
     * 装完模板后必须回读 `_ilm/explain`：只检查「模板文本里没有 index.lifecycle.name」不够，
     * 集群里可能残留旧策略绑定（或有人手工 PUT 了 settings）。一旦被 ILM 接管，
     * 索引会按 legacy 保留期被删，表现为「数据自己消失」。
     */
    private static int verifyIlmNotManaged(EsHttpClient client) throws Exception {
        int bad = 0;
        for (TableSpec spec : SearchTables.all()) {
            String index = spec.indexPrefix() + "-*";
            EsHttpClient.Response r = client.get("/" + index + "/_ilm/explain");
            if (r.status() == 404) {
                continue;
            }
            if (!r.ok()) {
                LOG.error("查询 _ilm/explain 失败 {} ({}): {}", index, r.status(), r.errorSummary());
                bad++;
                continue;
            }
            Map<String, Object> body = Json.mapper().readValue(r.body(), Map.class);
            Object indices = body.get("indices");
            if (!(indices instanceof Map)) {
                continue;
            }
            for (Map.Entry<?, ?> e : ((Map<?, ?>) indices).entrySet()) {
                Object v = e.getValue();
                if (!(v instanceof Map)) {
                    continue;
                }
                Object managed = ((Map<?, ?>) v).get("managed");
                if (Boolean.TRUE.equals(managed)) {
                    LOG.error("索引 {} 被 ILM 接管（managed=true），会被按策略删除", e.getKey());
                    bad++;
                }
            }
        }
        if (bad > 0) {
            LOG.error("有 {} 个索引处于 ILM 管理下，必须解除后重跑", bad);
            return 4;
        }
        LOG.info("ILM 校验通过：v2 索引均未被生命周期策略接管");
        return 0;
    }
}
