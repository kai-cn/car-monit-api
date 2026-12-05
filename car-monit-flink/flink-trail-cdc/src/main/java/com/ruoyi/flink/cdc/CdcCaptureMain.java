/*
 * @description CDC 采集进程入口。两种模式：
 *              cdc    —— Debezium + pgoutput，监听 8 张 ODS 流水表；
 *              outbox —— 轮询 search_sync_outbox_v2，适用于 GaussDB 不支持逻辑解码的环境。
 *              两种模式产出同一 v2 契约、同一组 Kafka topic。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 * @usage
 *   java -jar flink-trail-cdc.jar --mode=cdc --bootstrap-servers=127.0.0.1:9092 \
 *        --jdbc-url='jdbc:postgresql://127.0.0.1:5432/ruoyi' --jdbc-user=gaussdb --jdbc-password=gaussdb \
 *        --slot=car_monit_search_sync_v2 --publication=search_sync_v2_pub --offset-file=/data/cdc/offsets.dat
 */
package com.ruoyi.flink.cdc;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.util.HashMap;
import java.util.Map;
import java.util.Properties;

/**
 * 采集进程入口。
 */
public final class CdcCaptureMain {

    private static final Logger LOG = LoggerFactory.getLogger(CdcCaptureMain.class);

    private CdcCaptureMain() {
    }

    public static void main(String[] args) throws Exception {
        Map<String, String> opts = parse(args);
        String mode = opts.getOrDefault("mode", "cdc");
        String bootstrap = opts.getOrDefault("bootstrap-servers", "127.0.0.1:9092");
        String flowTopic = opts.getOrDefault("topic-flow", "search-sync-v2-flow");
        String feeTopic = opts.getOrDefault("topic-fee", "search-sync-v2-fee");
        String trailTopic = opts.getOrDefault("topic-trail", "search-sync-v2-trail");
        String dlqTopic = opts.getOrDefault("dlq-topic", "search-sync-v2-dlq");
        String jdbcUrl = opts.get("jdbc-url");
        if (jdbcUrl == null) {
            throw new IllegalArgumentException("缺少 --jdbc-url");
        }
        String user = opts.getOrDefault("jdbc-user", "gaussdb");
        String password = opts.getOrDefault("jdbc-password", "");
        String schema = opts.getOrDefault("schema", "jl_data01");

        EventPublisher publisher = new EventPublisher(bootstrap, flowTopic, feeTopic, trailTopic, dlqTopic);
        int metricsPort = Integer.parseInt(opts.getOrDefault("metrics-port", "0"));
        long metricsInterval = Long.parseLong(opts.getOrDefault("metrics-interval", "15"));
        final AutoCloseable closeable;
        final CdcMetrics metrics;

        if ("outbox".equals(mode)) {
            int batch = Integer.parseInt(opts.getOrDefault("batch", "200"));
            OutboxRelay relay = new OutboxRelay(jdbcUrl, user, password, schema, batch, publisher);
            Thread thread = new Thread(() -> {
                try {
                    relay.run();
                } catch (Exception e) {
                    LOG.error("Outbox relay 退出", e);
                    System.exit(2);
                }
            }, "outbox-relay-v2");
            thread.setDaemon(false);
            thread.start();
            closeable = relay;
            // outbox 模式没有复制槽，只暴露发布计数与时延
            metrics = new CdcMetrics(null, jdbcUrl, user, password);
            metrics.start(metricsInterval, metricsPort);
            LOG.info("运行模式: outbox");
        } else {
            String slot = opts.getOrDefault("slot", "car_monit_search_sync_v2");
            String publication = opts.getOrDefault("publication", "search_sync_v2_pub");
            String offsetFile = opts.getOrDefault("offset-file", "/tmp/cdc-offsets.dat");
            DebeziumCapture.ensureParent(offsetFile);
            assertSlotExists(jdbcUrl, user, password, slot, offsetFile,
                    Boolean.parseBoolean(opts.getOrDefault("allow-fresh-start", "false")));
            Properties props = DebeziumCapture.properties(jdbcUrl, user, password, schema, slot, publication, offsetFile);
            metrics = new CdcMetrics(slot, jdbcUrl, user, password);
            metrics.start(metricsInterval, metricsPort);
            DebeziumCapture capture = new DebeziumCapture(props, publisher, new JsonRecordMapper(), metrics);
            capture.start();
            // 验收用故障注入（A6）：N 毫秒后把引擎标记为「已死」，但**不退出进程**，
            // 用来证明主循环的 assertAlive 真的会让进程以非 0 退出（B-3）。
            // 不加这个参数时行为与生产完全一致。
            String failAfterMs = opts.get("fail-after-ms");
            if (failAfterMs != null) {
                final long delay = Long.parseLong(failAfterMs);
                Thread injector = new Thread(() -> {
                    try {
                        Thread.sleep(delay);
                    } catch (InterruptedException e) {
                        Thread.currentThread().interrupt();
                        return;
                    }
                    capture.injectFailure(new IllegalStateException(
                            "故障注入：引擎在 " + delay + "ms 后停止（验收用例 A6）"));
                }, "fault-injector");
                injector.setDaemon(true);
                injector.start();
                LOG.warn("已启用故障注入：{}ms 后模拟引擎死亡", delay);
            }
            closeable = capture;
            LOG.info("运行模式: cdc, slot={}, publication={}", slot, publication);
        }

        Runtime.getRuntime().addShutdownHook(new Thread(() -> {
            LOG.info("收到停机信号，正在关闭...");
            try {
                closeable.close();
            } catch (Exception ignored) {
                // ignore
            }
            try {
                metrics.close();
            } catch (Exception ignored) {
                // ignore
            }
            publisher.close();
        }));
        // 主线程不能 join 自己（原来那样会永久阻塞），必须周期性检查子组件存活：
        // CDC 引擎失败后进程要退出，让 compose restart / 告警看到异常，而不是「容器 Up 但没数据」。
        while (true) {
            Thread.sleep(1000L);
            if (closeable instanceof DebeziumCapture) {
                try {
                    ((DebeziumCapture) closeable).assertAlive();
                } catch (RuntimeException e) {
                    // 只抛异常不够：线程池/关闭钩子可能仍持有非守护线程，进程会继续存活。
                    // 必须显式 System.exit，让容器 restart 与告警看到「异常退出」。
                    LOG.error("CDC 采集失败，进程退出: {}", e.getMessage(), e);
                    System.exit(1);
                }
            }
        }
    }

    /**
     * 查 wal_status（PG 13+）。列不存在或权限不足时返回 null，由调用方降级。
     * 单独一个方法是为了让「老内核没有该列」不会拖垮主判据的 SQL。
     */
    private static String queryWalStatus(java.sql.Connection conn, String slot) {
        try (java.sql.PreparedStatement ps = conn.prepareStatement(
                "SELECT wal_status FROM pg_replication_slots WHERE slot_name = ?")) {
            ps.setString(1, slot);
            try (java.sql.ResultSet rs = ps.executeQuery()) {
                return rs.next() ? rs.getString(1) : null;
            }
        } catch (java.sql.SQLException e) {
            // PG 12 及以下没有该列；不是错误
            return null;
        }
    }

    /**
     * 槽是否已不可续读。判据：
     * - `wal_status=lost`（PG 13+，最直接）；
     * - **`restart_lsn IS NULL`**（跨版本充分判据）。
     *
     * <p>注意：**不能**要求 `confirmed_flush_lsn` 也为 NULL。实测 PG 15 的 lost 槽是
     * `restart_lsn=NULL`、`confirmed_flush_lsn=0/1A674B0`（非 NULL）——PG 源码
     * `slot.c:InvalidatePossiblyObsoleteSlot()` 只清 `restart_lsn`，`confirmed_flush` 全程不动。
     * 写成「两个都为 NULL」会让本判据在 PG 12 / GaussDB 老内核上**永远不成立**，
     * 而这正是没有 `wal_status` 列、最需要它的环境。
     */
    private static boolean isWalLost(String walStatus, String restartLsn) {
        if ("lost".equalsIgnoreCase(walStatus)) {
            return true;
        }
        return restartLsn == null;
    }

    /**
     * 启动闸门：**复制槽必须由 DBA 预建**（`deploy/sql/04-cdc-v2.sql` 第 3.5 段）。
     *
     * <p>为什么必须挡：PG connector 在 slot 不存在时会自己 `CREATE_REPLICATION_SLOT`，
     * 且从**当前 LSN** 开始 —— backfill 期间（可能几小时）的变更全部静默丢失，
     * 日志里只有一行 "Creating replication slot"，没有任何告警。
     * `publication.autocreate.mode=disabled` 只管 publication，管不住 slot。
     *
     * <p>**位点文件丢失不再是拒绝条件**（v0.3.5 实测推翻旧假设）：
     * 只要 slot 还在，pgoutput 就从 slot 的 `confirmed_flush_lsn` 续读，不会跳过任何变更。
     * 实测：停采集 → 改一行 → 删位点文件 → 重启，该变更仍被发出（fee offset 48→49，
     * 事件里 `payfee` 与库一致）。所以旧版「位点文件不存在就拒绝启动」是误伤，
     * 已删除——它会把每次换机器/清 /tmp 都变成启动失败，并逼人加放行参数，
     * 反而把下面这个真正危险的检查关掉。
     *
     * <p>确需让 Debezium 自建槽（例如空环境试跑）时加 `--allow-fresh-start=true`，
     * 含义是明确接受「从当前 LSN 开始，丢掉之前那段」。
     */
    private static void assertSlotExists(String jdbcUrl, String user, String password,
                                         String slot, String offsetFile, boolean allowFreshStart) {
        boolean slotExists = false;
        String confirmedFlushLsn = null;
        String restartLsn = null;
        try (java.sql.Connection conn = java.sql.DriverManager.getConnection(jdbcUrl, user, password)) {
            // 主判据必须用**全版本可用**的列：wal_status 是 PG 13 才有的，
            // GaussDB 老内核与 PG 12 上直接查会抛「列不存在」，被 catch 吞掉后
            // 整个闸门（含槽存在性、位点超前检查）会被静默跳过——比不加检查更危险。
            // restart_lsn IS NULL 才是跨版本稳定的「WAL 已被回收」信号。
            try (java.sql.PreparedStatement ps = conn.prepareStatement(
                    "SELECT confirmed_flush_lsn::text, restart_lsn::text FROM pg_replication_slots WHERE slot_name = ?")) {
                ps.setString(1, slot);
                try (java.sql.ResultSet rs = ps.executeQuery()) {
                    if (rs.next()) {
                        slotExists = true;
                        confirmedFlushLsn = rs.getString(1);
                        restartLsn = rs.getString(2);
                    }
                }
            }
            // wal_status 只作为加分项：单独查、失败降级为 null，不影响主判据
            String walStatus = queryWalStatus(conn, slot);
            if (slotExists && isWalLost(walStatus, restartLsn)) {
                if (!allowFreshStart) {
                    throw new IllegalStateException("复制槽 " + slot + " 的 WAL 已被回收"
                            + (walStatus == null ? "" : "（wal_status=" + walStatus + "）")
                            + "：停机期间 WAL 超过 max_slot_wal_keep_size，槽无法再从 restart_lsn 续读。"
                            + " 请删除并重建复制槽，然后重跑 es-backfill 全量回灌；"
                            + "确认接受丢数再加 --allow-fresh-start=true");
                }
                LOG.warn("复制槽 {} 的 WAL 已被回收，已按 --allow-fresh-start 放行："
                        + "这段变更不会同步，需要重跑全量回灌", slot);
            } else if ("unreserved".equalsIgnoreCase(walStatus) || "extended".equalsIgnoreCase(walStatus)) {
                // 还没丢，但下一次 checkpoint 就可能回收：这是「该扩容/该拉起 CDC」的预警
                LOG.warn("复制槽 {} 处于 {} 状态，WAL 随时可能被回收，请尽快恢复消费或调大 "
                        + "max_slot_wal_keep_size", slot, walStatus);
            }
        } catch (java.sql.SQLException e) {
            // 连不上库时不必在这里报错：紧接着 Debezium 自己会以更明确的信息失败
            LOG.warn("无法检查复制槽（{}），交由 Debezium 处理", e.getMessage());
            return;
        }
        if (!slotExists) {
            if (!allowFreshStart) {
                throw new IllegalStateException("复制槽 " + slot + " 不存在。Debezium 会自建一个从**当前 LSN**"
                        + " 开始的槽，backfill 期间的变更会永久丢失且日志无告警。"
                        + " 请先执行 deploy/sql/04-cdc-v2.sql（第 3.5 段会建槽）；"
                        + "确认要接受丢数再加 --allow-fresh-start=true");
            }
            LOG.warn("复制槽 {} 不存在，已按 --allow-fresh-start 放行：Debezium 将从当前 LSN 自建，"
                    + "此前的变更不会同步", slot);
            return;
        }
        // 位点文件存在时，它的 LSN 不能超过槽的 confirmed_flush_lsn：
        // 超过说明这份位点来自**另一个库/另一次建槽**，Debezium 会从该 LSN 开始等，中间的变更全部跳过，
        // 而且**一条日志都不打**（实测：把 lsn 设成 current_wal_lsn+100MB，进程照常 Processing messages，
        // 期间那行 UPDATE 一条都没发出去）。跨环境搬位点文件是最容易踩的一种。
        long offsetLsn = readOffsetLsn(new java.io.File(offsetFile));
        if (offsetLsn > 0 && confirmedFlushLsn != null) {
            long slotLsn = parsePgLsn(confirmedFlushLsn);
            if (slotLsn > 0 && offsetLsn > slotLsn) {
                if (!allowFreshStart) {
                    throw new IllegalStateException("位点文件 " + offsetFile + " 记录的 LSN " + formatLsn(offsetLsn)
                            + " 大于复制槽 " + slot + " 的 confirmed_flush_lsn " + confirmedFlushLsn
                            + "：位点很可能来自另一个库/另一次建槽，直接启动会静默跳过这段变更。"
                            + " 请删除位点文件从槽位续读，或确认接受丢数后加 --allow-fresh-start=true");
                }
                LOG.warn("位点 LSN {} 超过槽位 {}，已按 --allow-fresh-start 放行：中间的变更不会同步",
                        formatLsn(offsetLsn), confirmedFlushLsn);
            }
        }
    }

    /**
     * 从 Debezium 的文件位点里取 LSN。
     *
     * <p>文件是 Java 序列化的 Map，值里嵌着 JSON（`{"lsn":350526380640,...}`）。
     * 不做反序列化（类路径不在），按 ISO-8859-1 逐字节读再正则取 `lsn`/`lsn_proc`/`lsn_commit` 的最大值——
     * 只用于「位点是否超前」这一个判断，取不到就返回 -1 跳过检查，不影响启动。
     */
    static long readOffsetLsn(java.io.File file) {
        if (!file.isFile() || file.length() == 0 || file.length() > 8L * 1024 * 1024) {
            return -1L;
        }
        try {
            byte[] bytes = java.nio.file.Files.readAllBytes(file.toPath());
            String text = new String(bytes, java.nio.charset.StandardCharsets.ISO_8859_1);
            java.util.regex.Matcher m = java.util.regex.Pattern
                    .compile("\"lsn(?:_proc|_commit)?\"\\s*:\\s*(\\d{6,19})").matcher(text);
            long max = -1L;
            while (m.find()) {
                max = Math.max(max, Long.parseLong(m.group(1)));
            }
            return max;
        } catch (Exception e) {
            LOG.warn("无法解析位点文件 {}（{}），跳过 LSN 超前检查", file, e.getMessage());
            return -1L;
        }
    }

    /** `51/9CFF0C08` → long；解析失败返回 -1。 */
    static long parsePgLsn(String lsn) {
        if (lsn == null) {
            return -1L;
        }
        int slash = lsn.indexOf('/');
        if (slash <= 0) {
            return -1L;
        }
        try {
            long hi = Long.parseLong(lsn.substring(0, slash), 16);
            long lo = Long.parseLong(lsn.substring(slash + 1), 16);
            return (hi << 32) | lo;
        } catch (NumberFormatException e) {
            return -1L;
        }
    }

    private static String formatLsn(long lsn) {
        return Long.toHexString(lsn >>> 32).toUpperCase() + "/" + Long.toHexString(lsn & 0xFFFFFFFFL).toUpperCase();
    }

    private static Map<String, String> parse(String[] args) {
        Map<String, String> map = new HashMap<String, String>();
        for (String arg : args) {
            if (!arg.startsWith("--")) {
                continue;
            }
            int eq = arg.indexOf('=');
            if (eq > 0) {
                map.put(arg.substring(2, eq), arg.substring(eq + 1));
            } else {
                map.put(arg.substring(2), "true");
            }
        }
        return map;
    }
}
