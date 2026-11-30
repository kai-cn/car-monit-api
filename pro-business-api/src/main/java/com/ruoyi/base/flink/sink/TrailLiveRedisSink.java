package com.ruoyi.base.flink.sink;

import com.ruoyi.base.flink.config.TrailJobConfig;
import com.ruoyi.base.flink.model.TrailVersion;
import com.ruoyi.base.flink.util.TrailJsonCodec;
import io.lettuce.core.RedisClient;
import io.lettuce.core.RedisURI;
import io.lettuce.core.ScriptOutputType;
import io.lettuce.core.api.StatefulRedisConnection;
import io.lettuce.core.api.sync.RedisCommands;
import lombok.extern.slf4j.Slf4j;
import org.apache.flink.configuration.Configuration;
import org.apache.flink.streaming.api.functions.sink.RichSinkFunction;

/**
 * Redis 实时轨迹 Sink。
 *
 * <p>主键沿用现网 {@code trail:realtime:{plateKey}}，Value 为兼容 {@code TrailInfo}
 * 的 JSON；同时写入规范化的 {@code trail:live:{plateKey}:{trajectoryId}} 和
 * active 指针，兼容新旧读取方。</p>
 *
 * <p>使用 Lua CAS：只有 versionNo 更大的版本才能覆盖，避免 checkpoint 重放或
 * 多 subtask 重试把旧版本写回 Redis。</p>
 */
@Slf4j
public class TrailLiveRedisSink extends RichSinkFunction<TrailVersion> {

    private static final long serialVersionUID = 1L;

    /**
     * KEYS[1]=主 key；ARGV[1]=versionNo, ARGV[2]=json, ARGV[3]=ttl,
     * ARGV[4]=trajectoryId, ARGV[5]=updatedAt（版本创建时间）。
     *
     * <p>同一 trajectoryId 比较 versionNo；不同 trajectoryId（新行程）比较 updatedAt，
     * 避免新行程版本号从 1 开始时被旧行程的高版本号挡住。</p>
     */
    private static final String CAS_SCRIPT =
            "local current = redis.call('GET', KEYS[1])\n"
                    + "if current then\n"
                    + "  local ok, decoded = pcall(cjson.decode, current)\n"
                    + "  if ok then\n"
                    + "    local sameTrail = decoded['trajectoryId'] == ARGV[4]\n"
                    + "    local curVersion = tonumber(decoded['versionNo']) or 0\n"
                    + "    local incomingVersion = tonumber(ARGV[1]) or 0\n"
                    + "    local curUpdated = tonumber(decoded['updatedAt']) or 0\n"
                    + "    local incomingUpdated = tonumber(ARGV[5]) or 0\n"
                    + "    if sameTrail and curVersion >= incomingVersion then\n"
                    + "      return 0\n"
                    + "    end\n"
                    + "    if (not sameTrail) and curUpdated >= incomingUpdated then\n"
                    + "      return 0\n"
                    + "    end\n"
                    + "  end\n"
                    + "end\n"
                    + "redis.call('SET', KEYS[1], ARGV[2], 'EX', ARGV[3])\n"
                    + "return 1";

    private final TrailJobConfig config;

    private transient RedisClient redisClient;
    private transient StatefulRedisConnection<String, String> connection;

    public TrailLiveRedisSink(TrailJobConfig config) {
        this.config = config;
    }

    @Override
    public void open(Configuration parameters) throws Exception {
        RedisURI uri = RedisURI.create(config.getRedisUri());
        redisClient = RedisClient.create(uri);
        redisClient.setDefaultTimeout(java.time.Duration.ofSeconds(5));
        connection = redisClient.connect();
        log.info("[Redis Sink] 已连接 {}", TrailJobConfig.maskRedisUri(config.getRedisUri()));
    }

    @Override
    public void invoke(TrailVersion version, Context context) throws Exception {
        if (version == null || version.getPlateKey() == null || version.getPlateKey().isEmpty()) {
            return;
        }
        RedisCommands<String, String> commands = connection.sync();
        String json = TrailJsonCodec.trailInfoJson(version);
        String primaryKey = config.getRedisLiveKeyPrefix() + version.getPlateKey();
        long ttl = config.getRedisLiveTtlSeconds();

        Exception lastError = null;
        for (int attempt = 0; attempt <= config.getRedisSinkMaxRetry(); attempt++) {
            try {
                Long applied = commands.eval(CAS_SCRIPT, ScriptOutputType.INTEGER,
                        new String[]{primaryKey},
                        String.valueOf(version.getVersionNo()), json, String.valueOf(ttl),
                        version.getTrajectoryId(), String.valueOf(version.getCreatedAt()));
                if (applied == null || applied == 0L) {
                    log.debug("[Redis Sink] 拒绝旧版本 plate={}, versionNo={}",
                            version.getPlateKey(), version.getVersionNo());
                    return;
                }
                // 规范化 key：按轨迹维度保留一份，便于按 trajectoryId 查询
                String trailKey = "trail:live:" + version.getPlateKey() + ":" + version.getTrajectoryId();
                commands.setex(trailKey, ttl, json);
                commands.setex("trail:live:plate:" + version.getPlateKey() + ":active",
                        ttl, version.getTrajectoryId());
                return;
            } catch (Exception e) {
                lastError = e;
                if (attempt < config.getRedisSinkMaxRetry()) {
                    Thread.sleep(100L * (attempt + 1));
                }
            }
        }
        throw new RuntimeException("Redis 实时轨迹写入失败 plate=" + version.getPlateKey(), lastError);
    }

    @Override
    public void close() throws Exception {
        if (connection != null) {
            connection.close();
        }
        if (redisClient != null) {
            redisClient.shutdown();
        }
        super.close();
    }
}
