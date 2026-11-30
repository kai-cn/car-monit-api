package com.ruoyi.base.flink.dictionary;

import com.alibaba.fastjson2.JSON;
import com.alibaba.fastjson2.JSONArray;
import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.base.flink.config.TrailJobConfig;
import io.lettuce.core.RedisClient;

import io.lettuce.core.RedisURI;
import io.lettuce.core.api.StatefulRedisConnection;
import io.lettuce.core.api.sync.RedisCommands;
import lombok.extern.slf4j.Slf4j;
import org.apache.flink.configuration.Configuration;
import org.apache.flink.streaming.api.functions.source.RichSourceFunction;

import java.util.List;

/**
 * Redis 字典全量快照 Source。
 *
 * <p>启动时读取 {@code dev_post}/{@code gantry_ip}/{@code station_ip}，转换为
 * 位置字典广播快照；之后按 {@code redis-dictionary-refresh-ms} 周期刷新。
 * Redis 不可用时保留上一次成功快照并告警，不阻塞轨迹计算。</p>
 *
 * <p>注意：Redis 是缓存，权威源仍是 GaussDB 字典表；本 Source 只做读取。</p>
 */
@Slf4j
public class RedisDictionarySource extends RichSourceFunction<DictionarySnapshot> {

    private static final long serialVersionUID = 1L;

    private final TrailJobConfig config;

    private volatile boolean running = true;
    private transient RedisClient redisClient;
    private transient StatefulRedisConnection<String, String> connection;
    private transient volatile DictionarySnapshot lastSnapshot;

    public RedisDictionarySource(TrailJobConfig config) {
        this.config = config;
    }

    @Override
    public void open(Configuration parameters) throws Exception {
        super.open(parameters);
        RedisURI uri = RedisURI.create(config.getRedisUri());
        redisClient = RedisClient.create(uri);
        redisClient.setDefaultTimeout(java.time.Duration.ofSeconds(5));
        connection = redisClient.connect();
        log.info("[Flink字典] Redis 已连接: {}",
                TrailJobConfig.maskRedisUri(config.getRedisUri()));
    }

    @Override
    public void run(SourceContext<DictionarySnapshot> ctx) throws Exception {
        while (running) {
            try {
                DictionarySnapshot snapshot = loadSnapshot();
                lastSnapshot = snapshot;
                if (snapshot != null) {
                    ctx.collect(snapshot);
                    log.info("[Flink字典] 广播快照 version={}, entries={}",
                            snapshot.getVersion(), snapshot.getEntries().size());
                }
            } catch (Exception e) {
                log.warn("[Flink字典] 刷新失败，沿用上一版快照: {}", e.getMessage(), e);
                DictionarySnapshot fallback = lastSnapshot;
                if (fallback != null) {
                    ctx.collect(fallback);
                }
            }
            sleepInterruptibly(Math.max(30_000L, config.getRedisDictionaryRefreshMs()));
        }
    }

    private DictionarySnapshot loadSnapshot() {
        if (connection == null) {
            throw new IllegalStateException("Redis 未连接");
        }
        RedisCommands<String, String> commands = connection.sync();
        DictionarySnapshot snapshot = new DictionarySnapshot();
        snapshot.setVersion(System.currentTimeMillis());
        snapshot.setGeneratedAt(System.currentTimeMillis());
        snapshot.setFullSnapshot(true);
        snapshot.setSource("redis");

        for (String key : config.getRedisDictionaryKeys()) {
            String json = commands.get(key);
            if (json == null || json.trim().isEmpty()) {
                log.debug("[Flink字典] Redis key 不存在或为空: {}", key);
                continue;
            }
            JSONArray array = parseArray(json);
            if (array == null) {
                log.warn("[Flink字典] key={} 不是数组，跳过", key);
                continue;
            }
            for (int i = 0; i < array.size(); i++) {
                JSONObject item = array.getJSONObject(i);
                if (item == null) {
                    continue;
                }
                LocationInfo info = "dev_post".equals(key)
                        ? fromLocationDict(item)
                        : "gantry_ip".equals(key) ? fromGantryIp(item) : fromStationIp(item);
                if (info == null) {
                    continue;
                }
                merge(snapshot, info);
                if ("gantry_ip".equals(key)) {
                    mergeAlias(snapshot, info.getKey(), item.getString("ip"));
                } else if ("station_ip".equals(key)) {
                    mergeAlias(snapshot, info.getKey(), item.getString("ip"));
                } else {
                    mergeAlias(snapshot, info.getKey(), bareKey(info.getKey()));
                }
            }
            log.info("[Flink字典] 已加载 {} 条 {}", array.size(), key);
        }
        if (snapshot.getEntries().isEmpty()) {
            // Redis key 全部缺失/为空时，不能广播空全量快照去清空广播状态
            log.warn("[Flink字典] 未加载到任何字典条目，跳过本次全量替换");
            return null;
        }
        return snapshot;
    }

    private void merge(DictionarySnapshot snapshot, LocationInfo info) {
        LocationInfo existing = snapshot.getEntries().get(info.getKey());
        if (existing == null) {
            snapshot.put(info);
        } else {
            existing.mergeFrom(info);
        }
    }

    private void mergeAlias(DictionarySnapshot snapshot, String baseKey, String alias) {
        if (alias == null || alias.isEmpty() || alias.equals(baseKey)) {
            return;
        }
        LocationInfo base = snapshot.getEntries().get(baseKey);
        if (base == null) {
            return;
        }
        LocationInfo copy = new LocationInfo();
        copy.mergeFrom(base);
        copy.setKey(alias);
        merge(snapshot, copy);
    }

    private LocationInfo fromLocationDict(JSONObject item) {
        String rawCode = getString(item, "rawCode", "raw_code");
        if (rawCode == null) {
            return null;
        }
        LocationInfo info = new LocationInfo();
        info.setKey(rawCode);
        info.setType(getString(item, "type"));
        info.setName(getString(item, "name"));
        info.setStandardCode(getString(item, "standardCode", "standard_code"));
        info.setRoadCode(getString(item, "roadcode", "roadCode"));
        info.setRoadName(getString(item, "roadname", "roadName"));
        info.setSectionCode(getString(item, "sectioncode", "sectionCode"));
        info.setSectionName(getString(item, "sectionname", "sectionName"));
        info.setTollCode(getString(item, "tollcode", "tollCode"));
        info.setTollName(getString(item, "tollname", "tollName"));
        info.setOrgCode(getString(item, "orgcode", "orgCode"));
        info.setOrgName(getString(item, "orgname", "orgName"));
        info.setPileNo(getString(item, "pileNo", "pile_no"));
        info.setDirection(getString(item, "direction"));
        info.setLon(getString(item, "longitude", "lon"));
        info.setLat(getString(item, "latitude", "lat"));
        return info;
    }

    private LocationInfo fromGantryIp(JSONObject item) {
        String ip = getString(item, "ip");
        if (ip == null) {
            return null;
        }
        LocationInfo info = new LocationInfo();
        info.setKey("gantryip:" + ip);
        info.setType("gantry");
        info.setName(getString(item, "gantryName", "gantry_name"));
        info.setStandardCode(getString(item, "gantryCode", "gantry_code"));
        info.setOrgCode(getString(item, "orgCode", "org_code"));
        info.setTollCode(info.getStandardCode());
        return info;
    }

    private LocationInfo fromStationIp(JSONObject item) {
        String ip = getString(item, "ip");
        if (ip == null) {
            return null;
        }
        LocationInfo info = new LocationInfo();
        info.setKey("stationip:" + ip);
        info.setType("station");
        info.setName(getString(item, "tollName", "toll_name"));
        info.setStandardCode(getString(item, "tollCode", "toll_code"));
        info.setTollCode(info.getStandardCode());
        info.setTollName(info.getName());
        info.setOrgCode(getString(item, "orgCode", "org_code"));
        return info;
    }

    private String bareKey(String key) {
        int idx = key.indexOf(':');
        return idx > 0 ? key.substring(idx + 1) : key;
    }

    private String getString(JSONObject item, String... keys) {
        for (String key : keys) {
            String value = item.getString(key);
            if (value != null && !value.trim().isEmpty() && !"null".equalsIgnoreCase(value)) {
                return value.trim();
            }
        }
        return null;
    }

    @SuppressWarnings("unchecked")
    private JSONArray parseArray(String json) {
        try {
            Object parsed = JSON.parse(json);
            if (parsed instanceof String) {
                parsed = JSON.parse((String) parsed);
            }
            if (parsed instanceof JSONArray) {
                return (JSONArray) parsed;
            }
            if (parsed instanceof List) {
                return new JSONArray((List<Object>) parsed);
            }
            return null;
        } catch (Exception e) {
            log.warn("[Flink字典] JSON 解析失败: {}", e.getMessage());
            return null;
        }
    }

    private void sleepInterruptibly(long millis) throws InterruptedException {
        long deadline = System.currentTimeMillis() + millis;
        while (running && System.currentTimeMillis() < deadline) {
            Thread.sleep(1000L);
        }
    }

    @Override
    public void cancel() {
        running = false;
    }

    @Override
    public void close() throws Exception {
        running = false;
        if (connection != null) {
            connection.close();
        }
        if (redisClient != null) {
            redisClient.shutdown();
        }
        super.close();
    }
}
