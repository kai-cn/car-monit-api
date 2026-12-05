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

    private static final Logger LOG = LoggerFactory.getLogger(EsAdminCli.class);
    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");

    private EsAdminCli() {
    }

    public static int run(Map<String, String> opts) throws Exception {
        String es = opts.getOrDefault("es", "http://127.0.0.1:9200");
        String templates = opts.getOrDefault("templates", "deploy/es");
        int months = Integer.parseInt(opts.getOrDefault("months", "3"));
        boolean skipTemplates = Boolean.parseBoolean(opts.getOrDefault("skip-templates", "false"));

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
                if (r.ok() || r.status() == 400) {
                    LOG.info("索引就绪: {} ({})", index, r.status());
                } else {
                    LOG.error("建索引失败 {}: {}", index, r.errorSummary());
                    return 3;
                }
            }
            String alias = prefix + "-read";
            StringBuilder actions = new StringBuilder("{\"actions\":[");
            boolean first = true;
            for (int i = 0; i < months; i++) {
                String index = prefix + "-" + now.minusMonths(i).toString().replace("-", "");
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
            LOG.info("别名就绪: {} → {} 个月索引", alias, months);
        }
        LOG.info("es-admin 完成：{} 个索引前缀 × {} 个月", prefixes.size(), months);
        return 0;
    }

    private static void installTemplates(EsHttpClient client, String dir) throws Exception {
        File[] files = new File(dir).listFiles((d, name) -> name.endsWith(".json"));
        if (files == null || files.length == 0) {
            throw new IllegalArgumentException("模板目录为空: " + dir);
        }
        for (File f : files) {
            String name = f.getName().substring(0, f.getName().length() - 5);
            String body = new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8);
            // 校验 JSON，避免把坏模板装进集群
            Json.readTree(body);
            EsHttpClient.Response r = client.putJson("/_index_template/" + name, body);
            if (!r.ok()) {
                throw new IllegalStateException("安装模板失败 " + name + ": " + r.errorSummary());
            }
            LOG.info("模板已安装: {}", name);
        }
    }
}
