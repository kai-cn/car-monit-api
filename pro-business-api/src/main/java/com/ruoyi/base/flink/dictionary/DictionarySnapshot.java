package com.ruoyi.base.flink.dictionary;

import lombok.Data;

import java.io.Serializable;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;

@Data
public class DictionarySnapshot implements Serializable {
    private static final long serialVersionUID = 1L;

    private long version;
    private boolean fullSnapshot;
    private long generatedAt;
    private Map<String, LocationInfo> entries = new HashMap<>();
    private Set<String> deletedKeys = new HashSet<>();
    private String source;

    public void put(LocationInfo info) {
        if (info != null && info.getKey() != null && !info.getKey().isEmpty()) {
            entries.put(info.getKey(), info);
        }
    }

    public void delete(String key) {
        if (key != null && !key.isEmpty()) {
            deletedKeys.add(key);
        }
    }
}
