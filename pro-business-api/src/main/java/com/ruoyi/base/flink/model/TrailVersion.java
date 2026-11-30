package com.ruoyi.base.flink.model;

import lombok.Data;

import java.io.Serializable;
import java.util.ArrayList;
import java.util.List;

@Data
public class TrailVersion implements Serializable {
    private static final long serialVersionUID = 1L;

    public static final String REASON_INITIAL = "INITIAL";
    public static final String REASON_APPEND = "APPEND";
    public static final String REASON_LATE_EVENT = "LATE_EVENT";
    public static final String REASON_CORRECTION = "CORRECTION";
    public static final String REASON_GAP_CLOSE = "GAP_CLOSE";
    public static final String REASON_IDLE_CLOSE = "IDLE_CLOSE";
    public static final String REASON_FLUSH = "FLUSH";

    private String trajectoryId;
    private String versionUuid;
    private long versionNo;
    private String supersedesVersionUuid;
    private String plateKey;
    private int type;
    private int pointCount;
    private long enterTime;
    private long exitTime;
    private List<TrailPoint> points = new ArrayList<>();
    private String versionReason;
    private long createdAt;
    private boolean closed;

    public List<String> pointJsonList() {
        List<String> result = new ArrayList<>(points.size());
        for (TrailPoint point : points) {
            result.add(com.ruoyi.base.flink.util.TrailJsonCodec.pointToJson(point));
        }
        return result;
    }
}
