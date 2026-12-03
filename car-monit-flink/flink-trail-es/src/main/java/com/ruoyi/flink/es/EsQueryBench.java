/*
 * @description ES 检索压测器。用真实的查询形态（车牌精确 / 车牌片段 / 五个维度名称模糊 /
 *              多维组合 / 纯时间范围计数）打真实索引，输出 P50/P95/P99 与 QPS。
 *              不做「随机生成 SQL」这种看起来热闹但不对应业务的压测：
 *              8 亿级查询的性能瓶颈在「模糊条件 + 时间范围 + 排序」的组合，不在单表 count。
 * @author claude-sonnet-4.5
 * @date 2026-12-03
 */
package com.ruoyi.flink.es;

import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.es.SearchDocBuilder;
import com.ruoyi.flink.common.time.TimeSupport;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.IOException;
import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.atomic.AtomicLong;

/**
 * 检索压测：以「查询模板 + 采样值」驱动，测量端到端延迟分布。
 */
public class EsQueryBench {

    private static final Logger LOG = LoggerFactory.getLogger(EsQueryBench.class);

    private final EsConfig config;
    private final EsHttpClient client;

    public EsQueryBench(EsConfig config, EsHttpClient client) {
        this.config = config;
        this.client = client;
    }

    /** 单个查询模板的统计结果。 */
    public static final class QueryStat {
        private final String name;
        private final String description;
        private final List<Long> latencies = Collections.synchronizedList(new ArrayList<Long>());
        private final AtomicLong errors = new AtomicLong();
        private final AtomicLong hits = new AtomicLong();
        private volatile long elapsedMs;

        QueryStat(String name, String description) {
            this.name = name;
            this.description = description;
        }

        public long count() {
            return latencies.size();
        }

        public double qps(long durationMs) {
            return durationMs <= 0 ? 0 : latencies.size() * 1000d / durationMs;
        }

        public long percentile(double p) {
            List<Long> copy;
            synchronized (latencies) {
                if (latencies.isEmpty()) {
                    return 0;
                }
                copy = new ArrayList<Long>(latencies);
            }
            Collections.sort(copy);
            int index = (int) Math.ceil(p / 100d * copy.size()) - 1;
            return copy.get(Math.max(0, Math.min(copy.size() - 1, index)));
        }

        public long errors() {
            return errors.get();
        }

        public long avgHits() {
            long count = latencies.size();
            return count == 0 ? 0 : hits.get() / count;
        }
    }

    /**
     * 执行压测。
     *
     * @return 模板名 → 统计
     */
    public Map<String, QueryStat> run() throws Exception {
        int threads = config.getInt("bench.threads");
        long durationSeconds = config.getLong("bench.duration.seconds");
        long warmupSeconds = config.getLong("bench.warmup.seconds");
        String family = config.get("bench.table", SearchDocBuilder.TABLE_SNAPSHOT);
        String alias = EsIndexAdmin.readAlias(family);
        Samples samples = collectSamples(alias);

        Map<String, QueryStat> stats = new LinkedHashMap<String, QueryStat>();
        List<QueryTemplate> templates = buildTemplates(family, alias, samples);
        for (QueryTemplate template : templates) {
            stats.put(template.name, template.stat);
        }

        LOG.info("压测开始: 索引 {} 线程 {} 时长 {}s 预热 {}s 采样值 {}",
                alias, threads, durationSeconds, warmupSeconds, samples);
        long startAt = System.currentTimeMillis();
        long warmupEnd = startAt + warmupSeconds * 1000L;
        long endAt = warmupEnd + durationSeconds * 1000L;

        CountDownLatch latch = new CountDownLatch(threads);
        for (int t = 0; t < threads; t++) {
            final int seed = t;
            Thread thread = new Thread(new Runnable() {
                @Override
                public void run() {
                    try {
                        long i = seed;
                        while (System.currentTimeMillis() < endAt) {
                            QueryTemplate template = templates.get((int) (i % templates.size()));
                            long begin = System.nanoTime();
                            try {
                                JsonNode response = client.search(template.index, template.body(i));
                                long cost = (System.nanoTime() - begin) / 1000L;
                                if (System.currentTimeMillis() >= warmupEnd) {
                                    template.stat.latencies.add(cost);
                                    template.stat.hits.addAndGet(response.path("hits").path("total").path("value").asLong(0));
                                }
                            } catch (IOException e) {
                                // 只打印每种形态的首个错误：压测中同类错误会刷屏，但静默吞掉会掩盖查询语法问题
                                if (template.stat.errors.incrementAndGet() == 1) {
                                    LOG.warn("压测请求失败 [{}]: {} 请求体={}", template.name, e.getMessage(),
                                            template.body(i));
                                }
                            }
                            i++;
                        }
                    } finally {
                        latch.countDown();
                    }
                }
            }, "es-bench-" + t);
            thread.setDaemon(true);
            thread.start();
        }
        latch.await();
        long elapsed = System.currentTimeMillis() - warmupEnd;
        LOG.info("压测完成，实际计时 {} ms", elapsed);
        for (QueryStat stat : stats.values()) {
            stat.elapsedMs = elapsed;
        }
        return stats;
    }

    /** 输出对比表（Markdown）。 */
    public String report(Map<String, QueryStat> stats) {
        StringBuilder sb = new StringBuilder();
        sb.append("| 查询形态 | 说明 | 样本数 | QPS | P50(ms) | P95(ms) | P99(ms) | 平均命中 | 错误 |\n");
        sb.append("|---|---|---:|---:|---:|---:|---:|---:|---:|\n");
        for (QueryStat stat : stats.values()) {
            sb.append(String.format(Locale.ROOT, "| %s | %s | %d | %.1f | %.1f | %.1f | %.1f | %d | %d |%n",
                    stat.name, stat.description, stat.count(), stat.qps(stat.elapsedMs),
                    stat.percentile(50) / 1000d, stat.percentile(95) / 1000d,
                    stat.percentile(99) / 1000d, stat.avgHits(), stat.errors()));
        }
        return sb.toString();
    }

    private List<QueryTemplate> buildTemplates(String family, String alias, Samples samples) {
        List<QueryTemplate> templates = new ArrayList<QueryTemplate>();
        final String timeField = timeField(family);
        final String from = TimeSupport.formatPointTime(Instant.now().minus(30, ChronoUnit.DAYS));
        final String to = TimeSupport.formatPointTime(Instant.now().plus(1, ChronoUnit.DAYS));

        templates.add(new QueryTemplate("plate-exact", "车牌精确 + 30 天", alias, new BodyBuilder() {
            @Override
            public String build(long i) {
                return searchBody("{\"bool\":{\"filter\":[{\"term\":{\"plate_norm\":\""
                        + samples.plate + "\"}},{\"range\":{\"" + timeField + "\":{\"gte\":\"" + from
                        + "\",\"lt\":\"" + to + "\"}}}]}}", 20);
            }
        }));

        templates.add(new QueryTemplate("plate-fuzzy", "车牌片段(ngram) + 30 天", alias, new BodyBuilder() {
            @Override
            public String build(long i) {
                return searchBody("{\"bool\":{\"filter\":[{\"match\":{\"plate_norm.ngram\":{\"query\":\""
                        + samples.plateFragment + "\",\"operator\":\"and\"}}},{\"range\":{\"" + timeField
                        + "\":{\"gte\":\"" + from + "\",\"lt\":\"" + to + "\"}}}]}}", 20);
            }
        }));

        templates.add(new QueryTemplate("name-wildcard", "门架名称全模糊 + 30 天", alias, new BodyBuilder() {
            @Override
            public String build(long i) {
                return searchBody("{\"bool\":{\"filter\":[{\"wildcard\":{\"gantry_name\":{\"value\":\"*"
                        + samples.gantryFragment + "*\"}}},{\"range\":{\"" + timeField + "\":{\"gte\":\"" + from
                        + "\",\"lt\":\"" + to + "\"}}}]}}", 20);
            }
        }));

        templates.add(new QueryTemplate("multi-dim-fuzzy", "五维名称任一模糊(OR) + 30 天", alias, new BodyBuilder() {
            @Override
            public String build(long i) {
                // 名称维度之间用 should：真实用户在「全局关键字」里输入「吉安」，期望命中
                // 管理中心/路段/路线/门架/收费站任一字段。若五个维度一律 AND，
                // 门架流水没有 toll_name，查询必然 0 命中，量出来的只是空查询的延迟
                StringBuilder should = new StringBuilder();
                appendWildcard(should, "org_name", samples.orgFragment);
                appendWildcard(should, "section_name", samples.sectionFragment);
                appendWildcard(should, "road_name", samples.roadFragment);
                appendWildcard(should, "gantry_name", samples.gantryFragment);
                appendWildcard(should, "toll_name", samples.tollFragment);
                String shouldJson = should.length() == 0 ? "" : should.substring(0, should.length() - 1);
                return searchBody("{\"bool\":{\"filter\":[{\"range\":{\"" + timeField + "\":{\"gte\":\""
                        + from + "\",\"lt\":\"" + to + "\"}}}],\"should\":[" + shouldJson
                        + "],\"minimum_should_match\":1}}", 20);
            }
        }));

        templates.add(new QueryTemplate("time-range-count", "时间范围计数（31 天）", alias, new BodyBuilder() {
            @Override
            public String build(long i) {
                return "{\"query\":{\"range\":{\"" + timeField + "\":{\"gte\":\""
                        + TimeSupport.formatPointTime(Instant.now().minus(31, ChronoUnit.DAYS))
                        + "\",\"lt\":\"" + to + "\"}}},\"track_total_hits\":true,\"size\":0}";
            }
        }));
        return templates;
    }

    /** 追加一个「名称全模糊」子句；片段为空则跳过。 */
    private void appendWildcard(StringBuilder filters, String field, String fragment) {
        if (fragment == null || fragment.isEmpty()) {
            return;
        }
        filters.append("{\"wildcard\":{\"").append(field).append("\":{\"value\":\"*")
                .append(fragment).append("*\"}}},");
    }

    private String searchBody(String query, int size) {
        // track_total_hits 打开：压测需要「平均命中」判断模糊查询是否真的召回；
        // 生产列表接口按 size 分页、total 用 search_after/滚动时不必打开
        return "{\"query\":" + query + ",\"size\":" + size
                + ",\"sort\":[{\"biz_time\":\"desc\"},{\"id\":\"desc\"}],"
                + "\"track_total_hits\":true}";
    }

    /** 从索引里采样真实值，避免用造出来的假车牌压测。 */
    private Samples collectSamples(String alias) {
        Samples samples = new Samples();
        try {
            String body = "{\"size\":0,\"aggs\":{"
                    + "\"plate\":{\"terms\":{\"field\":\"plate_norm\",\"size\":20}},"
                    + "\"gantry\":{\"terms\":{\"field\":\"gantry_name\",\"size\":20}},"
                    + "\"org\":{\"terms\":{\"field\":\"org_name\",\"size\":20}},"
                    + "\"section\":{\"terms\":{\"field\":\"section_name\",\"size\":20}},"
                    + "\"road\":{\"terms\":{\"field\":\"road_name\",\"size\":20}},"
                    + "\"toll\":{\"terms\":{\"field\":\"toll_name\",\"size\":20}}}}";
            JsonNode root = client.search(alias, body);
            samples.plate = pick(root, "plate", 0, "赣A12345");
            samples.gantryFragment = fragment(pick(root, "gantry", 0, "吉安北"));
            samples.orgFragment = fragment(pick(root, "org", 0, "吉安"));
            samples.sectionFragment = fragment(pick(root, "section", 0, "昌金"));
            samples.roadFragment = fragment(pick(root, "road", 0, "G60"));
            samples.tollFragment = fragment(pick(root, "toll", 0, "收费站"));
            samples.plateFragment = plateFragment(samples.plate);
        } catch (Exception e) {
            LOG.warn("采样失败，使用默认值: {}", e.getMessage());
            samples.plate = "赣A12345";
            samples.plateFragment = "A123";
            samples.gantryFragment = "吉安";
            samples.orgFragment = "吉安";
            samples.sectionFragment = "昌金";
            samples.roadFragment = "G60";
            samples.tollFragment = "站";
        }
        return samples;
    }

    private String pick(JsonNode root, String agg, int index, String defaultValue) {
        JsonNode buckets = root.path("aggregations").path(agg).path("buckets");
        if (buckets.isArray() && buckets.size() > index) {
            return buckets.get(index).path("key").asText(defaultValue);
        }
        return defaultValue;
    }

    /** 取名称中间 2 个字做模糊片段（模拟用户输入「吉安」「昌金」这类部分关键词）。 */
    private String fragment(String value) {
        if (value == null || value.length() < 2) {
            return value == null ? "" : value;
        }
        int start = Math.max(0, value.length() / 2 - 1);
        int end = Math.min(value.length(), start + 2);
        return value.substring(start, end);
    }

    private String plateFragment(String plate) {
        if (plate == null || plate.length() < 5) {
            return plate == null ? "" : plate;
        }
        return plate.substring(2, Math.min(plate.length(), 5));
    }

    private String timeField(String family) {
        if (SearchDocBuilder.TABLE_FEE.equals(family)) {
            return "transtime";
        }
        if (SearchDocBuilder.TABLE_TRAIL.equals(family)) {
            return "extime";
        }
        return "snapshottime";
    }

    /** 查询模板。 */
    private static final class QueryTemplate {
        private final String name;
        private final String description;
        private final String index;
        private final BodyBuilder builder;
        private final QueryStat stat;

        QueryTemplate(String name, String description, String index, BodyBuilder builder) {
            this.name = name;
            this.description = description;
            this.index = index;
            this.builder = builder;
            this.stat = new QueryStat(name, description);
        }

        String body(long i) {
            return builder.build(i);
        }
    }

    /** 查询体构造。 */
    private interface BodyBuilder {
        String build(long i);
    }

    /** 采样值集合。 */
    private static final class Samples {
        private String plate;
        private String plateFragment;
        private String gantryFragment;
        private String orgFragment;
        private String sectionFragment;
        private String roadFragment;
        private String tollFragment;

        @Override
        public String toString() {
            return Arrays.asList(plate, plateFragment, gantryFragment, orgFragment,
                    sectionFragment, roadFragment, tollFragment).toString();
        }
    }
}
