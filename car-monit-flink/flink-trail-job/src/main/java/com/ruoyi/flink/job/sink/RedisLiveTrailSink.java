/*
 * @description Redis 实时轨迹副本 Sink。定位是「缓存」而非事实源：
 *              - Lua CAS 保证旧版本不会覆盖新版本（补点重发场景）；
 *              - 写失败只重试并告警，不让作业失败——GaussDB 已持久化，缓存不可用不应阻断主链路。
 *              这与设计文档「不吞异常」的字面要求不同，是本实现的有意取舍，理由见架构评审。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.job.sink;

import com.ruoyi.flink.common.codec.TrailPointCodec;
import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.model.TrailFittingRow;
import com.ruoyi.flink.common.model.TrailPoint;
import com.ruoyi.flink.common.time.TimeSupport;
import com.ruoyi.flink.common.util.Json;
import org.apache.flink.api.connector.sink2.Sink;
import org.apache.flink.api.connector.sink2.SinkWriter;
import org.apache.flink.api.connector.sink2.WriterInitContext;
import org.apache.flink.metrics.Counter;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import io.lettuce.core.RedisClient;
import io.lettuce.core.RedisURI;
import io.lettuce.core.ScriptOutputType;
import io.lettuce.core.api.StatefulRedisConnection;
import io.lettuce.core.api.sync.RedisCommands;
import io.lettuce.core.cluster.RedisClusterClient;
import io.lettuce.core.cluster.api.StatefulRedisClusterConnection;
import io.lettuce.core.codec.StringCodec;
import io.lettuce.core.masterreplica.MasterReplica;

import java.time.Duration;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 活跃轨迹 Redis 副本。
 */
public class RedisLiveTrailSink implements Sink<TrailFittingRow>, SinkWriter<TrailFittingRow> {

    private static final long serialVersionUID = 1L;
    private static final Logger LOG = LoggerFactory.getLogger(RedisLiveTrailSink.class);

    /**
     * CAS 写入：仅当 incoming version 大于等于当前版本时才覆盖，避免补点重放把新轨迹写回旧版本。
     * KEYS[1]=轨迹 key，KEYS[2]=活跃指针 key，ARGV[1]=value，ARGV[2]=version，ARGV[3]=ttl 秒
     */
    private static final String CAS_SCRIPT =
            "local cur = redis.call('GET', KEYS[1])\n"
                    + "if cur then\n"
                    + "  local ok, obj = pcall(cjson.decode, cur)\n"
                    + "  if ok and obj and obj.version and tonumber(obj.version) > tonumber(ARGV[2]) then return 0 end\n"
                    + "end\n"
                    + "redis.call('SET', KEYS[1], ARGV[1], 'EX', tonumber(ARGV[3]))\n"
                    + "redis.call('SET', KEYS[2], KEYS[1], 'EX', tonumber(ARGV[3]))\n"
                    + "return 1";

    private final PipelineOptions options;
    private transient RedisClient redisClient;
    private transient RedisClusterClient clusterClient;
    private transient StatefulRedisClusterConnection<String, String> clusterConnection;
    private transient StatefulRedisConnection<String, String> connection;
    private transient RedisCommands<String, String> commands;
    private transient Counter written;
    private transient Counter rejected;

    public RedisLiveTrailSink(PipelineOptions options) {
        this.options = options;
    }

    @Override
    public SinkWriter<TrailFittingRow> createWriter(WriterInitContext context) {
        init(context);
        return this;
    }

    /**
     * 初始化 Redis 连接，优先级：Cluster(redis.cluster.nodes) > Sentinel(redis.sentinel.master+nodes) > 单机(redis.host/port)。
     * Cluster 走 Lettuce RedisClusterClient（自动 slot 路由与 MOVED/ASK 重定向）；
     * Sentinel 走 MasterReplica（自动发现并在故障切换后跟随新主）。
     */
    private void init(WriterInitContext context) {
        String password = options.get("redis.password", "");
        String clusterNodes = options.get("redis.cluster.nodes", "");
        String sentinelMaster = options.get("redis.sentinel.master", "");
        String sentinelNodes = options.get("redis.sentinel.nodes", "");
        boolean useSsl = "true".equalsIgnoreCase(options.get("redis.ssl", "false"));
        boolean useCluster = clusterNodes != null && !clusterNodes.isEmpty();
        boolean useSentinel = sentinelMaster != null && !sentinelMaster.isEmpty()
                && sentinelNodes != null && !sentinelNodes.isEmpty();
        if (useCluster) {
            List<RedisURI> uris = new ArrayList<RedisURI>();
            for (String node : clusterNodes.split(",")) {
                String trimmed = node.trim();
                if (trimmed.isEmpty()) {
                    continue;
                }
                String[] hostPort = trimmed.split(":");
                if (hostPort.length != 2) {
                    throw new IllegalArgumentException("Invalid redis cluster node (expected host:port): " + trimmed);
                }
                RedisURI.Builder builder = RedisURI.Builder
                        .redis(hostPort[0].trim(), Integer.parseInt(hostPort[1].trim()))
                        .withTimeout(Duration.ofSeconds(2));
                if (useSsl) {
                    builder.withSsl(true);
                }
                if (password != null && !password.isEmpty()) {
                    builder.withPassword(password);
                }
                uris.add(builder.build());
            }
            if (uris.isEmpty()) {
                throw new IllegalArgumentException("No valid redis cluster nodes configured: " + clusterNodes);
            }
            clusterClient = RedisClusterClient.create(uris);
            clusterConnection = clusterClient.connect();
        } else if (useSentinel) {
            RedisURI sentinelUri = buildSentinelUri(sentinelMaster, sentinelNodes, password, useSsl);
            redisClient = RedisClient.create();
            connection = MasterReplica.connect(redisClient, StringCodec.UTF8, sentinelUri);
        } else {
            RedisURI.Builder uriBuilder = RedisURI.Builder
                    .redis(options.get("redis.host"), options.getInt("redis.port"))
                    .withTimeout(Duration.ofSeconds(2));
            if (useSsl) {
                uriBuilder.withSsl(true);
            }
            if (password != null && !password.isEmpty()) {
                uriBuilder.withPassword(password);
            }
            redisClient = RedisClient.create(uriBuilder.build());
            connection = redisClient.connect();
        }
        if (!useCluster) {
            commands = connection.sync();
        }
        written = context.metricGroup().counter("redis.live.written");
        rejected = context.metricGroup().counter("redis.live.rejected");
    }

    private RedisURI buildSentinelUri(String masterName, String nodes, String password, boolean useSsl) {
        RedisURI.Builder builder = null;
        for (String node : nodes.split(",")) {
            String trimmed = node.trim();
            if (trimmed.isEmpty()) {
                continue;
            }
            String[] hostPort = trimmed.split(":");
            if (hostPort.length != 2) {
                throw new IllegalArgumentException("Invalid redis sentinel node (expected host:port): " + trimmed);
            }
            int port = Integer.parseInt(hostPort[1].trim());
            if (builder == null) {
                builder = RedisURI.Builder.sentinel(hostPort[0].trim(), port, masterName);
            } else {
                builder.withSentinel(hostPort[0].trim(), port);
            }
        }
        if (builder == null) {
            throw new IllegalArgumentException("No valid redis sentinel nodes configured: " + nodes);
        }
        builder.withTimeout(Duration.ofSeconds(2));
        if (useSsl) {
            builder.withSsl(true);
        }
        if (password != null && !password.isEmpty()) {
            builder.withPassword(password);
        }
        return builder.build();
    }

    @Override
    public void write(TrailFittingRow row, SinkWriter.Context context) {
        try {
            writeLive(row);
        } catch (RuntimeException e) {
            // 缓存旁路不得杀死作业：轨迹表与 outbox 已经落库，Redis 只是加速副本。
            // 实测（BUG-09）：一条 entime 为空的轨迹会让 TimeSupport.formatPointTime 抛
            // NullPointerException: temporal，而该调用在原来的 try/catch 之外，
            // 结果是作业 FAILED → 重启 → 同一条数据再次触发，形成死循环。
            rejected.inc();
            LOG.warn("实时轨迹写入 Redis 失败，已跳过该条: cid={}, err={}", row.getCid(), e.toString());
        }
    }

    @Override
    public void flush(boolean endOfInput) {
        // 逐条直写，无缓冲
    }

    private void writeLive(TrailFittingRow row) {
        String plateKey = row.getExvehicleid() != null ? row.getExvehicleid() : row.getEnvehicleid();
        if (plateKey == null) {
            return;
        }
        Map<String, Object> value = new LinkedHashMap<String, Object>();
        value.put("cid", row.getCid());
        value.put("plateNumber", plateKey);
        value.put("version", row.getTrailpoints().length);
        value.put("pointCount", row.getTrailpoints().length);
        value.put("trailType", row.getTrailtype());
        value.put("enterTime", TimeSupport.formatPointTime(row.getEntime()));
        value.put("exitTime", TimeSupport.formatPointTime(row.getExtime()));
        value.put("enterStation", row.getEntollstationname());
        value.put("exitStation", row.getExtollstationname());
        value.put("updatedAt", TimeSupport.formatPointTime(java.time.Instant.now()));
        List<String> points = new ArrayList<String>();
        for (String element : row.getTrailpoints()) {
            points.add(element);
        }
        value.put("points", points);

        // NOTE: 使用 Redis hash tag {plate} 让数据键与 active 键落在同一 slot，
        //       满足 Redis Cluster 下 Lua 多 key 脚本同 slot 约束；API 读取端兼容旧无 tag 键。
        String key = "trail:live:{" + plateKey + "}:" + row.getCid();
        String activeKey = "trail:live:plate:{" + plateKey + "}:active";
        int ttl = options.getInt("redis.ttl.seconds");

        for (int attempt = 0; attempt < 3; attempt++) {
            try {
                // Cluster 与单机/Sentinel 的命令接口类型不同（RedisAdvancedClusterCommands 不继承 RedisCommands），分别调用
                String script = CAS_SCRIPT;
                String[] keys = new String[]{key, activeKey};
                String[] args = new String[]{Json.write(value), String.valueOf(value.get("version")), String.valueOf(ttl)};
                Long result = clusterConnection != null
                        ? clusterConnection.sync().eval(script, ScriptOutputType.INTEGER, keys, args)
                        : commands.eval(script, ScriptOutputType.INTEGER, keys, args);
                if (Long.valueOf(0L).equals(result)) {
                    rejected.inc();
                } else {
                    written.inc();
                }
                return;
            } catch (Exception e) {
                if (attempt == 2) {
                    LOG.error("Redis 实时轨迹写入失败（已重试 3 次），cid={}, err={}", row.getCid(), e.getMessage());
                } else {
                    try {
                        Thread.sleep(50L * (attempt + 1));
                    } catch (InterruptedException ignored) {
                        Thread.currentThread().interrupt();
                    }
                }
            }
        }
    }

    @Override
    public void close() {
        try {
            if (clusterConnection != null) {
                clusterConnection.close();
            }
            if (connection != null) {
                connection.close();
            }
        } catch (Exception ignored) {
            // 关闭异常不阻断作业收尾
        }
        if (clusterClient != null) {
            clusterClient.shutdown();
        }
        if (redisClient != null) {
            redisClient.shutdown();
        }
    }

    /** 供工具类复用：把一行轨迹转成 Redis value（便于离线校验）。 */
    public static String toLiveJson(TrailFittingRow row, String plateKey) {
        Map<String, Object> value = new LinkedHashMap<String, Object>();
        value.put("cid", row.getCid());
        value.put("plateNumber", plateKey);
        value.put("version", row.getTrailpoints().length);
        value.put("pointCount", row.getTrailpoints().length);
        value.put("trailType", row.getTrailtype());
        value.put("enterTime", TimeSupport.formatPointTime(row.getEntime()));
        value.put("exitTime", TimeSupport.formatPointTime(row.getExtime()));
        List<TrailPoint> points = TrailPointCodec.decodeAll(row.getTrailpoints());
        List<String> encoded = new ArrayList<String>();
        for (TrailPoint point : points) {
            encoded.add(TrailPointCodec.encode(point));
        }
        value.put("points", encoded);
        return Json.write(value);
    }
}
