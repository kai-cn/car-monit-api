package com.ruoyi.base.flink.model;

import lombok.Data;

import java.io.Serializable;
import java.util.HashMap;
import java.util.Map;

@Data
public class TrailPoint implements Serializable {
    private static final long serialVersionUID = 1L;

    private String pointUuid;
    private String stateType;
    private long captureTime;
    private Boolean direction;
    private String locationCode;
    private String locationId;
    private String plateNumber;
    private String roadCode;
    private String sectionCode;
    private String orgCode;
    private String pileNo;
    private String lon;
    private String lat;
    private Map<String, String> attributes = new HashMap<>();
    private int sortPriority;

    public String attribute(String key) {
        return attributes == null ? null : attributes.get(key);
    }
}
