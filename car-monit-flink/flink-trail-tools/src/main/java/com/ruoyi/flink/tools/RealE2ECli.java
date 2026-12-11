/*
 * @description 真实中间件端到端联调。与 e2e 的区别：Kafka、GaussDB 兼容库、Redis 全部是外部实例
 *              （CI service container / docker compose / 现场环境），不再内嵌启动。
 *              用途：验证「作业代码在真实 broker + 真实数据库上」的行为，而不是内嵌环境的特例。
 *
 *              链路：模拟器 → 真实 Kafka → Flink(mini-cluster) → 真实 PG/GaussDB + Redis → 校验。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 * @usage
 *   java -jar flink-trail-tools.jar e2e-real \
 *     --kafka-bootstrap=127.0.0.1:9092 \
 *     --jdbc-url='jdbc:postgresql://127.0.0.1:5432/ruoyi?currentSchema=jl_data01' \
 *     --jdbc-user=gaussdb --jdbc-password=*** \
 *     --init-db=true --duration=60 --rate=8 --out=target/e2e-real
 */
package com.ruoyi.flink.tools;

import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.network.RoadNetwork;
import com.ruoyi.flink.job.TrailPipelineJob;
import com.ruoyi.flink.simulator.SimulatorCli;
import com.ruoyi.flink.simulator.bulk.DictionarySeeder;
import com.ruoyi.flink.simulator.network.RoadNetworkFactory;
import org.apache.flink.core.execution.JobClient;
import org.apache.flink.streaming.api.environment.StreamExecutionEnvironment;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.sql.Connection;
import java.sql.DriverManager;
import java.util.Map;

/**
 * 真实中间件端到端联调执行器。
 */
public final class RealE2ECli {

    private static final Logger LOG = LoggerFactory.getLogger(RealE2ECli.class);

    private RealE2ECli() {
    }

    public static int run(Map<String, String> opts) throws Exception {
        String jdbcUrl = required(opts, "jdbc-url");
        String jdbcUser = opts.getOrDefault("jdbc-user", "gaussdb");
        String jdbcPassword = opts.getOrDefault("jdbc-password", "");
        String kafkaBootstrap = required(opts, "kafka-bootstrap");
        String schema = opts.getOrDefault("schema", "jl_data01");
        int duration = intOf(opts, "duration", 40);
        double rate = doubleOf(opts, "rate", 6D);
        int drainSeconds = intOf(opts, "drain", 25);
        long seed = longOf(opts, "seed", 20261202L);
        File outDir = new File(opts.getOrDefault("out", "target/e2e-real"));
        if (!outDir.exists() && !outDir.mkdirs()) {
            throw new IllegalStateException("无法创建输出目录: " + outDir);
        }
        LOG.info("==== 真实中间件 E2E: kafka={}, jdbc={}, schema={} ====", kafkaBootstrap, jdbcUrl, schema);

        Class.forName("org.postgresql.Driver");
        if (Boolean.parseBoolean(opts.getOrDefault("init-db", "false"))) {
            File sqlDir = resolveSqlDir(opts.get("sql-dir"));
            try (Connection conn = DriverManager.getConnection(jdbcUrl, jdbcUser, jdbcPassword)) {
                // 05 必须一起执行：轨迹 Sink 与事实行同事务写 outbox，
                // 缺表会让整个事务回滚（表现为「流水有数、轨迹表 0 行」）。
                for (String file : new String[]{"01-base-tables.sql", "02-trail-tables.sql",
                        "03-indexes.sql", "05-outbox-v2.sql"}) {
                    SqlRunner.executeFile(conn, new File(sqlDir, file));
                }
            }
            LOG.info("建表脚本执行完成: {}", sqlDir.getAbsolutePath());
        }

        RoadNetwork network = RoadNetworkFactory.build(seed);
        int dictionaryRows = new DictionarySeeder(jdbcUrl, jdbcUser, jdbcPassword).seed(network);
        LOG.info("字典播种完成: {} 行", dictionaryRows);

        String[] args = jobArgs(opts, jdbcUrl, jdbcUser, jdbcPassword, kafkaBootstrap, schema);
        PipelineOptions options = PipelineOptions.fromArgs(args);
        StreamExecutionEnvironment env = StreamExecutionEnvironment.createLocalEnvironment(options.parallelism());
        TrailPipelineJob.build(env, options);
        JobClient jobClient = env.executeAsync();
        LOG.info("Flink 作业已提交: {}", jobClient.getJobID());

        try {
            Thread.sleep(3000L);
            Thread simulator = new Thread(() -> {
                try {
                    SimulatorCli.main(new String[]{
                            "--bootstrap=" + kafkaBootstrap,
                            "--topic=" + options.rawTopic(),
                            "--duration=" + duration,
                            "--rate=" + rate,
                            "--seed=" + seed,
                            "--time-scale=" + opts.getOrDefault("time-scale", "20"),
                            "--dup-rate=" + opts.getOrDefault("dup-rate", "0.03"),
                            "--late-rate=" + opts.getOrDefault("late-rate", "0.06"),
                            "--late-seconds=" + opts.getOrDefault("late-seconds", "45")
                    });
                } catch (Exception e) {
                    LOG.error("模拟器异常退出", e);
                }
            }, "simulator");
            simulator.start();
            simulator.join();
            LOG.info("模拟生产结束，等待 {}s 让轨迹闭合与落库…", drainSeconds);
            Thread.sleep(drainSeconds * 1000L);
        } finally {
            try {
                jobClient.cancel().get();
            } catch (Exception e) {
                LOG.warn("作业取消失败（可能已自行结束）: {}", e.getMessage());
            }
        }

        try (Connection conn = DriverManager.getConnection(jdbcUrl, jdbcUser, jdbcPassword)) {
            // 本链路止于「轨迹表 + Outbox」，没有 relay 进程，事件必然停在 PENDING；
            // 「无积压」在这里没有意义，关掉以免把正常结果判成 FAIL（relay 由 cdc-acceptance.sh 覆盖）
            TrailVerifier.Report report = new TrailVerifier(conn, schema)
                    .requireOutboxDrained(false).verify();
            String text = report.toText();
            System.out.println(text);
            Files.write(new File(outDir, "verify-report.txt").toPath(), text.getBytes(StandardCharsets.UTF_8));
            Files.write(new File(outDir, "verify-report.json").toPath(),
                    report.toJson().getBytes(StandardCharsets.UTF_8));
            File map = new File(outDir, "trail-map-preview.html");
            MapPreviewGenerator.generate(conn, schema, 30, map);
            LOG.info("地图预览已生成: {}", map.getAbsolutePath());
            return report.passed ? 0 : 1;
        }
    }

    private static String[] jobArgs(Map<String, String> opts, String jdbcUrl, String user,
                                    String password, String bootstrap, String schema) {
        return new String[]{
                "--kafka.bootstrap.servers=" + bootstrap,
                "--jdbc.url=" + jdbcUrl,
                "--jdbc.username=" + user,
                "--jdbc.password=" + password,
                "--jdbc.schema=" + schema,
                "--job.parallelism=" + opts.getOrDefault("parallelism", "2"),
                "--job.checkpoint.interval.ms=" + opts.getOrDefault("checkpoint-interval-ms", "5000"),
                "--job.checkpoint.min-pause.ms=1000",
                "--job.checkpoint.timeout.ms=120000",
                "--job.checkpoint.dir=" + opts.getOrDefault("checkpoint-dir", ""),
                "--job.state.backend=" + opts.getOrDefault("state-backend", "hashmap"),
                "--trail.publish.interval.ms=2000",
                "--trail.publish.idle.ms=5000",
                "--trail.split.idle-close.ms=12000",
                "--job.watermark.seconds=30",
                "--job.watermark.idleness.seconds=10",
                "--dictionary.db.enabled=true",
                "--sink.raw.enabled=true",
                "--sink.raw.archive.enabled=true",
                "--sink.outbox.enabled=true",
                "--redis.enabled=" + opts.getOrDefault("redis-enabled", "false"),
                "--redis.host=" + opts.getOrDefault("redis-host", "127.0.0.1"),
                "--redis.port=" + opts.getOrDefault("redis-port", "6379"),
                "--kafka.group.id=" + opts.getOrDefault("group-id", "flink-trail-e2e-real")
        };
    }

    private static File resolveSqlDir(String configured) {
        if (configured != null && !configured.isEmpty()) {
            return new File(configured);
        }
        String[] candidates = {"deploy/sql", "car-monit-flink/deploy/sql", "../deploy/sql", "../../deploy/sql"};
        for (String candidate : candidates) {
            File dir = new File(candidate);
            if (new File(dir, "01-base-tables.sql").isFile()) {
                return dir;
            }
        }
        throw new IllegalStateException("未找到 deploy/sql，请通过 --sql-dir 指定");
    }

    private static String required(Map<String, String> opts, String key) {
        String value = opts.get(key);
        if (value == null || value.isEmpty()) {
            throw new IllegalArgumentException("缺少 --" + key);
        }
        return value;
    }

    private static int intOf(Map<String, String> opts, String key, int defaultValue) {
        return Integer.parseInt(opts.getOrDefault(key, String.valueOf(defaultValue)));
    }

    private static double doubleOf(Map<String, String> opts, String key, double defaultValue) {
        return Double.parseDouble(opts.getOrDefault(key, String.valueOf(defaultValue)));
    }

    private static long longOf(Map<String, String> opts, String key, long defaultValue) {
        return Long.parseLong(opts.getOrDefault(key, String.valueOf(defaultValue)));
    }
}
