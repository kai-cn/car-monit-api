package com.ruoyi.base.flink.model;

import com.alibaba.fastjson2.JSON;
import lombok.Data;

import java.io.Serializable;
import java.util.ArrayList;
import java.util.List;

/** 轨迹版本，写入版本表、latest 表、Redis 与下游 Kafka。 */
@Data
public class TrailVersion implements Serializable {

    private static final long serialVersionUID = 1L;

    private String trajectoryId;
    private String versionUuid;
    private long versionNo;
    private String supersedesVersionUuid;
    private String plateKey;
    private int trailType;
    private List<String> points = new ArrayList<>();
    private long enterTime;
    private long exitTime;
    private String versionReason;
    private long sourceWatermark;
    private String jobVersion;
    private long dictionaryVersion;
    private long createdAt;

    public int pointCount() {
        return points == null ? 0 : points.size();
    }

    public String trailPointsJsonArray() {
        return JSON.toJSONString(points == null ? new ArrayList<String>() : points);
    }

    public boolean isEmpty() {
        return points == null || points.isEmpty();
    }
}
