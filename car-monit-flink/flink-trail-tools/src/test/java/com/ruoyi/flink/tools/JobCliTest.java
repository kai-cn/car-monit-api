/*
 * @description JobCli 的参数转换测试。核心风险是「别名映射错一个键，作业就悄悄用了默认值」——
 *              例如 schema 没传对，作业会写进 jl_data01 而不是 e2e 专用 schema，校验时才发现。
 *              这类错误不会抛异常，只会产出错误结果，必须用测试钉住。
 * @author deepseek-v4.1-flash
 * @date 2026-12-14
 */
package com.ruoyi.flink.tools;

import com.ruoyi.flink.common.config.PipelineOptions;
import org.junit.jupiter.api.Test;

import java.util.LinkedHashMap;
import java.util.Map;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class JobCliTest {

    private static Map<String, String> opts(String... kv) {
        Map<String, String> map = new LinkedHashMap<String, String>();
        for (int i = 0; i + 1 < kv.length; i += 2) {
            map.put(kv[i], kv[i + 1]);
        }
        return map;
    }

    private static boolean contains(String[] args, String expected) {
        for (String arg : args) {
            if (expected.equals(arg)) {
                return true;
            }
        }
        return false;
    }

    @Test
    void shortAliasesMapToPipelineKeys() {
        String[] args = JobCli.toJobArgs(opts(
                "kafka-bootstrap", "127.0.0.1:9092",
                "jdbc-url", "jdbc:postgresql://127.0.0.1:5433/traffic",
                "jdbc-user", "postgres",
                "schema", "jl_e2e",
                "parallelism", "2"));
        assertTrue(contains(args, "--kafka.bootstrap.servers=127.0.0.1:9092"));
        assertTrue(contains(args, "--jdbc.url=jdbc:postgresql://127.0.0.1:5433/traffic"));
        assertTrue(contains(args, "--jdbc.username=postgres"));
        assertTrue(contains(args, "--jdbc.schema=jl_e2e"));
        assertTrue(contains(args, "--job.parallelism=2"));
    }

    @Test
    void dottedKeysPassThroughUnchanged() {
        String[] args = JobCli.toJobArgs(opts(
                "trail.publish.interval.ms", "2000",
                "redis.enabled", "true"));
        assertTrue(contains(args, "--trail.publish.interval.ms=2000"));
        assertTrue(contains(args, "--redis.enabled=true"));
    }

    @Test
    void orchestrationOnlySwitchesAreNotForwarded() {
        // duration / sql-dir 是编排层用的，PipelineOptions 不认识它们；
        // 传进去会被当成未知键静默忽略，但更糟的是让人误以为生效了。
        String[] args = JobCli.toJobArgs(opts(
                "duration", "120",
                "sql-dir", "deploy/sql",
                "kafka-bootstrap", "127.0.0.1:9092"));
        assertFalse(contains(args, "--duration=120"));
        assertFalse(contains(args, "--sql-dir=deploy/sql"));
        assertEquals(1, args.length);
    }

    @Test
    void mappedAliasWinsOverDotRule() {
        // redis.enabled 既是点号键也是别名，必须只产生一条，不能重复
        String[] args = JobCli.toJobArgs(opts("redis.enabled", "true"));
        assertEquals(1, args.length);
        assertEquals("--redis.enabled=true", args[0]);
    }

    @Test
    void convertedArgsAreAcceptedByPipelineOptions() {
        // 真正要防的回归：别名映射出的键必须被 PipelineOptions 认，
        // 否则作业静默用默认值（默认 schema 是 jl_data01、默认端口 5432）。
        String[] args = JobCli.toJobArgs(opts(
                "kafka-bootstrap", "127.0.0.1:9092",
                "kafka-topic", "traffic.raw.v1",
                "jdbc-url", "jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=jl_e2e",
                "jdbc-user", "postgres",
                "jdbc-password", "secret",
                "schema", "jl_e2e",
                "parallelism", "3"));
        PipelineOptions options = PipelineOptions.fromArgs(args);
        assertEquals("127.0.0.1:9092", options.kafkaBootstrap());
        assertEquals("traffic.raw.v1", options.rawTopic());
        assertEquals("jl_e2e", options.schema());
        assertEquals(3, options.parallelism());
        assertTrue(options.jdbcUrl().contains("currentSchema=jl_e2e"));
    }
}
