package com.ruoyi.simulator.producer;

import com.alibaba.fastjson2.JSON;
import com.alibaba.fastjson2.JSONArray;
import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.simulator.network.HighwayNetwork;
import com.ruoyi.simulator.network.HighwayNode;
import io.lettuce.core.RedisClient;
import io.lettuce.core.RedisURI;
import io.lettuce.core.api.StatefulRedisConnection;
import io.lettuce.core.api.sync.RedisCommands;

import java.util.Locale;

/**
 * 把仿真路网写入 Redis 位置字典，保证 Flink 能把设备 IP/设施编码解析成
 * locationId/section/org/lon/lat，与真实 IoTDA 对接时的字典结构一致。
 */
public class RedisDictionaryBootstrapper {

    private final String redisUri;

    public RedisDictionaryBootstrapper(String redisUri) {
        this.redisUri = redisUri;
    }

    public void bootstrap(HighwayNetwork network) {
        RedisClient client = RedisClient.create(RedisURI.create(redisUri));
        StatefulRedisConnection<String, String> connection = client.connect();
        try {
            RedisCommands<String, String> commands = connection.sync();
            JSONArray devPost = new JSONArray();
            JSONArray gantryIp = new JSONArray();
            JSONArray stationIp = new JSONArray();
            for (HighwayNode node : network.allNodes()) {
                if (node.isGantry()) {
                    devPost.add(location(node, "gantryip:" + node.getDeviceIp(), "gantry"));
                    devPost.add(location(node, "gantry:" + node.getCode(), "gantry"));
                    JSONObject ip = new JSONObject();
                    ip.put("ip", node.getDeviceIp());
                    ip.put("gantryCode", node.getCode());
                    ip.put("gantryName", node.getName());
                    ip.put("orgCode", node.getOrgCode());
                    gantryIp.add(ip);
                } else if (node.isToll()) {
                    devPost.add(location(node, "stationip:" + node.getDeviceIp(), "station"));
                    devPost.add(location(node, "station:" + node.getCode(), "station"));
                    JSONObject ip = new JSONObject();
                    ip.put("ip", node.getDeviceIp());
                    ip.put("tollCode", node.getCode());
                    ip.put("tollName", node.getName());
                    ip.put("orgCode", node.getOrgCode());
                    stationIp.add(ip);
                }
            }
            commands.set("dev_post", JSON.toJSONString(devPost));
            commands.set("gantry_ip", JSON.toJSONString(gantryIp));
            commands.set("station_ip", JSON.toJSONString(stationIp));
            System.out.println("Redis 字典已写入: dev_post=" + devPost.size()
                    + ", gantry_ip=" + gantryIp.size() + ", station_ip=" + stationIp.size());
        } finally {
            connection.close();
            client.shutdown();
        }
    }

    private JSONObject location(HighwayNode node, String rawCode, String type) {
        JSONObject item = new JSONObject();
        item.put("rawCode", rawCode);
        item.put("standardCode", node.getCode());
        item.put("type", type);
        item.put("name", node.getName());
        item.put("roadcode", node.getRoadCode());
        item.put("roadname", node.getRoadName());
        item.put("sectioncode", node.getSectionCode());
        item.put("sectionname", node.getSectionName());
        item.put("orgcode", node.getOrgCode());
        item.put("orgname", node.getOrgName());
        item.put("pileNo", node.getPileNo());
        item.put("longitude", String.format(Locale.ROOT, "%.6f", node.getLon()));
        item.put("latitude", String.format(Locale.ROOT, "%.6f", node.getLat()));
        if (node.isToll()) {
            item.put("tollcode", node.getCode());
            item.put("tollname", node.getName());
        }
        return item;
    }
}
