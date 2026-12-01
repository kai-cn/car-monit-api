package com.ruoyi.base.flink.dictionary;

import com.alibaba.fastjson2.JSON;
import com.alibaba.fastjson2.JSONArray;
import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.base.flink.model.DictionarySnapshot;
import com.ruoyi.base.flink.model.LocationInfo;
import io.lettuce.core.RedisClient;
import io.lettuce.core.RedisURI;
import io.lettuce.core.api.StatefulRedisConnection;
import io.lettuce.core.api.sync.RedisCommands;

/** 从 Redis 读取位置字典：dev_post / gantry_ip / station_ip。 */
public class RedisDictionaryService implements AutoCloseable {

    private final String redisUri;
    private RedisClient client;
    private StatefulRedisConnection<String, String> connection;

    public RedisDictionaryService(String redisUri) {
        this.redisUri = redisUri;
    }

    private void ensureConnected() {
        if (connection == null) {
            client = RedisClient.create(RedisURI.create(redisUri));
            connection = client.connect();
        }
    }

    public DictionarySnapshot load() {
        ensureConnected();
        RedisCommands<String, String> commands = connection.sync();
        String devPost = commands.get("dev_post");
        String gantryIp = commands.get("gantry_ip");
        String stationIp = commands.get("station_ip");
        if (isEmpty(devPost) && isEmpty(gantryIp) && isEmpty(stationIp)) {
            throw new IllegalStateException("Redis 位置字典为空，拒绝用空快照覆盖现有字典");
        }
        DictionarySnapshot snapshot = new DictionarySnapshot();
        snapshot.setVersion(System.currentTimeMillis());
        snapshot.setGeneratedAt(System.currentTimeMillis());
        snapshot.setFullSnapshot(true);
        snapshot.setSource("redis");
        mergeDevPost(snapshot, devPost);
        mergeIpDictionary(snapshot, gantryIp, "gantry");
        mergeIpDictionary(snapshot, stationIp, "station");
        if (snapshot.getEntries().isEmpty()) {
            throw new IllegalStateException("Redis 位置字典解析后为空");
        }
        return snapshot;
    }

    private void mergeDevPost(DictionarySnapshot snapshot, String json) {
        if (isEmpty(json)) {
            return;
        }
        JSONArray array = JSON.parseArray(json);
        for (int i = 0; i < array.size(); i++) {
            JSONObject object = array.getJSONObject(i);
            LocationInfo info = LocationInfo.fromMap(object);
            String rawCode = info.getRawCode();
            if (rawCode == null || rawCode.isEmpty()) {
                continue;
            }
            info.setKey(rawCode);
            snapshot.put(info);
            if (info.getStandardCode() != null && info.getType() != null) {
                LocationInfo alias = copy(info);
                alias.setKey(info.getType() + ":" + info.getStandardCode());
                snapshot.put(alias);
            }
        }
    }

    private void mergeIpDictionary(DictionarySnapshot snapshot, String json, String type) {
        if (isEmpty(json)) {
            return;
        }
        JSONArray array = JSON.parseArray(json);
        for (int i = 0; i < array.size(); i++) {
            JSONObject object = array.getJSONObject(i);
            String ip = object.getString("ip");
            String code = "gantry".equals(type) ? object.getString("gantryCode") : object.getString("tollCode");
            String name = "gantry".equals(type) ? object.getString("gantryName") : object.getString("tollName");
            if (ip == null || ip.isEmpty()) {
                continue;
            }
            LocationInfo info = new LocationInfo();
            info.setKey(type + "ip:" + ip);
            info.setRawCode(info.getKey());
            info.setStandardCode(code);
            info.setType(type);
            info.setName(name);
            info.setOrgCode(object.getString("orgCode"));
            // dev_post 中的条目带有经纬度，IP 字典只补充缺失项，避免覆盖富字段
            if (!snapshot.getEntries().containsKey(info.getKey())) {
                snapshot.put(info);
            }
            if (code != null && !code.isEmpty()) {
                LocationInfo alias = copy(info);
                alias.setKey(type + ":" + code);
                if (!snapshot.getEntries().containsKey(alias.getKey())) {
                    snapshot.put(alias);
                }
            }
        }
    }

    private LocationInfo copy(LocationInfo source) {
        LocationInfo target = new LocationInfo();
        target.setKey(source.getKey());
        target.setRawCode(source.getRawCode());
        target.setStandardCode(source.getStandardCode());
        target.setType(source.getType());
        target.setName(source.getName());
        target.setRoadCode(source.getRoadCode());
        target.setSectionCode(source.getSectionCode());
        target.setOrgCode(source.getOrgCode());
        target.setPileNo(source.getPileNo());
        target.setLongitude(source.getLongitude());
        target.setLatitude(source.getLatitude());
        return target;
    }

    private boolean isEmpty(String value) {
        return value == null || value.trim().isEmpty() || "[]".equals(value.trim());
    }

    @Override
    public void close() {
        if (connection != null) {
            connection.close();
        }
        if (client != null) {
            client.shutdown();
        }
    }
}
