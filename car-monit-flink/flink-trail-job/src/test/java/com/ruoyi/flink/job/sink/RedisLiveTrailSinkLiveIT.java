/*
 * @description RedisLiveTrailSink 对真实 Redis 8.2 的写入冒烟：验证 Lettuce CAS Lua 脚本
 *              首次写入、低版本覆盖被拒绝（rejected 计数）、高版本覆盖成功，以及 TTL/活跃指针生效。
 *              默认跳过，需显式传 -Dredis.live=true 且本地 6379 有 Redis。
 * @author deepseek-v4.1-flash
 * @date 2026-12-16 16:30:00
 * @usage
 *   mvn -pl flink-trail-job -am test -Dtest=RedisLiveTrailSinkLiveIT -Dredis.live=true -Dsurefire.failIfNoSpecifiedTests=false
 * @dependencies Flink Sink V2 API、Lettuce 7.5.2.RELEASE、本地 Redis 8.2（127.0.0.1:6379）。
 */
package com.ruoyi.flink.job.sink;

import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.model.TrailFittingRow;
import io.lettuce.core.RedisClient;
import io.lettuce.core.RedisURI;
import io.lettuce.core.api.StatefulRedisConnection;
import io.lettuce.core.api.sync.RedisCommands;
import org.apache.flink.api.connector.sink2.SinkWriter;
import org.apache.flink.api.connector.sink2.WriterInitContext;
import org.apache.flink.metrics.Counter;
import org.apache.flink.metrics.groups.SinkWriterMetricGroup;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfSystemProperty;

import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.time.Instant;
import java.util.HashMap;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.atomic.AtomicLong;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

@EnabledIfSystemProperty(named = "redis.live", matches = "true")
class RedisLiveTrailSinkLiveIT {

    private static final String HOST = System.getProperty("redis.host", "127.0.0.1");
    private static final int PORT = Integer.parseInt(System.getProperty("redis.port", "6379"));

    @Test
    void casWriteAcceptRejectAndOverwriteAgainstRealRedis() throws Exception {
        String cid = "it-cas-" + UUID.randomUUID();
        String plate = "赣AIT001";
        // 哈希标签 {plate} 保证两个 key 落在同一 Redis Cluster slot
        String key = "trail:live:{" + plate + "}:" + cid;
        String activeKey = "trail:live:plate:{" + plate + "}:active";

        RedisClient client = RedisClient.create(RedisURI.Builder.redis(HOST, PORT).build());
        StatefulRedisConnection<String, String> connection = client.connect();
        RedisCommands<String, String> commands = connection.sync();

        PipelineOptions options = PipelineOptions.fromArgs(new String[]{
                "--redis.host=" + HOST,
                "--redis.port=" + PORT,
                "--redis.ttl.seconds=120"
        });
        RedisLiveTrailSink sink = new RedisLiveTrailSink(options);
        Map<String, AtomicLong> counters = new HashMap<String, AtomicLong>();
        WriterInitContext context = fakeInitContext(counters);
        SinkWriter<TrailFittingRow> writer = sink.createWriter(context);

        try {
            // 1) 首次写入：3 个轨迹点 → version=3 落库 + 活跃指针更新
            TrailFittingRow newer = row(cid, plate, 3);
            writer.write(newer, null);
            writer.flush(false);

            String stored = commands.get(key);
            assertNotNull(stored, "首次写入后 key 应存在");
            assertEquals(3, JsonField.version(stored), "首写 version 应为 3");
            assertEquals(key, commands.get(activeKey), "活跃指针应指向最新轨迹 key");
            Long ttl = commands.ttl(key);
            assertNotNull(ttl);
            assertTrue(ttl > 0 && ttl <= 120, "TTL 应在 (0,120] 秒内，实际=" + ttl);

            // 2) 补点重放旧版本（2 个点）：CAS 拒绝覆盖，原值与计数保持不变
            TrailFittingRow older = row(cid, plate, 2);
            writer.write(older, null);
            writer.flush(false);

            String afterOld = commands.get(key);
            assertEquals(3, JsonField.version(afterOld), "旧版本不应覆盖新版本");
            assertEquals(1L, counters.get("redis.live.written").get(), "written 计数应仍为 1");
            assertEquals(1L, counters.get("redis.live.rejected").get(), "rejected 计数应为 1");

            // 3) 新版本（4 个点）：覆盖成功
            TrailFittingRow newest = row(cid, plate, 4);
            writer.write(newest, null);
            writer.flush(false);

            String afterNew = commands.get(key);
            assertEquals(4, JsonField.version(afterNew), "新版本应覆盖成功");
            assertEquals(2L, counters.get("redis.live.written").get(), "written 计数应为 2");
            assertEquals(1L, counters.get("redis.live.rejected").get(), "rejected 计数应仍为 1");
            assertEquals(key, commands.get(activeKey), "活跃指针仍指向同一 key");
            System.out.println("[RedisLiveTrailSinkLiveIT] PASS: 首写/旧版拒绝/新版覆盖/TTL 全链路通过");
        } finally {
            writer.close();
            commands.del(key, activeKey);
            connection.close();
            client.shutdown();
        }
    }

    private static TrailFittingRow row(String cid, String plate, int points) {
        TrailFittingRow row = new TrailFittingRow();
        row.setCid(cid);
        row.setExvehicleid(plate);
        row.setEntime(Instant.now().minusSeconds(600));
        row.setExtime(Instant.now());
        row.setEntollstationname("入口站");
        row.setExtollstationname("出口站");
        row.setTrailtype(1);
        String[] trailpoints = new String[points];
        for (int i = 0; i < points; i++) {
            trailpoints[i] = "{\"lon\":116.3" + i + ",\"lat\":39.9" + i + "}";
        }
        row.setTrailpoints(trailpoints);
        return row;
    }

    /** 极简 JSON 字段取值：避免测试依赖额外 JSON 库，只读顶层 "version": 数字。 */
    private static final class JsonField {
        static int version(String json) {
            String marker = "\"version\":";
            int idx = json.indexOf(marker);
            assertTrue(idx >= 0, "响应缺少 version 字段: " + json);
            int start = idx + marker.length();
            int end = start;
            while (end < json.length() && Character.isDigit(json.charAt(end))) {
                end++;
            }
            return Integer.parseInt(json.substring(start, end));
        }
    }

    /**
     * 用 JDK 动态代理构造最小 WriterInitContext/MetricGroup/Counter：
     * Sink V2 的上下文是接口，测试只需 metricGroup().counter(name) 返回可计数对象。
     */
    private static WriterInitContext fakeInitContext(Map<String, AtomicLong> counters) {
        InvocationHandler counterHandler = new InvocationHandler() {
            @Override
            public Object invoke(Object proxy, Method method, Object[] args) {
                String name = method.getName();
                if ("toString".equals(name)) {
                    return "fake-counter";
                }
                return defaultValue(method.getReturnType());
            }
        };
        InvocationHandler groupHandler = new InvocationHandler() {
            @Override
            public Object invoke(Object proxy, Method method, Object[] args) {
                if ("counter".equals(method.getName()) && args != null && args.length == 1) {
                    String name = String.valueOf(args[0]);
                    counters.computeIfAbsent(name, k -> new AtomicLong());
                    return Proxy.newProxyInstance(RedisLiveTrailSinkLiveIT.class.getClassLoader(),
                            new Class<?>[]{Counter.class},
                            (p, m, a) -> {
                                if ("inc".equals(m.getName())) {
                                    counters.get(name).incrementAndGet();
                                }
                                if ("toString".equals(m.getName())) {
                                    return "counter(" + name + ")";
                                }
                                return defaultValue(m.getReturnType());
                            });
                }
                if ("toString".equals(method.getName())) {
                    return "fake-metric-group";
                }
                return defaultValue(method.getReturnType());
            }
        };
        InvocationHandler contextHandler = new InvocationHandler() {
            @Override
            public Object invoke(Object proxy, Method method, Object[] args) {
                if ("metricGroup".equals(method.getName())) {
                    return Proxy.newProxyInstance(RedisLiveTrailSinkLiveIT.class.getClassLoader(),
                            new Class<?>[]{SinkWriterMetricGroup.class}, groupHandler);
                }
                if ("toString".equals(method.getName())) {
                    return "fake-writer-init-context";
                }
                return defaultValue(method.getReturnType());
            }
        };
        return (WriterInitContext) Proxy.newProxyInstance(
                RedisLiveTrailSinkLiveIT.class.getClassLoader(),
                new Class<?>[]{WriterInitContext.class},
                contextHandler);
    }

    private static Object defaultValue(Class<?> type) {
        if (!type.isPrimitive()) {
            return null;
        }
        if (type == boolean.class) {
            return false;
        }
        if (type == void.class) {
            return null;
        }
        if (type == char.class) {
            return '\0';
        }
        if (type == long.class) {
            return 0L;
        }
        if (type == double.class) {
            return 0.0d;
        }
        if (type == float.class) {
            return 0.0f;
        }
        return 0;
    }
}
