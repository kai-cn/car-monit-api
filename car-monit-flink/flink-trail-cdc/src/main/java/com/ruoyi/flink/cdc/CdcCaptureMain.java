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
        final AutoCloseable closeable;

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
            LOG.info("运行模式: outbox");
        } else {
            String slot = opts.getOrDefault("slot", "car_monit_search_sync_v2");
            String publication = opts.getOrDefault("publication", "search_sync_v2_pub");
            String offsetFile = opts.getOrDefault("offset-file", "/tmp/cdc-offsets.dat");
            DebeziumCapture.ensureParent(offsetFile);
            assertOffsetContinuity(jdbcUrl, user, password, slot, offsetFile,
                    Boolean.parseBoolean(opts.getOrDefault("allow-fresh-start", "false")));
            Properties props = DebeziumCapture.properties(jdbcUrl, user, password, schema, slot, publication, offsetFile);
            DebeziumCapture capture = new DebeziumCapture(props, publisher, new JsonRecordMapper());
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
     * 位点连续性闸门。两种静默丢数场景都要在这里挡住：
     *
     * <p>① **slot 不存在**：`publication.autocreate.mode=disabled` 只约束 publication，
     * PG connector 在 slot 不存在时会自己 `CREATE_REPLICATION_SLOT`，且从**当前 LSN** 开始。
     * 于是 slot 名打错一个字符 / 换了环境，就会静默丢掉 backfill 期间的全部变更，
     * 日志里只有一行 "Creating replication slot"，验收也照样绿（复审 B-2）。
     * 因此 slot 必须由 DBA 预先建好（§6.2），不存在就拒绝启动。
     *
     * <p>② **位点文件丢失但 slot 有进度**：Debezium 会从当前 WAL 位置开流，中间这段被跳过。
     *
     * <p>两种情况都只能由人确认后加 `--allow-fresh-start=true` 放行，代价是明确承认「丢掉这段」。
     */
    private static void assertOffsetContinuity(String jdbcUrl, String user, String password,
                                               String slot, String offsetFile, boolean allowFreshStart) {
        String confirmedFlushLsn = null;
        boolean slotExists = false;
        try (java.sql.Connection conn = java.sql.DriverManager.getConnection(jdbcUrl, user, password);
             java.sql.PreparedStatement ps = conn.prepareStatement(
                     "SELECT confirmed_flush_lsn::text FROM pg_replication_slots WHERE slot_name = ?")) {
            ps.setString(1, slot);
            try (java.sql.ResultSet rs = ps.executeQuery()) {
                if (rs.next()) {
                    slotExists = true;
                    confirmedFlushLsn = rs.getString(1);
                }
            }
        } catch (java.sql.SQLException e) {
            LOG.warn("无法检查 slot（{}），按首次启动处理", e.getMessage());
            return;
        }
        if (!slotExists && !allowFreshStart) {
            throw new IllegalStateException("复制槽 " + slot + " 不存在。Debezium 会自建一个从**当前 LSN**"
                    + " 开始的槽，backfill 期间的变更会永久丢失且日志无告警。"
                    + " 请先按 §6.2 由 DBA 创建 publication 与 slot；确认要接受丢数再加 --allow-fresh-start=true");
        }
        if (allowFreshStart || new java.io.File(offsetFile).exists()) {
            return;
        }
        if (confirmedFlushLsn != null) {
            throw new IllegalStateException("位点文件 " + offsetFile + " 不存在，但 slot " + slot
                    + " 已有 confirmed_flush_lsn=" + confirmedFlushLsn
                    + "；直接启动会跳过一段 WAL。确认要放弃该段请加 --allow-fresh-start=true");
        }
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
