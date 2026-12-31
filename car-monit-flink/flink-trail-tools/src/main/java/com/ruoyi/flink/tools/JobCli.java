/*
 * @description 只提交作业、不造数的执行器。与 e2e-real 的分工：
 *              e2e-real 自己内嵌模拟器发 Kafka，适合「一条命令跑完」；
 *              本命令只跑作业，数据由外部进程灌入（MQTT 模拟器 / 桥接 / 回放工具），
 *              用于编排「MQTT → broker → bridge → Kafka → Flink → PG」这种多进程全链路。
 *
 *              与 e2e-real 共用 TrailPipelineJob.build()，拓扑完全一致，不存在两套作业代码。
 *
 *              阻塞语义：--duration=0（默认）阻塞到收到 SIGTERM；--duration=N 到点自行取消。
 *              输出 JOB_READY <jobId> 供编排脚本等待，作业结束时输出 JOB_FINISHED / JOB_CANCELLED。
 * @author deepseek-v4.1-flash
 * @date 2026-12-14
 * @usage
 *   java -jar flink-trail-tools.jar job \
 *     --kafka-bootstrap=127.0.0.1:9092 --kafka-topic=traffic.raw.v1 \
 *     --jdbc-url='jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=jl_e2e' \
 *     --jdbc-user=postgres --jdbc-password=*** --schema=jl_e2e \
 *     --parallelism=2 --duration=0
 */
package com.ruoyi.flink.tools;

import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.job.TrailPipelineJob;
import org.apache.flink.core.execution.JobClient;
import org.apache.flink.streaming.api.environment.StreamExecutionEnvironment;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CancellationException;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;

/**
 * 作业执行器：只跑 Flink 作业，数据源由外部提供。
 */
public final class JobCli {

    private static final Logger LOG = LoggerFactory.getLogger(JobCli.class);

    /** 短别名 → PipelineOptions 键。现场手敲时短名更省事，长名原样透传。 */
    private static final Map<String, String> ALIASES = new LinkedHashMap<String, String>();

    static {
        ALIASES.put("kafka-bootstrap", "kafka.bootstrap.servers");
        ALIASES.put("kafka-topic", "kafka.topic.raw");
        ALIASES.put("group-id", "kafka.group.id");
        ALIASES.put("startup-mode", "kafka.startup.mode");
        ALIASES.put("jdbc-url", "jdbc.url");
        ALIASES.put("jdbc-user", "jdbc.username");
        ALIASES.put("jdbc-password", "jdbc.password");
        ALIASES.put("schema", "jdbc.schema");
        ALIASES.put("parallelism", "job.parallelism");
        ALIASES.put("checkpoint-dir", "job.checkpoint.dir");
        ALIASES.put("restore-savepoint", "restore.savepoint.path");
        ALIASES.put("state-backend", "job.state.backend");
        ALIASES.put("redis-enabled", "redis.enabled");
        ALIASES.put("redis-host", "redis.host");
        ALIASES.put("redis-port", "redis.port");
    }

    private JobCli() {
    }

    public static int run(Map<String, String> opts) throws Exception {
        String[] args = toJobArgs(opts);
        PipelineOptions options = PipelineOptions.fromArgs(args);
        for (Map.Entry<String, String> entry : options.describe().entrySet()) {
            LOG.info("配置 {} = {}", entry.getKey(), entry.getValue());
        }

        String restorePath = options.get("restore.savepoint.path", "").trim();
        org.apache.flink.configuration.Configuration flinkConf = new org.apache.flink.configuration.Configuration();
        if (!restorePath.isEmpty()) {
            LOG.info("从外部 checkpoint/savepoint 恢复（NO_CLAIM）: {}", restorePath);
            flinkConf.set(org.apache.flink.configuration.StateRecoveryOptions.SAVEPOINT_PATH, restorePath);
            flinkConf.set(org.apache.flink.configuration.StateRecoveryOptions.SAVEPOINT_IGNORE_UNCLAIMED_STATE, true);
            flinkConf.setString(org.apache.flink.configuration.StateRecoveryOptions.RESTORE_MODE.key(), "NO_CLAIM");
        }
        StreamExecutionEnvironment env = StreamExecutionEnvironment.createLocalEnvironment(options.parallelism(), flinkConf);
        TrailPipelineJob.build(env, options);
        final JobClient client = env.executeAsync();
        // 编排脚本据此判断「作业已 RUNNING」，不要改成 LOG 输出（脚本要稳定解析）
        System.out.println("JOB_READY " + client.getJobID());
        System.out.flush();

        // SIGTERM / Ctrl-C 时先取消作业，让 Flink 走完 cancel 流程（触发 sink 的 close 刷盘）
        Runtime.getRuntime().addShutdownHook(new Thread(new Runnable() {
            @Override
            public void run() {
                try {
                    client.cancel().get(30, TimeUnit.SECONDS);
                } catch (Exception e) {
                    LOG.warn("取消作业失败（可能已结束）: {}", e.getMessage());
                }
            }
        }, "job-cancel-hook"));

        long duration = Long.parseLong(opts.getOrDefault("duration", "0"));
        try {
            if (duration > 0) {
                client.getJobExecutionResult().get(duration, TimeUnit.SECONDS);
            } else {
                client.getJobExecutionResult().get();
            }
            System.out.println("JOB_FINISHED");
            return 0;
        } catch (TimeoutException e) {
            LOG.info("到达 --duration={}s，主动取消作业", duration);
            client.cancel().get(60, TimeUnit.SECONDS);
            System.out.println("JOB_CANCELLED");
            return 0;
        } catch (CancellationException e) {
            System.out.println("JOB_CANCELLED");
            return 0;
        }
    }

    /**
     * 把 opts 转成 PipelineOptions 认的 {@code --key=value} 形式。
     * 含点号的键（如 trail.publish.interval.ms）原样透传，短别名做一次映射。
     */
    static String[] toJobArgs(Map<String, String> opts) {
        List<String> args = new ArrayList<String>();
        for (Map.Entry<String, String> entry : opts.entrySet()) {
            String key = entry.getKey();
            String mapped = ALIASES.get(key);
            if (mapped != null) {
                args.add("--" + mapped + "=" + entry.getValue());
            } else if (key.indexOf('.') > 0) {
                args.add("--" + key + "=" + entry.getValue());
            }
            // 其余（duration / sql-dir 等编排专用开关）不传给 PipelineOptions
        }
        return args.toArray(new String[0]);
    }
}
