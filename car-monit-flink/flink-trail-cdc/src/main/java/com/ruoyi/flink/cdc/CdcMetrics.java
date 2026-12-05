/*
 * @description CDC 可观测性：复制槽积压 + 事件时延，Prometheus 文本格式暴露，同时按行打 JSON 日志。
 *
 *              为什么需要：Spec §7 的结论是「失败退出可观测，积压不可观测」——
 *              槽被 PG 作废（wal_status=lost）时进程还活着，容器显示 Up，只有日志里一行 WARN；
 *              而没有 lag 指标就无法回答「现在是同步慢，还是根本没在同步」。
 *
 *              指标口径（与 Spec §7 对齐）：
 *                cdc_slot_unconfirmed_bytes —— pg_current_wal_lsn - confirmed_flush_lsn，**真实消费积压**；
 *                cdc_slot_retained_bytes    —— pg_current_wal_lsn - restart_lsn，WAL 保留量（逼近上限会被作废）；
 *                cdc_slot_wal_status        —— reserved/extended/unreserved/lost，lost 必须告警；
 *                cdc_event_lag_ms           —— now - commitTime，最近一条的瞬时值；
 *                cdc_event_lag_ms_p99       —— 滑动窗口 p99（1024 样本），Spec 要求 p99 而不是瞬时值。
 *
 *              刻意不引 micrometer/prometheus client：本模块只依赖 slf4j + JDK，
 *              加一个 client 会把 JDK 8 的构建面撑大，而这里只需要一个 /metrics 文本端点。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.cdc;

import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import com.sun.net.httpserver.HttpServer;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.IOException;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.util.Arrays;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.atomic.AtomicReference;

/**
 * CDC 指标采集器（线程安全）。
 */
public final class CdcMetrics implements AutoCloseable {

    private static final Logger LOG = LoggerFactory.getLogger(CdcMetrics.class);

    /** 时延样本窗口：1024 个样本足够算 p99，且内存固定。 */
    private static final int LAG_WINDOW = 1024;

    private final String slot;
    private final String jdbcUrl;
    private final String user;
    private final String password;

    private final AtomicLong published = new AtomicLong();
    private final AtomicLong failed = new AtomicLong();
    private final AtomicLong dlq = new AtomicLong();

    private final AtomicLong unconfirmedBytes = new AtomicLong(-1L);
    private final AtomicLong retainedBytes = new AtomicLong(-1L);
    private final AtomicInteger slotActive = new AtomicInteger(-1);
    private final AtomicReference<String> walStatus = new AtomicReference<String>("unknown");
    private final AtomicLong lastLagMs = new AtomicLong(-1L);

    /** 环形缓冲：写入覆盖最旧样本，读取时复制一份排序，避免锁住采集线程。 */
    private final long[] lagSamples = new long[LAG_WINDOW];
    private final AtomicInteger lagCount = new AtomicInteger();
    private final AtomicInteger lagCursor = new AtomicInteger();

    private ScheduledExecutorService scheduler;
    private HttpServer httpServer;
    private volatile boolean versionChecked;
    private volatile boolean hasWalStatus = true;
    /** 采样失败只告警一次，避免 15s 一条把日志刷满；但不能与列探测共用标志。 */
    private volatile boolean warnedOnce;

    public CdcMetrics(String slot, String jdbcUrl, String user, String password) {
        this.slot = slot;
        this.jdbcUrl = jdbcUrl;
        this.user = user;
        this.password = password;
    }

    /**
     * 启动周期采样与可选的 /metrics 端点。
     *
     * @param intervalSeconds 采样间隔
     * @param port            HTTP 端口；<=0 表示不开放端点（只打日志）
     */
    public void start(long intervalSeconds, int port) {
        if (slot != null) {
            scheduler = Executors.newSingleThreadScheduledExecutor(r -> {
                Thread t = new Thread(r, "cdc-metrics");
                t.setDaemon(true);
                return t;
            });
            scheduler.scheduleWithFixedDelay(this::sampleSlot, 0L, Math.max(5L, intervalSeconds), TimeUnit.SECONDS);
        }
        if (port > 0) {
            try {
                httpServer = HttpServer.create(new InetSocketAddress(port), 0);
                httpServer.createContext("/metrics", new HttpHandler() {
                    @Override
                    public void handle(HttpExchange exchange) throws IOException {
                        byte[] body = text().getBytes(StandardCharsets.UTF_8);
                        exchange.getResponseHeaders().set("Content-Type", "text/plain; version=0.0.4; charset=utf-8");
                        exchange.sendResponseHeaders(200, body.length);
                        OutputStream out = exchange.getResponseBody();
                        try {
                            out.write(body);
                        } finally {
                            out.close();
                        }
                    }
                });
                httpServer.setExecutor(Executors.newSingleThreadExecutor(r -> {
                    Thread t = new Thread(r, "cdc-metrics-http");
                    t.setDaemon(true);
                    return t;
                }));
                httpServer.start();
                LOG.info("CDC 指标端点已启动: http://0.0.0.0:{}/metrics", port);
            } catch (IOException e) {
                // 端口被占不该阻断采集：指标是旁路，主链路优先
                LOG.warn("无法启动指标端点（端口 {}）：{}，仅保留日志输出", port, e.getMessage());
            }
        }
    }

    public void recordPublished(long lagMs) {
        published.incrementAndGet();
        if (lagMs >= 0) {
            lastLagMs.set(lagMs);
            int index = lagCursor.getAndIncrement();
            lagSamples[Math.floorMod(index, LAG_WINDOW)] = lagMs;
            if (lagCount.get() < LAG_WINDOW) {
                lagCount.incrementAndGet();
            }
        }
    }

    public void recordFailed() {
        failed.incrementAndGet();
    }

    public void recordDlq() {
        dlq.incrementAndGet();
    }

    /** 采样一次复制槽状态；任何异常只告警一次，不影响主链路。 */
    private void sampleSlot() {
        try (Connection conn = DriverManager.getConnection(jdbcUrl, user, password)) {
            boolean withWalStatus = hasWalStatusColumn(conn);
            String sql = "SELECT active, "
                    + (withWalStatus ? "wal_status, " : "NULL, ")
                    + "pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn)::bigint, "
                    + "pg_wal_lsn_diff(pg_current_wal_lsn(), confirmed_flush_lsn)::bigint "
                    + "FROM pg_replication_slots WHERE slot_name = ?";
            try (PreparedStatement ps = conn.prepareStatement(sql)) {
                ps.setString(1, slot);
                try (ResultSet rs = ps.executeQuery()) {
                    if (rs.next()) {
                        slotActive.set(rs.getBoolean(1) ? 1 : 0);
                        walStatus.set(withWalStatus ? rs.getString(2) : "n/a");
                        // restart_lsn 为 NULL 时 pg_wal_lsn_diff 返回 NULL，getLong 会读成 0——
                        // 那会在「槽已失效」时报告「保留 0 字节，很健康」，是最误导的读数
                        retainedBytes.set(nullToMinusOne(rs, 3));
                        unconfirmedBytes.set(nullToMinusOne(rs, 4));
                        LOG.info("{{\"metric\":\"cdc_slot\",\"slot\":\"{}\",\"active\":{},\"wal_status\":\"{}\","
                                        + "\"retained_bytes\":{},\"unconfirmed_bytes\":{},\"lag_ms\":{},\"lag_p99_ms\":{}}}",
                                slot, slotActive.get(), walStatus.get(), retainedBytes.get(),
                                unconfirmedBytes.get(), lastLagMs.get(), lagP99());
                    } else {
                        // 槽不存在：不是指标故障，是「CDC 未就绪」，用 -1 明确表达
                        walStatus.set("missing");
                        slotActive.set(-1);
                        retainedBytes.set(-1L);
                        unconfirmedBytes.set(-1L);
                    }
                }
            }
        } catch (Exception e) {
            // 不能用 versionChecked 做哨兵：它由列探测置位，成功过一次之后就再也不会告警，
            // 后续真正失败（函数不存在/权限/连接断）会永久静默
            if (!warnedOnce) {
                warnedOnce = true;
                LOG.warn("复制槽指标采样失败（将保持 -1）：{}", e.getMessage());
            } else {
                LOG.debug("复制槽指标采样失败: {}", e.getMessage());
            }
        }
    }

    /** PG 12 及以下没有 wal_status 列，直接查会整条 SQL 报错。 */
    private boolean hasWalStatusColumn(Connection conn) {
        if (versionChecked) {
            return hasWalStatus;
        }
        try (java.sql.Statement st = conn.createStatement();
             ResultSet rs = st.executeQuery("SHOW server_version_num")) {
            if (rs.next()) {
                hasWalStatus = Integer.parseInt(rs.getString(1)) >= 130000;
            }
        } catch (Exception e) {
            hasWalStatus = false;
        }
        versionChecked = true;
        return hasWalStatus;
    }

    /** NULL → -1：指标里的 -1 表示「不可用」，0 表示「真的是 0」。 */
    private static long nullToMinusOne(ResultSet rs, int column) throws Exception {
        long value = rs.getLong(column);
        return rs.wasNull() ? -1L : value;
    }

    /** 滑动窗口 p99（样本不足时退化为最大值，避免小样本报 0）。 */
    public long lagP99() {
        int count = lagCount.get();
        if (count == 0) {
            return -1L;
        }
        long[] copy = new long[count];
        int cursor = lagCursor.get();
        for (int i = 0; i < count; i++) {
            copy[i] = lagSamples[Math.floorMod(cursor - count + i, LAG_WINDOW)];
        }
        Arrays.sort(copy);
        int index = (int) Math.ceil(count * 0.99) - 1;
        if (index < 0) {
            index = 0;
        }
        if (index >= count) {
            index = count - 1;
        }
        return copy[index];
    }

    /** Prometheus 文本格式。 */
    public String text() {
        StringBuilder out = new StringBuilder(1024);
        out.append("# HELP cdc_published_total 已发布变更事件数\n")
                .append("# TYPE cdc_published_total counter\n")
                .append("cdc_published_total ").append(published.get()).append('\n')
                .append("# HELP cdc_failed_total 解析/投影失败数\n")
                .append("# TYPE cdc_failed_total counter\n")
                .append("cdc_failed_total ").append(failed.get()).append('\n')
                .append("# HELP cdc_dlq_total 进入死信的事件数\n")
                .append("# TYPE cdc_dlq_total counter\n")
                .append("cdc_dlq_total ").append(dlq.get()).append('\n')
                .append("# HELP cdc_event_lag_ms 最近一条事件的 commitTime 时延\n")
                .append("# TYPE cdc_event_lag_ms gauge\n")
                .append("cdc_event_lag_ms ").append(lastLagMs.get()).append('\n')
                .append("# HELP cdc_event_lag_ms_p99 滑动窗口 p99 时延\n")
                .append("# TYPE cdc_event_lag_ms_p99 gauge\n")
                .append("cdc_event_lag_ms_p99 ").append(lagP99()).append('\n');
        if (slot != null) {
            String label = "{slot=\"" + slot + "\"}";
            out.append("# HELP cdc_slot_unconfirmed_bytes 未确认的 WAL 字节数（真实消费积压）\n")
                    .append("# TYPE cdc_slot_unconfirmed_bytes gauge\n")
                    .append("cdc_slot_unconfirmed_bytes").append(label).append(' ').append(unconfirmedBytes.get()).append('\n')
                    .append("# HELP cdc_slot_retained_bytes 槽保留的 WAL 字节数\n")
                    .append("# TYPE cdc_slot_retained_bytes gauge\n")
                    .append("cdc_slot_retained_bytes").append(label).append(' ').append(retainedBytes.get()).append('\n')
                    .append("# HELP cdc_slot_active 槽是否被消费端占用\n")
                    .append("# TYPE cdc_slot_active gauge\n")
                    .append("cdc_slot_active").append(label).append(' ').append(slotActive.get()).append('\n')
                    .append("# HELP cdc_slot_wal_status 槽状态 1=reserved 0.5=extended 0.2=unreserved 0=lost -1=missing/unknown\n")
                    .append("# TYPE cdc_slot_wal_status gauge\n")
                    .append("cdc_slot_wal_status").append(label).append(' ').append(walStatusCode()).append('\n');
        }
        return out.toString();
    }

    private double walStatusCode() {
        String status = walStatus.get();
        if ("reserved".equals(status)) {
            return 1.0;
        }
        if ("extended".equals(status)) {
            return 0.5;
        }
        if ("unreserved".equals(status)) {
            return 0.2;
        }
        if ("lost".equals(status)) {
            return 0.0;
        }
        return -1.0;
    }

    public String walStatus() {
        return walStatus.get();
    }

    public long unconfirmedBytes() {
        return unconfirmedBytes.get();
    }

    @Override
    public void close() {
        if (scheduler != null) {
            scheduler.shutdownNow();
        }
        if (httpServer != null) {
            httpServer.stop(0);
        }
    }
}
