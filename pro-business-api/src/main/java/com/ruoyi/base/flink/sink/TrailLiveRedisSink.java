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

@Slf4j
public class TrailLiveRedisSink extends RichSinkFunction<TrailVersion> {

    private static final long serialVersionUID = 1L;

    /**
     * KEYS[1]=主 key；ARGV[1]=versionNo, ARGV[2]=json, ARGV[3]=ttl,
     * ARGV[4]=trajectoryId, ARGV[5]=updatedAt。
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
                    + "    if sameTrail and curVersion >= incomingVersion then return 0 end\n"
                    + "    if (not sameTrail) and curUpdated >= incomingUpdated then return 0 end\n"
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
