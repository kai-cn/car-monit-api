package com.ruoyi.base.flink.dictionary;

import com.alibaba.fastjson2.JSON;
import com.alibaba.fastjson2.JSONArray;
import com.alibaba.fastjson2.JSONObject;
import lombok.extern.slf4j.Slf4j;
import org.apache.flink.api.common.functions.RichMapFunction;
import org.apache.flink.configuration.Configuration;

/**
 * 字典增量变更解析：Kafka {@code trail-dictionary-change} -> 字典快照。
 *
 * <p>消息格式：</p>
 * <pre>
 * {
 *   "dictionaryVersion": 1730000000000,
 *   "fullSnapshot": false,
 *   "entries": [ {"key":"gantryip:1.2.3.4", "standardCode":"G001", ...} ],
 *   "deleted": ["gantryip:5.6.7.8"]
 * }
 * </pre>
 *
 * <p>删除使用 tombstone key；版本号必须单调，旧版本在广播侧被拒绝。</p>
 */
@Slf4j
public class DictionaryChangeParser extends RichMapFunction<String, DictionarySnapshot> {

    private static final long serialVersionUID = 1L;

    private transient long lastVersion;

    @Override
    public void open(Configuration parameters) throws Exception {
        lastVersion = 0L;
    }

    @Override
    public DictionarySnapshot map(String message) throws Exception {
        JSONObject root = JSON.parseObject(message);
        if (root == null) {
            return null;
        }
        long version = root.getLongValue("dictionaryVersion", System.currentTimeMillis());
        // 兼容字典版本是自增序号（远小于 epoch 毫秒）的情况：统一抬到毫秒级，
        // 与 Redis 全量快照的版本空间保持一致，避免增量永远被当成旧版本。
        if (version < 1_000_000_000_000L) {
            version = Math.max(System.currentTimeMillis(), lastVersion + 1);
        }
        if (version <= lastVersion) {
            log.info("[Flink字典增量] 忽略旧版本: {} <= {}", version, lastVersion);
            return null;
        }
        lastVersion = version;

        DictionarySnapshot snapshot = new DictionarySnapshot();
        snapshot.setVersion(version);
        snapshot.setGeneratedAt(System.currentTimeMillis());
        snapshot.setFullSnapshot(root.getBooleanValue("fullSnapshot", false));
        snapshot.setSource("kafka");

        JSONArray entries = root.getJSONArray("entries");
        if (entries != null) {
            for (int i = 0; i < entries.size(); i++) {
                JSONObject item = entries.getJSONObject(i);
                LocationInfo info = toLocation(item);
                if (info != null) {
                    snapshot.put(info);
                }
            }
        }
        JSONArray deleted = root.getJSONArray("deleted");
        if (deleted != null) {
            for (int i = 0; i < deleted.size(); i++) {
                snapshot.delete(deleted.getString(i));
            }
        }
        return snapshot;
    }

    private LocationInfo toLocation(JSONObject item) {
        if (item == null) {
            return null;
        }
        String key = item.getString("key");
        if (key == null || key.trim().isEmpty()) {
            return null;
        }
        LocationInfo info = new LocationInfo();
        info.setKey(key);
        info.setType(item.getString("type"));
        info.setName(item.getString("name"));
        info.setStandardCode(item.getString("standardCode"));
        info.setRoadCode(item.getString("roadCode"));
        info.setRoadName(item.getString("roadName"));
        info.setSectionCode(item.getString("sectionCode"));
        info.setSectionName(item.getString("sectionName"));
        info.setTollCode(item.getString("tollCode"));
        info.setTollName(item.getString("tollName"));
        info.setOrgCode(item.getString("orgCode"));
        info.setOrgName(item.getString("orgName"));
        info.setPileNo(item.getString("pileNo"));
        info.setDirection(item.getString("direction"));
        info.setLon(item.getString("lon"));
        info.setLat(item.getString("lat"));
        return info;
    }
}
