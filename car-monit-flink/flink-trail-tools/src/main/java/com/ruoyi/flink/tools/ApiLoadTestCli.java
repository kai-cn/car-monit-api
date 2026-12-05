/*
 * @description 接口压测器。零外部依赖（JDK HttpURLConnection），可直接在客户现场运行。
 *
 *              与初版的差异（针对 8 亿级查询压测场景）：
 *              1) 增加 warmup / ramp：避免 JIT、连接池、ES 缓存未预热导致 P99 失真；
 *              2) 支持请求头与 JSON body（V3 查询是 POST + X-Internal-Token）；
 *              3) 支持 ${plate} 占位符与车牌池，模拟真实用户按车牌随机查询，而不是重复打同一个 key；
 *              4) 输出每秒 QPS/时延时间线与 CSV/JSON，便于出报告与回归对比；
 *              5) 记录首批错误响应，失败时能直接看到业务错误码而不是只有 HTTP 状态。
 *
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 * @usage
 *   java -jar flink-trail-tools.jar loadtest --url=http://127.0.0.1:9902/base/snapshotflow/list \
 *     --query="pageNum=1&pageSize=20&platenumber=${plate}" --plate-pool=500 \
 *     --threads=32 --duration=120 --warmup=10 --ramp=10 --csv=out/load.csv
 */
package com.ruoyi.flink.tools;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStreamReader;
import java.io.OutputStreamWriter;
import java.io.Writer;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

/**
 * HTTP 接口压测。
 */
public final class ApiLoadTestCli {

    private static final Logger LOG = LoggerFactory.getLogger(ApiLoadTestCli.class);

    private ApiLoadTestCli() {
    }

    public static int run(Map<String, String> opts) throws Exception {
        String url = opts.get("url");
        if (url == null) {
            throw new IllegalArgumentException("缺少 --url");
        }
        String query = opts.getOrDefault("query", "");
        String bodyTemplate = opts.get("body");
        if (bodyTemplate == null) {
            bodyTemplate = readFile(opts.get("body-file"));
        }
        int threads = Integer.parseInt(opts.getOrDefault("threads", "8"));
        int durationSeconds = Integer.parseInt(opts.getOrDefault("duration", "30"));
        int warmupSeconds = Integer.parseInt(opts.getOrDefault("warmup", "5"));
        int rampSeconds = Integer.parseInt(opts.getOrDefault("ramp", "0"));
        int timeoutMs = Integer.parseInt(opts.getOrDefault("timeout", "10000"));
        String method = opts.getOrDefault("method", bodyTemplate == null ? "GET" : "POST");
        Map<String, String> headers = parseHeaders(opts.get("headers"));
        // 车牌池必须来自真实数据：随机拼出来的车牌查询会全部命中 0 行，
        // 压测测到的是「空结果路径」，比不压还危险（看起来很快）。
        String[] plates = opts.get("plate-file") != null
                ? readPlateFile(opts.get("plate-file"), Integer.parseInt(opts.getOrDefault("plate-pool", "1")))
                : buildPlatePool(Integer.parseInt(opts.getOrDefault("plate-pool", "1")));
        final String bodyTemplateFinal = bodyTemplate;
        String csvPath = opts.get("csv");
        String jsonPath = opts.get("json");
        String summaryCsv = opts.get("summary-csv");
        String label = opts.getOrDefault("label", "-");

        String fullUrl = query.isEmpty() ? url : url + (url.contains("?") ? "&" : "?") + query;
        LOG.info("压测目标: {} {}，线程={}，时长={}s，预热={}s，爬坡={}s",
                method, fullUrl, threads, durationSeconds, warmupSeconds, rampSeconds);

        AtomicBoolean running = new AtomicBoolean(true);
        AtomicBoolean measuring = new AtomicBoolean(false);
        AtomicLong total = new AtomicLong();
        AtomicLong errors = new AtomicLong();
        AtomicLong measuredErrors = new AtomicLong();
        AtomicLong bytes = new AtomicLong();
        AtomicLong windowTotal = new AtomicLong();
        AtomicLong windowErrors = new AtomicLong();
        AtomicLong windowBytes = new AtomicLong();
        Map<Integer, AtomicLong> statusCounts = new ConcurrentHashMap<Integer, AtomicLong>();
        Map<String, AtomicLong> businessCodes = new ConcurrentHashMap<String, AtomicLong>();
        List<String> errorSamples = Collections.synchronizedList(new ArrayList<String>());
        List<Long> measuredLatency = Collections.synchronizedList(new ArrayList<Long>());
        List<long[]> timeline = Collections.synchronizedList(new ArrayList<long[]>());

        CountDownLatch start = new CountDownLatch(1);
        List<Thread> workers = new ArrayList<Thread>();
        for (int i = 0; i < threads; i++) {
            final int index = i;
            Thread worker = new Thread(() -> {
                try {
                    start.await();
                    if (rampSeconds > 0) {
                        Thread.sleep((long) rampSeconds * 1000L * index / Math.max(1, threads));
                    }
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                    return;
                }
                while (running.get()) {
                    long begin = System.nanoTime();
                    HttpURLConnection connection = null;
                    String plate = plates[(int) (Math.abs(System.nanoTime() + index) % plates.length)];
                    try {
                        String requestUrl = fullUrl.replace("${plate}", urlEncode(plate));
                        String requestBody = bodyTemplateFinal == null ? null
                                : bodyTemplateFinal.replace("${plate}", plate);
                        connection = (HttpURLConnection) new URL(requestUrl).openConnection();
                        connection.setRequestMethod(method);
                        connection.setConnectTimeout(timeoutMs);
                        connection.setReadTimeout(timeoutMs);
                        connection.setRequestProperty("Accept", "application/json");
                        for (Map.Entry<String, String> header : headers.entrySet()) {
                            connection.setRequestProperty(header.getKey(), header.getValue());
                        }
                        if (requestBody != null) {
                            connection.setDoOutput(true);
                            connection.setRequestProperty("Content-Type", "application/json");
                            connection.getOutputStream().write(requestBody.getBytes(StandardCharsets.UTF_8));
                        }
                        int status = connection.getResponseCode();
                        statusCounts.computeIfAbsent(status, k -> new AtomicLong()).incrementAndGet();
                        java.io.InputStream in = status >= 400 ? connection.getErrorStream() : connection.getInputStream();
                        String response = readAll(in);
                        bytes.addAndGet(response.length());
                        windowBytes.addAndGet(response.length());
                        String businessCode = extractCode(response);
                        if (businessCode != null) {
                            businessCodes.computeIfAbsent(businessCode, k -> new AtomicLong()).incrementAndGet();
                        }
                        boolean failed = status >= 400 || (businessCode != null && !"200".equals(businessCode));
                        if (failed) {
                            errors.incrementAndGet();
                            windowErrors.incrementAndGet();
                            if (errorSamples.size() < 5) {
                                errorSamples.add("HTTP " + status + " " + preview(response));
                            }
                        }
                        long latencyMicros = (System.nanoTime() - begin) / 1000L;
                        if (measuring.get()) {
                            measuredLatency.add(latencyMicros);
                            if (failed) {
                                measuredErrors.incrementAndGet();
                            }
                        }
                        total.incrementAndGet();
                        windowTotal.incrementAndGet();
                    } catch (Exception e) {
                        errors.incrementAndGet();
                        windowErrors.incrementAndGet();
                        total.incrementAndGet();
                        windowTotal.incrementAndGet();
                        if (errorSamples.size() < 5) {
                            errorSamples.add(e.getClass().getSimpleName() + ": " + e.getMessage());
                        }
                        if (measuring.get()) {
                            measuredLatency.add((System.nanoTime() - begin) / 1000L);
                            measuredErrors.incrementAndGet();
                        }
                    } finally {
                        if (connection != null) {
                            connection.disconnect();
                        }
                    }
                }
            }, "load-" + i);
            worker.start();
            workers.add(worker);
        }

        long startAt = System.currentTimeMillis();
        start.countDown();
        if (warmupSeconds > 0) {
            LOG.info("预热 {}s…", warmupSeconds);
            Thread.sleep(warmupSeconds * 1000L);
        }
        measuring.set(true);
        long measureStart = System.currentTimeMillis();
        long lastSecond = measureStart;
        long lastTotal = total.get();
        long lastErrors = errors.get();
        long lastBytes = bytes.get();
        while (System.currentTimeMillis() - measureStart < durationSeconds * 1000L) {
            Thread.sleep(1000L);
            long now = System.currentTimeMillis();
            long t = total.get();
            long e = errors.get();
            long b = bytes.get();
            timeline.add(new long[]{now - measureStart, t - lastTotal, e - lastErrors, b - lastBytes});
            lastTotal = t;
            lastErrors = e;
            lastBytes = b;
            lastSecond = now;
        }
        measuring.set(false);
        running.set(false);
        for (Thread worker : workers) {
            worker.join(5000L);
        }
        long measureMs = Math.max(1L, lastSecond - measureStart);

        List<Long> all = new ArrayList<Long>(measuredLatency);
        Collections.sort(all);
        long totalRequests = total.get();
        long measuredRequests = all.size();
        double seconds = measureMs / 1000D;

        StringBuilder sb = new StringBuilder();
        double p50 = all.isEmpty() ? 0D : percentile(all, 50);
        double p90 = all.isEmpty() ? 0D : percentile(all, 90);
        double p95 = all.isEmpty() ? 0D : percentile(all, 95);
        double p99 = all.isEmpty() ? 0D : percentile(all, 99);
        double maxMs = all.isEmpty() ? 0D : all.get(all.size() - 1) / 1000D;
        double avgMs = all.isEmpty() ? 0D : average(all) / 1000D;
        double qps = measuredRequests / seconds;
        double errorRate = measuredRequests == 0 ? 0D : measuredErrors.get() * 100D / measuredRequests;

        sb.append("==================== 接口压测报告 ====================\n");
        sb.append("目标: ").append(method).append(' ').append(fullUrl).append('\n');
        sb.append(String.format("并发线程: %d，预热: %ds，测量时长: %.1fs%n",
                threads, warmupSeconds, seconds));
        sb.append(String.format("测量期请求: %d，QPS: %.1f，含预热总请求: %d%n",
                measuredRequests, qps, totalRequests));
        sb.append(String.format("测量期错误数: %d（%.2f%%），响应总字节: %d%n",
                measuredErrors.get(), errorRate, bytes.get()));
        sb.append("状态码分布: ").append(statusCounts).append('\n');
        sb.append("业务码分布: ").append(businessCodes).append('\n');
        if (!all.isEmpty()) {
            sb.append(String.format("时延(ms): P50=%.1f P90=%.1f P95=%.1f P99=%.1f Max=%.1f Avg=%.1f%n",
                    p50, p90, p95, p99, maxMs, avgMs));
        }
        if (!errorSamples.isEmpty()) {
            sb.append("错误样例:\n");
            for (String sample : errorSamples) {
                sb.append("  - ").append(sample).append('\n');
            }
        }
        System.out.println(sb.toString());

        if (summaryCsv != null) {
            appendSummaryCsv(summaryCsv, label, threads, seconds, measuredRequests,
                    measuredErrors.get(), qps, p50, p90, p95, p99, maxMs, avgMs, errorRate);
            LOG.info("汇总行已追加 {}", summaryCsv);
        }

        if (csvPath != null) {
            writeCsv(csvPath, timeline);
            LOG.info("秒级时间线已写入 {}", csvPath);
        }
        if (jsonPath != null) {
            writeJson(jsonPath, method, fullUrl, threads, seconds, measuredRequests,
                    measuredErrors.get(), all, statusCounts, businessCodes);
            LOG.info("JSON 报告已写入 {}", jsonPath);
        }
        return errors.get() == 0 ? 0 : 2;
    }

    /**
     * 追加一行汇总到 CSV。多用例矩阵压测时，脚本只需给同一个文件，最后直接得到一张对比表，
     * 不必再解析每个用例的 JSON。表头只在文件不存在或为空时写一次。
     */
    private static void appendSummaryCsv(String path, String label, int threads, double seconds,
                                         long requests, long errors, double qps,
                                         double p50, double p90, double p95, double p99,
                                         double maxMs, double avgMs, double errorRate) throws Exception {
        File file = new File(path);
        File parent = file.getParentFile();
        if (parent != null && !parent.exists() && !parent.mkdirs() && !parent.exists()) {
            throw new IllegalStateException("无法创建目录: " + parent);
        }
        boolean needHeader = !file.exists() || file.length() == 0L;
        try (Writer writer = new OutputStreamWriter(new FileOutputStream(file, true), StandardCharsets.UTF_8)) {
            if (needHeader) {
                writer.write("label,threads,seconds,requests,errors,qps,"
                        + "p50_ms,p90_ms,p95_ms,p99_ms,max_ms,avg_ms,error_rate_pct\n");
            }
            writer.write(String.format("%s,%d,%.1f,%d,%d,%.1f,%.1f,%.1f,%.1f,%.1f,%.1f,%.1f,%.2f%n",
                    label, threads, seconds, requests, errors, qps,
                    p50, p90, p95, p99, maxMs, avgMs, errorRate));
        }
    }

    private static Map<String, String> parseHeaders(String raw) {
        Map<String, String> headers = new LinkedHashMap<String, String>();
        if (raw == null || raw.trim().isEmpty()) {
            return headers;
        }
        for (String pair : raw.split(";")) {
            int idx = pair.indexOf(':');
            if (idx > 0) {
                headers.put(pair.substring(0, idx).trim(), pair.substring(idx + 1).trim());
            }
        }
        return headers;
    }

    /** 从文件读真实车牌（每行一个，忽略空行与 # 注释），不足时循环补齐。 */
    private static String[] readPlateFile(String path, int size) throws Exception {
        java.util.List<String> lines = new java.util.ArrayList<String>();
        java.io.BufferedReader reader = new java.io.BufferedReader(new java.io.InputStreamReader(
                new java.io.FileInputStream(path), java.nio.charset.StandardCharsets.UTF_8));
        try {
            String line;
            while ((line = reader.readLine()) != null) {
                String value = line.trim();
                if (!value.isEmpty() && !value.startsWith("#")) {
                    lines.add(value);
                }
            }
        } finally {
            reader.close();
        }
        if (lines.isEmpty()) {
            throw new IllegalArgumentException("车牌文件为空: " + path);
        }
        int count = Math.max(1, size);
        String[] plates = new String[count];
        for (int i = 0; i < count; i++) {
            plates[i] = lines.get(i % lines.size());
        }
        return plates;
    }

    private static String[] buildPlatePool(int size) {
        int count = Math.max(1, size);
        String[] plates = new String[count];
        String alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ";
        for (int i = 0; i < count; i++) {
            char letter = alphabet.charAt(i % alphabet.length());
            plates[i] = String.format("赣%s%05d", letter, i % 100000);
        }
        return plates;
    }

    private static String readAll(java.io.InputStream in) throws Exception {
        if (in == null) {
            return "";
        }
        StringBuilder sb = new StringBuilder();
        try (BufferedReader reader = new BufferedReader(new InputStreamReader(in, StandardCharsets.UTF_8))) {
            char[] buffer = new char[4096];
            int n;
            while ((n = reader.read(buffer)) >= 0) {
                sb.append(buffer, 0, n);
            }
        }
        return sb.toString();
    }

    private static String extractCode(String response) {
        if (response == null || response.isEmpty()) {
            return null;
        }
        int idx = response.indexOf("\"code\"");
        if (idx < 0) {
            return null;
        }
        int colon = response.indexOf(':', idx);
        if (colon < 0) {
            return null;
        }
        int end = colon + 1;
        while (end < response.length() && " \t\"".indexOf(response.charAt(end)) >= 0) {
            end++;
        }
        int start = end;
        while (end < response.length() && Character.isDigit(response.charAt(end))) {
            end++;
        }
        return end > start ? response.substring(start, end) : null;
    }

    private static String preview(String text) {
        if (text == null) {
            return "";
        }
        return text.length() > 200 ? text.substring(0, 200) + "..." : text;
    }

    private static String urlEncode(String value) {
        try {
            return java.net.URLEncoder.encode(value, "UTF-8");
        } catch (Exception e) {
            return value;
        }
    }

    private static String readFile(String path) throws Exception {
        if (path == null || path.isEmpty()) {
            return null;
        }
        return new String(java.nio.file.Files.readAllBytes(new File(path).toPath()), StandardCharsets.UTF_8);
    }

    private static void writeCsv(String path, List<long[]> timeline) throws Exception {
        File file = new File(path);
        if (file.getParentFile() != null) {
            file.getParentFile().mkdirs();
        }
        try (Writer writer = new OutputStreamWriter(new FileOutputStream(file), StandardCharsets.UTF_8)) {
            writer.write("second,requests,errors,bytes,qps\n");
            for (long[] row : timeline) {
                writer.write(String.format("%d,%d,%d,%d,%.1f%n", row[0] / 1000, row[1], row[2], row[3], row[1] / 1.0));
            }
        }
    }

    private static void writeJson(String path, String method, String url, int threads, double seconds,
                                  long requests, long errors, List<Long> sorted,
                                  Map<Integer, AtomicLong> status, Map<String, AtomicLong> business) throws Exception {
        Map<String, Object> map = new LinkedHashMap<String, Object>();
        map.put("method", method);
        map.put("url", url);
        map.put("threads", threads);
        map.put("durationSeconds", seconds);
        map.put("requests", requests);
        map.put("qps", requests / Math.max(1D, seconds));
        map.put("errors", errors);
        map.put("errorRate", requests == 0 ? 0D : errors * 1D / requests);
        map.put("p50Ms", percentile(sorted, 50));
        map.put("p90Ms", percentile(sorted, 90));
        map.put("p95Ms", percentile(sorted, 95));
        map.put("p99Ms", percentile(sorted, 99));
        map.put("maxMs", sorted.isEmpty() ? 0D : sorted.get(sorted.size() - 1) / 1000D);
        Map<String, Long> statusPlain = new LinkedHashMap<String, Long>();
        for (Map.Entry<Integer, AtomicLong> entry : status.entrySet()) {
            statusPlain.put(String.valueOf(entry.getKey()), entry.getValue().get());
        }
        map.put("statusCounts", statusPlain);
        Map<String, Long> businessPlain = new LinkedHashMap<String, Long>();
        for (Map.Entry<String, AtomicLong> entry : business.entrySet()) {
            businessPlain.put(entry.getKey(), entry.getValue().get());
        }
        map.put("businessCodes", businessPlain);
        File file = new File(path);
        if (file.getParentFile() != null) {
            file.getParentFile().mkdirs();
        }
        java.nio.file.Files.write(file.toPath(),
                com.ruoyi.flink.common.util.Json.write(map).getBytes(StandardCharsets.UTF_8));
    }

    private static double percentile(List<Long> sorted, double p) {
        if (sorted.isEmpty()) {
            return 0D;
        }
        int index = (int) Math.min(sorted.size() - 1, Math.ceil(sorted.size() * p / 100D) - 1);
        return sorted.get(Math.max(0, index)) / 1000D;
    }

    private static double average(List<Long> values) {
        double sum = 0D;
        for (Long value : values) {
            sum += value;
        }
        return sum / values.size();
    }

    /** 供脚本使用：生成常用查询参数组合。 */
    public static Map<String, String> sampleQueries() {
        Map<String, String> map = new LinkedHashMap<String, String>();
        map.put("page", "pageNum=1&pageSize=20");
        map.put("time-range", "pageNum=1&pageSize=20&beginTime=2026-01-01 00:00:00&endTime=2026-12-01 00:00:00");
        map.put("plate", "pageNum=1&pageSize=20&platenumber=${plate}");
        return map;
    }

    /** 便捷入口：用于 shell 脚本。 */
    public static void main(String[] args) throws Exception {
        Map<String, String> opts = new LinkedHashMap<String, String>();
        for (int i = 0; i < args.length; i++) {
            if (args[i].startsWith("--")) {
                String body = args[i].substring(2);
                int eq = body.indexOf('=');
                if (eq > 0) {
                    opts.put(body.substring(0, eq), body.substring(eq + 1));
                } else if (i + 1 < args.length) {
                    opts.put(body, args[++i]);
                }
            }
        }
        System.exit(run(opts));
    }
}
