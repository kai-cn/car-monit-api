/*
 * @description 接口压测器。零外部依赖（JDK HttpURLConnection），可直接在客户现场运行；
 *              统计 QPS、P50/P95/P99、错误率与状态码分布，用于验证 8 亿级流水查询接口的时延目标。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 * @usage java -jar flink-trail-tools.jar loadtest --url=http://127.0.0.1:9902/base/snapshotflow/list --threads=16 --duration=60 --query="pageNum=1&pageSize=20"
 */
package com.ruoyi.flink.tools;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.BufferedReader;
import java.io.InputStreamReader;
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
        int threads = Integer.parseInt(opts.getOrDefault("threads", "8"));
        int durationSeconds = Integer.parseInt(opts.getOrDefault("duration", "30"));
        int timeoutMs = Integer.parseInt(opts.getOrDefault("timeout", "10000"));
        String method = opts.getOrDefault("method", "GET");
        String body = opts.getOrDefault("body", null);

        String fullUrl = query.isEmpty() ? url : url + (url.contains("?") ? "&" : "?") + query;
        LOG.info("压测目标: {} {}，线程={}，时长={}s", method, fullUrl, threads, durationSeconds);

        AtomicBoolean running = new AtomicBoolean(true);
        AtomicLong total = new AtomicLong();
        AtomicLong errors = new AtomicLong();
        AtomicLong bytes = new AtomicLong();
        Map<Integer, AtomicLong> statusCounts = new ConcurrentHashMap<Integer, AtomicLong>();
        List<List<Long>> perThreadLatency = new ArrayList<List<Long>>();
        for (int i = 0; i < threads; i++) {
            perThreadLatency.add(Collections.synchronizedList(new ArrayList<Long>()));
        }

        CountDownLatch start = new CountDownLatch(1);
        List<Thread> workers = new ArrayList<Thread>();
        for (int i = 0; i < threads; i++) {
            final int index = i;
            Thread worker = new Thread(() -> {
                try {
                    start.await();
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                    return;
                }
                while (running.get()) {
                    long begin = System.nanoTime();
                    HttpURLConnection connection = null;
                    try {
                        connection = (HttpURLConnection) new URL(fullUrl).openConnection();
                        connection.setRequestMethod(method);
                        connection.setConnectTimeout(timeoutMs);
                        connection.setReadTimeout(timeoutMs);
                        connection.setRequestProperty("Accept", "application/json");
                        if (body != null) {
                            connection.setDoOutput(true);
                            connection.setRequestProperty("Content-Type", "application/json");
                            connection.getOutputStream().write(body.getBytes(StandardCharsets.UTF_8));
                        }
                        int status = connection.getResponseCode();
                        statusCounts.computeIfAbsent(status, k -> new AtomicLong()).incrementAndGet();
                        java.io.InputStream in = status >= 400 ? connection.getErrorStream() : connection.getInputStream();
                        long read = 0;
                        if (in != null) {
                            try (BufferedReader reader = new BufferedReader(new InputStreamReader(in, StandardCharsets.UTF_8))) {
                                char[] buffer = new char[4096];
                                int n;
                                while ((n = reader.read(buffer)) >= 0) {
                                    read += n;
                                }
                            }
                        }
                        bytes.addAndGet(read);
                        if (status >= 400) {
                            errors.incrementAndGet();
                        }
                        perThreadLatency.get(index).add((System.nanoTime() - begin) / 1000L);
                        total.incrementAndGet();
                    } catch (Exception e) {
                        errors.incrementAndGet();
                        total.incrementAndGet();
                        perThreadLatency.get(index).add((System.nanoTime() - begin) / 1000L);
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
        Thread.sleep(durationSeconds * 1000L);
        running.set(false);
        for (Thread worker : workers) {
            worker.join(5000L);
        }
        long elapsed = System.currentTimeMillis() - startAt;

        List<Long> all = new ArrayList<Long>();
        for (List<Long> list : perThreadLatency) {
            all.addAll(list);
        }
        Collections.sort(all);
        long totalRequests = total.get();
        double seconds = Math.max(1L, elapsed) / 1000D;

        StringBuilder sb = new StringBuilder();
        sb.append("==================== 接口压测报告 ====================\n");
        sb.append("目标: ").append(fullUrl).append('\n');
        sb.append(String.format("并发线程: %d，时长: %.1fs，总请求: %d，QPS: %.1f%n",
                threads, seconds, totalRequests, totalRequests / seconds));
        sb.append(String.format("错误数: %d（%.2f%%），响应总字节: %d%n",
                errors.get(), totalRequests == 0 ? 0D : errors.get() * 100D / totalRequests, bytes.get()));
        sb.append("状态码分布: ").append(statusCounts).append('\n');
        if (!all.isEmpty()) {
            sb.append(String.format("时延(ms): P50=%.1f P90=%.1f P95=%.1f P99=%.1f Max=%.1f Avg=%.1f%n",
                    percentile(all, 50), percentile(all, 90), percentile(all, 95),
                    percentile(all, 99), all.get(all.size() - 1) / 1000D, average(all) / 1000D));
        }
        System.out.println(sb.toString());
        return errors.get() == 0 ? 0 : 2;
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
        map.put("plate", "pageNum=1&pageSize=20&platenumber=赣");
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
