package com.ruoyi.base.flink.dictionary;

import com.alibaba.fastjson2.JSON;
import com.alibaba.fastjson2.JSONArray;
import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.base.flink.model.DictionarySnapshot;
import com.ruoyi.base.flink.model.LocationInfo;

/** 字典增量消息解析：支持 {version, entries, deletedKeys} 与单条位置两种形态。 */
public final class DictionaryKafkaParser {

    private DictionaryKafkaParser() {
    }

    public static DictionarySnapshot parse(String message) {
        JSONObject root = JSON.parseObject(message);
        DictionarySnapshot snapshot = new DictionarySnapshot();
        snapshot.setGeneratedAt(System.currentTimeMillis());
        snapshot.setSource("kafka");
        snapshot.setVersion(root.getLongValue("version", System.currentTimeMillis()));
        snapshot.setFullSnapshot(root.getBooleanValue("fullSnapshot"));
        JSONArray entries = root.getJSONArray("entries");
        if (entries != null) {
            for (int i = 0; i < entries.size(); i++) {
                JSONObject object = entries.getJSONObject(i);
                LocationInfo info = LocationInfo.fromMap(object);
                if (info.getKey() == null) {
                    info.setKey(object.getString("key"));
                }
                snapshot.put(info);
            }
        } else {
            LocationInfo info = LocationInfo.fromMap(root);
            if (info.getKey() == null) {
                info.setKey(root.getString("key"));
            }
            snapshot.put(info);
        }
        JSONArray deleted = root.getJSONArray("deletedKeys");
        if (deleted != null) {
            for (int i = 0; i < deleted.size(); i++) {
                snapshot.delete(deleted.getString(i));
            }
        }
        return snapshot;
    }
}
