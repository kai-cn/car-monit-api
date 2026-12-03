/*
 * @description ES 同步命令行入口。把「建索引 / 增量同步 / 全量回灌 / 对账 / 压测 / 自检」
 *              收敛成一个可执行的 jar，运维只需要 JDBC + ES 地址，不需要拉起 Spring 或 Flink。
 *              用法见 docs/flink/10-ES检索索引与一致性.md。
 * @author claude-sonnet-4.5
 * @date 2026-12-03
 */
package com.ruoyi.flink.es;

import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.es.SearchDocBuilder;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.time.LocalDate;
import java.time.YearMonth;
import java.time.ZoneId;
import java.util.Arrays;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * ES 同步与验证命令行。
 */
public final class EsCli {

    private static final Logger LOG = LoggerFactory.getLogger(EsCli.class);
    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");

    private EsCli() {
    }

    public static void main(String[] args) {
        if (args.length == 0) {
            usage();
            System.exit(2);
        }
        String command = args[0];
        String[] rest = Arrays.copyOfRange(args, 1, args.length);
        EsConfig config = EsConfig.parse(rest);
        EsHttpClient client = new EsHttpClient(config.get("es.url"), config.get("es.username", null),
                config.get("es.password", null), config.getInt("es.connect.timeout.ms"),
                config.getInt("es.read.timeout.ms"));
        EsIndexAdmin admin = new EsIndexAdmin(client, config.getInt("es.shards"), config.getInt("es.replicas"));
        try {
            switch (command) {
                case "init":
                    init(config, client, admin);
                    break;
                case "relay":
                    relay(config, client, admin);
                    break;
                case "backfill":
                    backfill(config, client, admin);
                    break;
                case "reconcile":
                    reconcile(config, client);
                    break;
                case "bench":
                    bench(config, client);
                    break;
                case "doctor":
                    doctor(config, client);
                    break;
                default:
                    usage();
                    System.exit(2);
            }
        } catch (Exception e) {
            LOG.error("命令执行失败: {} -> {}", command, e.getMessage(), e);
            System.exit(1);
        }
    }

    /** 建模板 + 预建月索引（默认覆盖最近 13 个月 + 未来 2 个月）。 */
    private static void init(EsConfig config, EsHttpClient client, EsIndexAdmin admin) throws Exception {
        JsonNode info = client.info();
        LOG.info("ES 连接成功: {} 版本 {}", config.get("es.url"), info.path("version").path("number").asText());
        admin.installTemplates();
        LOG.info("索引模板已写入: snapshot-flow / fee-records / trail-fitting");
        int months = config.getInt("es.bootstrap.months");
        YearMonth current = YearMonth.from(LocalDate.now(ZONE));
        for (String family : EsReconciler.allFamilies()) {
            int created = admin.ensureRange(family, current.minusMonths(months - 1L), current.plusMonths(2));
            // 预建会把写别名逐月接管，最后停在未来的空索引上；这里收敛回当月
            admin.pinWriteAlias(family, current);
            LOG.info("索引族 {}: 新建 {} 个月索引，读别名 {}，写别名 -> {}",
                    family, created, EsIndexAdmin.readAlias(family),
                    EsIndexAdmin.monthlyIndex(family, current));
        }
    }

    private static void relay(EsConfig config, EsHttpClient client, EsIndexAdmin admin) throws Exception {
        admin.installTemplates();
        final OutboxRelay relay = new OutboxRelay(config, client, admin);
        Runtime.getRuntime().addShutdownHook(new Thread(new Runnable() {
            @Override
            public void run() {
                relay.stop();
            }
        }, "es-relay-shutdown"));
        try {
            relay.run();
        } finally {
            relay.close();
        }
    }

    private static void backfill(EsConfig config, EsHttpClient client, EsIndexAdmin admin) throws Exception {
        admin.installTemplates();
        EsBackfill backfill = new EsBackfill(config, client, admin);
        long written = backfill.run();
        System.out.println("回灌写入文档数: " + written);
    }

    private static void reconcile(EsConfig config, EsHttpClient client) throws Exception {
        EsReconciler reconciler = new EsReconciler(config, client);
        String table = config.get("reconcile.table", "");
        List<String> families = table.isEmpty()
                ? EsReconciler.allFamilies()
                : Arrays.asList(table);
        List<EsReconciler.BucketResult> results = reconciler.run(families);
        long drift = 0;
        long total = 0;
        System.out.println("| 索引族 | 桶开始 | DB 条数 | ES 条数 | 差异 | 结论 |");
        System.out.println("|---|---|---:|---:|---:|---|");
        for (EsReconciler.BucketResult result : results) {
            total++;
            if (!result.ok()) {
                drift++;
            }
            System.out.println(String.format(Locale.ROOT, "| %s | %s | %d | %d | %d | %s |",
                    result.table(), result.start(), result.dbCount(), result.esCount(), result.diff(),
                    result.ok() ? "OK" : "DRIFT"));
        }
        System.out.println(String.format(Locale.ROOT, "%n对账桶数 %d，漂移桶 %d，漂移率 %.2f%%",
                total, drift, total == 0 ? 0d : drift * 100d / total));
        if (drift > 0) {
            System.exit(1);
        }
    }

    private static void bench(EsConfig config, EsHttpClient client) throws Exception {
        EsQueryBench bench = new EsQueryBench(config, client);
        Map<String, EsQueryBench.QueryStat> stats = bench.run();
        String report = bench.report(stats);
        System.out.println(report);
    }

    /** 自检：ES 可达、模板/别名就绪、outbox 积压量、DLQ 未处理量。 */
    private static void doctor(EsConfig config, EsHttpClient client) throws Exception {
        JsonNode health = client.health();
        System.out.println("ES 集群状态: " + health.path("status").asText()
                + " 节点数: " + health.path("number_of_nodes").asInt());
        for (String family : EsReconciler.allFamilies()) {
            String alias = EsIndexAdmin.readAlias(family);
            long count;
            try {
                count = client.count(alias, null);
            } catch (Exception e) {
                count = -1;
            }
            System.out.println(String.format(Locale.ROOT, "%-16s 读别名 %-24s 文档数 %s",
                    family, alias, count < 0 ? "不可用（未建索引）" : String.valueOf(count)));
        }
        Class.forName("org.postgresql.Driver");
        try (java.sql.Connection conn = java.sql.DriverManager.getConnection(
                config.jdbcUrl(), config.jdbcUser(), config.jdbcPassword());
             java.sql.Statement st = conn.createStatement()) {
            try (java.sql.ResultSet rs = st.executeQuery("SELECT status, count(*) FROM "
                    + config.schema() + ".search_sync_outbox GROUP BY status ORDER BY status")) {
                System.out.println("Outbox 状态分布:");
                while (rs.next()) {
                    System.out.println("  " + rs.getString(1) + " = " + rs.getLong(2));
                }
            }
            try (java.sql.ResultSet rs = st.executeQuery("SELECT count(*) FROM "
                    + config.schema() + ".search_sync_dlq WHERE resolved = false")) {
                if (rs.next()) {
                    System.out.println("未处理死信: " + rs.getLong(1));
                }
            }
        }
        System.out.println("索引族: " + SearchDocBuilder.TABLE_SNAPSHOT + " / "
                + SearchDocBuilder.TABLE_FEE + " / " + SearchDocBuilder.TABLE_TRAIL);
    }

    private static void usage() {
        System.out.println("用法: java -jar flink-trail-es-1.0.0.jar <command> [--key=value ...]");
        System.out.println("命令:");
        System.out.println("  init       建索引模板 + 预建月索引");
        System.out.println("  relay      增量同步 outbox → ES（常驻，可 --once）");
        System.out.println("  backfill   从 GaussDB 全量回灌（--backfill.table/--backfill.days）");
        System.out.println("  reconcile  按时间桶对账（--reconcile.days/--reconcile.repair=true）");
        System.out.println("  bench      检索压测（--bench.threads/--bench.duration.seconds）");
        System.out.println("  doctor     自检（ES 可达/别名/outbox 积压/死信）");
        System.out.println("通用参数: --es.url= --es.username= --es.password= --jdbc.url= --jdbc.username= --jdbc.password=");
    }
}
