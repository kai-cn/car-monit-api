package com.ruoyi.simulator.producer;

import com.alibaba.fastjson2.JSONArray;
import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.simulator.network.HighwayNetwork;
import com.ruoyi.simulator.network.HighwayNode;
import com.ruoyi.simulator.network.NodeType;
import io.lettuce.core.RedisClient;
import io.lettuce.core.RedisURI;
import io.lettuce.core.api.StatefulRedisConnection;
import io.lettuce.core.api.sync.RedisCommands;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * 将模拟路网写入 Redis 位置字典：dev_post / gantry_ip / station_ip。
 * 与 Flink 侧 RedisDictionaryService 的读取格式保持一致。
 */
public class RedisDictionaryBootstrapper {

    private static final Logger LOG = LoggerFactory.getLogger(RedisDictionaryBootstrapper.class);

    private final String redisUri;

    public RedisDictionaryBootstrapper(String redisUri) {
        if (redisUri == null || redisUri.trim().isEmpty()) {
            throw new IllegalArgumentException("redisUri 不能为空");
        }
        this.redisUri = redisUri;
    }

    public void bootstrap(HighwayNetwork network) {
        if (network == null) {
            throw new IllegalArgumentException("network 不能为空");
        }
        JSONArray devPost = new JSONArray();
        JSONArray gantryIp = new JSONArray();
        JSONArray stationIp = new JSONArray();

        for (HighwayNode node : network.getNodes()) {
            if (node.getType() == NodeType.GANTRY) {
                devPost.add(devPostEntry(node, "gantryip:" + node.getDeviceIp(),
                        "gantry", node.getGantryCode()));
                JSONObject mapping = new JSONObject();
                mapping.put("ip", node.getDeviceIp());
                mapping.put("gantryCode", node.getGantryCode());
                mapping.put("gantryName", node.getName());
                mapping.put("orgCode", node.getOrgCode());
                gantryIp.add(mapping);
            } else if (node.getType() == NodeType.STATION) {
                devPost.add(devPostEntry(node, "station:" + node.getStationCode(),
                        "station", node.getStationCode()));
                JSONObject mapping = new JSONObject();
                mapping.put("ip", node.getDeviceIp());
                mapping.put("tollCode", node.getStationCode());
                mapping.put("tollName", node.getName());
                mapping.put("orgCode", node.getOrgCode());
                stationIp.add(mapping);
            }
        }

        RedisClient client = RedisClient.create(RedisURI.create(redisUri));
        StatefulRedisConnection<String, String> connection = null;
        try {
            connection = client.connect();
            RedisCommands<String, String> commands = connection.sync();
            commands.set("dev_post", devPost.toJSONString());
            commands.set("gantry_ip", gantryIp.toJSONString());
            commands.set("station_ip", stationIp.toJSONString());
            LOG.info("[字典] 写入 Redis 完成: dev_post={}, gantry_ip={}, station_ip={}",
                    devPost.size(), gantryIp.size(), stationIp.size());
        } finally {
            if (connection != null) {
                connection.close();
            }
            client.shutdown();
        }
    }

    private JSONObject devPostEntry(HighwayNode node, String rawCode, String type, String standardCode) {
        JSONObject entry = new JSONObject();
        entry.put("rawCode", rawCode);
        entry.put("standardCode", standardCode);
        entry.put("type", type);
        entry.put("name", node.getName());
        entry.put("roadcode", node.getRoadCode());
        entry.put("sectioncode", node.getSectionCode());
        entry.put("orgcode", node.getOrgCode());
        entry.put("pileNo", node.getPileNo());
        entry.put("longitude", String.valueOf(node.getLon()));
        entry.put("latitude", String.valueOf(node.getLat()));
        return entry;
    }
}
