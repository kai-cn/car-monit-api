/*
 * @description 工具命令行总入口。把联调、校验、地图预览、压测、批量造数收敛到一个可执行包，
 *              避免现场需要记多个 main class。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 * @usage
 *   java -jar flink-trail-tools.jar e2e --duration=40
 *   java -jar flink-trail-tools.jar verify --jdbc-url=... --report=out/report.txt
 *   java -jar flink-trail-tools.jar map --jdbc-url=... --out=out/map.html
 *   java -jar flink-trail-tools.jar loadtest --url=... --threads=16 --duration=60
 */
package com.ruoyi.flink.tools;

import com.ruoyi.flink.simulator.bulk.BulkDataGenerator;
import com.ruoyi.flink.simulator.network.RoadNetworkFactory;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.sql.Connection;
import java.sql.DriverManager;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * 工具总入口。
 */
public final class ToolCli {

    private static final Logger LOG = LoggerFactory.getLogger(ToolCli.class);

    private ToolCli() {
    }

    public static void main(String[] args) throws Exception {
        if (args.length == 0) {
            printUsage();
            System.exit(1);
        }
        String command = args[0];
        Map<String, String> opts = parse(args);
        // 部署期索引前缀覆盖：回灌/派生/对账/重放全部走 SearchTables，这里设一次即全生效。
        // 例：--index-prefix=snapshot=snapshot-flow,fee=fee-records,trail=trail-fitting
        String prefixSpec = opts.get("index-prefix");
        if (prefixSpec != null && !prefixSpec.trim().isEmpty()) {
            LOG.info("索引前缀已覆盖: {}", com.ruoyi.flink.common.search.SearchTables.applyIndexPrefixOverrides(
                    com.ruoyi.flink.common.search.SearchTables.parseIndexPrefixOverrides(prefixSpec)));
        }
        switch (command) {
            case "e2e":
                System.exit(E2ECli.run(opts));
                break;
            case "e2e-real":
                System.exit(RealE2ECli.run(opts));
                break;
            case "job":
                System.exit(JobCli.run(opts));
                break;
            case "seed-dict":
                System.exit(seedDictionary(opts));
                break;
            case "verify":
                System.exit(verify(opts));
                break;
            case "map":
                System.exit(map(opts));
                break;
            case "loadtest":
                System.exit(ApiLoadTestCli.run(opts));
                break;
            case "gen":
                System.exit(generate(opts));
                break;
            case "gen-local":
                System.exit(BulkLocalCli.run(opts));
                break;
            case "es-admin":
                System.exit(EsAdminCli.run(opts));
                break;
            case "es-backfill":
                System.exit(EsBackfillCli.run(opts));
                break;
            case "es-derive":
                System.exit(EsDeriveFieldCli.run(opts));
                break;
            case "dlq-replay":
                System.exit(DlqReplayCli.run(opts));
                break;
            case "dbcheck":
                System.exit(DbCompatCli.run(opts));
                break;
            case "consistency":
                System.exit(ConsistencyCli.run(opts));
                break;
            case "sql":
                System.exit(sql(opts));
                break;
            default:
                printUsage();
                System.exit(1);
        }
    }

    private static int verify(Map<String, String> opts) throws Exception {
        try (Connection conn = connect(opts)) {
            int recentMinutes = Integer.parseInt(opts.getOrDefault("recent-minutes", "0"));
            // 本地 E2E 没有 relay 进程，outbox 必然停在 PENDING；
            // 生产巡检才要求「无积压」，因此显式开关而不是靠默认值猜场景。
            boolean requireDrained = Boolean.parseBoolean(
                    opts.getOrDefault("require-outbox-drained", "true"));
            TrailVerifier.Report report = new TrailVerifier(conn,
                    opts.getOrDefault("schema", "jl_data01"), recentMinutes)
                    .requireOutboxDrained(requireDrained)
                    .verify();
            String text = report.toText();
            System.out.println(text);
            String reportPath = opts.get("report");
            if (reportPath != null) {
                File file = new File(reportPath);
                if (file.getParentFile() != null) {
                    file.getParentFile().mkdirs();
                }
                Files.write(file.toPath(), text.getBytes(StandardCharsets.UTF_8));
            }
            return report.passed ? 0 : 1;
        }
    }

    private static int map(Map<String, String> opts) throws Exception {
        try (Connection conn = connect(opts)) {
            File out = new File(opts.getOrDefault("out", "trail-map-preview.html"));
            MapPreviewGenerator.generate(conn, opts.getOrDefault("schema", "jl_data01"),
                    Integer.parseInt(opts.getOrDefault("limit", "30")), out);
            LOG.info("地图预览已生成: {}", out.getAbsolutePath());
            return 0;
        }
    }

    /** 执行单条/多条 SQL 并打印结果，供运维排查与 perf-sql 脚本使用。 */
    private static int sql(Map<String, String> opts) throws Exception {
        String statement = opts.get("sql");
        if (statement == null) {
            throw new IllegalArgumentException("缺少 --sql");
        }
        try (Connection conn = connect(opts);
             java.sql.Statement st = conn.createStatement()) {
            boolean hasResultSet = st.execute(statement);
            int index = 0;
            while (true) {
                if (hasResultSet) {
                    try (java.sql.ResultSet rs = st.getResultSet()) {
                        java.sql.ResultSetMetaData meta = rs.getMetaData();
                        int columns = meta.getColumnCount();
                        StringBuilder header = new StringBuilder();
                        for (int i = 1; i <= columns; i++) {
                            if (i > 1) {
                                header.append(" | ");
                            }
                            header.append(meta.getColumnLabel(i));
                        }
                        System.out.println(header);
                        while (rs.next()) {
                            StringBuilder row = new StringBuilder();
                            for (int i = 1; i <= columns; i++) {
                                if (i > 1) {
                                    row.append(" | ");
                                }
                                String value = rs.getString(i);
                                row.append(value == null ? "" : value);
                            }
                            System.out.println(row);
                        }
                    }
                } else {
                    System.out.println("UPDATE " + st.getUpdateCount());
                }
                index++;
                hasResultSet = st.getMoreResults();
                if (!hasResultSet && st.getUpdateCount() == -1) {
                    break;
                }
            }
            return 0;
        }
    }

    private static int seedDictionary(Map<String, String> opts) throws Exception {
        String url = opts.get("jdbc-url");
        if (url == null) {
            throw new IllegalArgumentException("缺少 --jdbc-url");
        }
        long seed = Long.parseLong(opts.getOrDefault("seed", "20261202"));
        // schema 必须透传：多环境/多 schema 并存时，漏传会把字典播到默认 schema，
        // 作业读的却是另一个 schema，表现为「字典 0 行、轨迹点解析不出站名」。
        int rows = new com.ruoyi.flink.simulator.bulk.DictionarySeeder(url,
                opts.getOrDefault("jdbc-user", "gaussdb"),
                opts.getOrDefault("jdbc-password", ""),
                opts.getOrDefault("schema", "jl_data01"))
                .seed(RoadNetworkFactory.build(seed));
        System.out.println("字典播种完成: " + rows + " 行");
        return 0;
    }

    private static int generate(Map<String, String> opts) throws Exception {
        long rows = Long.parseLong(opts.getOrDefault("rows", "1000000"));
        int threads = Integer.parseInt(opts.getOrDefault("threads", "2"));
        int days = Integer.parseInt(opts.getOrDefault("days", "90"));
        boolean seedTrails = Boolean.parseBoolean(opts.getOrDefault("seed-trails", "false"));
        boolean bulkIndexMode = Boolean.parseBoolean(opts.getOrDefault("bulk-index-mode", "false"));
        boolean resume = Boolean.parseBoolean(opts.getOrDefault("resume", "false"));
        int vehiclePool = Integer.parseInt(opts.getOrDefault("vehicle-pool", "200000"));
        java.util.Map<String, Long> tableTargets =
                BulkDataGenerator.parseTableTargets(opts.get("table-rows"));
        new BulkDataGenerator(opts.get("jdbc-url"), opts.get("jdbc-user"),
                opts.getOrDefault("jdbc-password", ""), opts.getOrDefault("schema", "jl_data01"),
                Long.parseLong(opts.getOrDefault("seed", "20261202")), days, seedTrails, bulkIndexMode, resume,
                vehiclePool, tableTargets)
                .generate(rows, RoadNetworkFactory.build(), threads);
        return 0;
    }

    private static Connection connect(Map<String, String> opts) throws Exception {
        String url = opts.get("jdbc-url");
        if (url == null) {
            throw new IllegalArgumentException("缺少 --jdbc-url");
        }
        Class.forName("org.postgresql.Driver");
        return DriverManager.getConnection(url, opts.getOrDefault("jdbc-user", "gaussdb"),
                opts.getOrDefault("jdbc-password", ""));
    }

    private static Map<String, String> parse(String[] args) {
        Map<String, String> map = new LinkedHashMap<String, String>();
        for (int i = 1; i < args.length; i++) {
            String arg = args[i];
            if (!arg.startsWith("--")) {
                continue;
            }
            String body = arg.substring(2);
            int eq = body.indexOf('=');
            if (eq > 0) {
                map.put(body.substring(0, eq), body.substring(eq + 1));
            } else if (i + 1 < args.length && !args[i + 1].startsWith("--")) {
                map.put(body, args[++i]);
            } else {
                map.put(body, "true");
            }
        }
        return map;
    }

    private static void printUsage() {
        System.out.println("用法: java -jar flink-trail-tools.jar <command> [options]");
        System.out.println("  e2e       内嵌 Kafka + PostgreSQL 跑通完整轨迹链路");
        System.out.println("  e2e-real  使用外部 Kafka/PostgreSQL/Redis 跑通完整轨迹链路（CI/现场）");
        System.out.println("  job       只提交作业、不造数，数据由外部进程灌入（多进程全链路编排）");
        System.out.println("  seed-dict 向目标库播种路网字典（门架/收费站/服务区/IP）");
        System.out.println("  verify    校验轨迹表与流水表一致性（--recent-minutes=N 只逐点校验最近 N 分钟）");
        System.out.println("  map       生成轨迹地图预览 HTML");
        System.out.println("  loadtest  接口压测");
        System.out.println("  gen       千万级仿真数据批量生成（写入指定 GaussDB）");
        System.out.println("  gen-local 内嵌 PostgreSQL 验证造数脚本并输出吞吐");
        System.out.println("  dbcheck   目标库兼容性自检（临时 schema 跑 DDL + text[]/upsert/分区/unnest）");
        System.out.println("  es-admin  安装 v2 模板、建月索引并维护 -read 读别名（--sync-mapping 给存量索引补新字段）");
        System.out.println("  es-backfill 按天游标把存量回灌进 ES（--table/--from/--to/--dry-run）");
        System.out.println("  es-derive  给存量文档补派生字段且不改版本（--table=trail --field=route_tolls；"
                + "默认只扫缺失文档，支持 --checkpoint/--dlq-file/--replay-dlq/--live-guard）");
        System.out.println("  dlq-replay 把 DLQ 死信按原表重投回 v2 topic（--dry-run 只打印）");
        System.out.println("  consistency 对账 GaussDB 与 ES（--mode=count|ids|sample|repair）");
        System.out.println("  sql       执行 SQL 并打印结果（运维排查/性能基线）");
    }
}
