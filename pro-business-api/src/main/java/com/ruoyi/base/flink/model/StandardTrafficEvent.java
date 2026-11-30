package com.ruoyi.base.flink.model;

import lombok.Data;

import java.io.Serializable;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

@Data
public class StandardTrafficEvent implements Serializable {
    private static final long serialVersionUID = 1L;

    private int schemaVersion = 1;
    private String eventId;
    private String pointUuid;
    private String stateType;
    private String sourceSystem;
    private String sourceTable;
    private String sourceKey;
    private String plateRaw;
    private String plateCore;
    private Integer plateColorCode;
    private String plateKey;
    private long captureTime;
    private long ingestTime;
    private Boolean direction;
    private String locationCode;
    private String locationId;
    private boolean locationResolved;
    private String roadCode;
    private String sectionCode;
    private String orgCode;
    private String pileNo;
    private String lon;
    private String lat;
    private Map<String, String> attributes = new HashMap<>();
    private List<String> qualityFlags = new ArrayList<>();
    private TrafficOperation operation = TrafficOperation.UPSERT;
    private String rawMessage;
    private int stateTypePriority;

    public void addQualityFlag(String flag) {
        if (flag != null && !qualityFlags.contains(flag)) {
            qualityFlags.add(flag);
        }
    }

    public String attribute(String key) {
        return attributes == null ? null : attributes.get(key);
    }
}
