/*
 * @description 端到端联调入口。在本机无 Docker / 无 GaussDB 的条件下，用内嵌 Kafka（真实 broker）
 *              与内嵌 PostgreSQL 15（GaussDB 兼容方言）跑通完整链路：
 *              模拟生产 → Kafka → Flink 解析/字典/聚合 → GaussDB ODS + 轨迹表 → 一致性校验 → 地图预览。
 *              该入口同时被 CI 使用，保证「文档里说的链路」与「机器上跑的链路」是同一套代码。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 * @usage java -jar flink-trail-tools.jar e2e --duration=40 --rate=4 --out=target/e2e
 */
package com.ruoyi.flink.tools;

import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.network.RoadNetwork;
import com.ruoyi.flink.job.TrailPipelineJob;
import com.ruoyi.flink.simulator.SimulatorCli;
import com.ruoyi.flink.simulator.bulk.DictionarySeeder;
import com.ruoyi.flink.simulator.network.RoadNetworkFactory;
import com.ruoyi.flink.tools.embedded.EmbeddedKafka;
import com.ruoyi.flink.tools.embedded.EmbeddedPg;
import org.apache.flink.core.execution.JobClient;
import org.apache.flink.streaming.api.environment.StreamExecutionEnvironment;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.sql.Connection;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * 端到端联调执行器。
 */
public final class E2ECli {

    private static final Logger LOG = LoggerFactory.getLogger(E2ECli.class);

    private E2ECli() {
    }

    public static int run(Map<String, String> opts) throws Exception {
        int duration = intOf(opts, "duration", 40);
        double rate = doubleOf(opts, "rate", 4D);
        long seed = longOf(opts, "seed", 20261202L);
        int drainSeconds = intOf(opts, "drain", 25);
        File outDir = new File(opts.getOrDefault("out", "target/e2e"));
        File sqlDir = resolveSqlDir(opts.get("sql-dir"));
        if (!outDir.exists() && !outDir.mkdirs()) {
            throw new IllegalStateException("无法创建输出目录: " + outDir);
        }

        LOG.info("==== E2E 启动: duration={}s, rate={} trips/s, sqlDir={}, out={} ====", duration, rate, sqlDir, outDir);

        try (EmbeddedPg pg = EmbeddedPg.start()) {
            LOG.info("内嵌 PostgreSQL 已启动: {}", pg.jdbcUrl());
            try (Connection conn = pg.connection()) {
                for (String file : new String[]{"01-base-tables.sql", "02-trail-tables.sql", "03-indexes.sql", "05-outbox-v2.sql"}) {
                    SqlRunner.executeFile(conn, new File(sqlDir, file));
                }
            }

            try (EmbeddedKafka kafka = EmbeddedKafka.start("device-raw-data", 3)) {
                LOG.info("内嵌 Kafka 已启动: {}", kafka.bootstrap());

                RoadNetwork network = RoadNetworkFactory.build(seed);
                int dictionaryRows = new DictionarySeeder(pg.jdbcUrl(), "postgres", "").seed(network);
                LOG.info("字典播种完成: {} 行", dictionaryRows);

                PipelineOptions options = PipelineOptions.fromArgs(jobArgs(pg.jdbcUrl(), kafka.bootstrap()));
                StreamExecutionEnvironment env = StreamExecutionEnvironment.createLocalEnvironment(
                        options.parallelism());
                TrailPipelineJob.build(env, options);
                JobClient jobClient = env.executeAsync();
                LOG.info("Flink 作业已提交: {}", jobClient.getJobID());

                try {
                    Thread.sleep(2000L);
                    Thread simulator = new Thread(() -> {
                        try {
                            SimulatorCli.main(new String[]{
                                    "--bootstrap=" + kafka.bootstrap(),
                                    "--topic=device-raw-data",
                                    "--duration=" + duration,
                                    "--rate=" + rate,
                                    "--seed=" + seed,
                                    "--time-scale=20",
                                    "--dup-rate=0.03",
                                    "--late-rate=0.06",
                                    "--late-seconds=45"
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

                try (Connection conn = pg.connection()) {
                    // 本地 E2E 链路止于「轨迹表 + Outbox」，没有 relay 进程，事件必然停在 PENDING；
                    // 「无积压」这条在这里没有意义，关掉以免把正常结果判成 FAIL
                    TrailVerifier.Report report = new TrailVerifier(conn, "jl_data01")
                            .requireOutboxDrained(false).verify();
                    String text = report.toText();
                    System.out.println(text);
                    Files.write(new File(outDir, "verify-report.txt").toPath(), text.getBytes(StandardCharsets.UTF_8));
                    Files.write(new File(outDir, "verify-report.json").toPath(),
                            report.toJson().getBytes(StandardCharsets.UTF_8));

                    File map = new File(outDir, "trail-map-preview.html");
                    MapPreviewGenerator.generate(conn, "jl_data01", 30, map);
                    LOG.info("地图预览已生成: {}", map.getAbsolutePath());
                    return report.passed ? 0 : 1;
                }
            }
        }
    }

    private static String[] jobArgs(String jdbcUrl, String bootstrap) {
        return new String[]{
                "--kafka.bootstrap.servers=" + bootstrap,
                "--jdbc.url=" + jdbcUrl,
                "--jdbc.username=postgres",
                "--jdbc.password=",
                "--jdbc.schema=jl_data01",
                "--job.parallelism=2",
                "--job.checkpoint.interval.ms=5000",
                "--job.checkpoint.min-pause.ms=1000",
                "--job.checkpoint.timeout.ms=120000",
                "--job.checkpoint.dir=file:///tmp/flink-e2e-cp",
                "--job.state.backend=hashmap",
                "--trail.publish.interval.ms=2000",
                "--trail.publish.idle.ms=5000",
                "--trail.split.idle-close.ms=12000",
                "--job.watermark.seconds=30",
                "--job.watermark.idleness.seconds=10",
                "--dictionary.db.enabled=true",
                "--sink.raw.enabled=true",
                "--sink.raw.archive.enabled=true",
                "--sink.outbox.enabled=true",
                "--kafka.group.id=flink-trail-e2e"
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

    private static int intOf(Map<String, String> opts, String key, int defaultValue) {
        return Integer.parseInt(opts.getOrDefault(key, String.valueOf(defaultValue)));
    }

    private static double doubleOf(Map<String, String> opts, String key, double defaultValue) {
        return Double.parseDouble(opts.getOrDefault(key, String.valueOf(defaultValue)));
    }

    private static long longOf(Map<String, String> opts, String key, long defaultValue) {
        return Long.parseLong(opts.getOrDefault(key, String.valueOf(defaultValue)));
    }

    /** 供 ToolCli 复用。 */
    public static Map<String, String> defaults() {
        Map<String, String> map = new LinkedHashMap<String, String>();
        map.put("duration", "40");
        map.put("rate", "4");
        return map;
    }
}
