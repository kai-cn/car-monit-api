package com.ruoyi.base.flink.aggregate;

import lombok.Data;

import java.io.Serializable;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;

/** 单车进行中的轨迹状态（Flink 键控状态）。 */
@Data
public class TrailState implements Serializable {

    private static final long serialVersionUID = 1L;

    private String trajectoryId;
    private String plateKey;
    private List<PointRecord> points = new ArrayList<>();
    private long versionNo;
    private String lastVersionUuid;
    private long enterTime;
    private long exitTime;
    private boolean hasEnter;
    private boolean hasExit;
    private long lastEventTime;
    private long lastUpdateWall;
    private int trailType;
    private long dictionaryVersion;

    public void reset(String trajectoryId, String plateKey) {
        this.trajectoryId = trajectoryId;
        this.plateKey = plateKey;
        this.points = new ArrayList<>();
        this.versionNo = 0;
        this.lastVersionUuid = null;
        this.enterTime = 0;
        this.exitTime = 0;
        this.hasEnter = false;
        this.hasExit = false;
        this.lastEventTime = 0;
        this.lastUpdateWall = System.currentTimeMillis();
        this.trailType = 0;
    }

    public void add(PointRecord record) {
        points.add(record);
        points.sort(Comparator.comparingLong(PointRecord::getTime).thenComparing(PointRecord::getPointUuid));
        lastEventTime = Math.max(lastEventTime, record.getTime());
        lastUpdateWall = System.currentTimeMillis();
        if ("ZdTrails:FeeStationEnter".equals(record.getStateType())) {
            hasEnter = true;
            enterTime = record.getTime();
        } else if ("ZdTrails:FeeStationExit".equals(record.getStateType())) {
            hasExit = true;
            exitTime = record.getTime();
        }
        if (!hasEnter && !points.isEmpty()) {
            enterTime = points.get(0).getTime();
        }
        if (!hasExit && !points.isEmpty()) {
            exitTime = points.get(points.size() - 1).getTime();
        }
        trailType = hasEnter && hasExit ? 1 : 0;
    }

    public boolean contains(String pointUuid) {
        for (PointRecord point : points) {
            if (point.getPointUuid().equals(pointUuid)) {
                return true;
            }
        }
        return false;
    }

    public PointRecord find(String pointUuid) {
        for (PointRecord point : points) {
            if (point.getPointUuid().equals(pointUuid)) {
                return point;
            }
        }
        return null;
    }

    public boolean replace(String pointUuid, PointRecord record) {
        for (int i = 0; i < points.size(); i++) {
            if (points.get(i).getPointUuid().equals(pointUuid)) {
                points.set(i, record);
                points.sort(Comparator.comparingLong(PointRecord::getTime));
                lastUpdateWall = System.currentTimeMillis();
                return true;
            }
        }
        return false;
    }

    public List<String> pointJsonList() {
        List<String> list = new ArrayList<>(points.size());
        for (PointRecord point : points) {
            list.add(point.getJson());
        }
        return list;
    }

    public boolean isEmpty() {
        return points == null || points.isEmpty();
    }

    /** 轨迹点状态，保存时间、JSON 与指纹。 */
    @Data
    public static class PointRecord implements Serializable {
        private static final long serialVersionUID = 1L;

        private String pointUuid;
        private long time;
        private String stateType;
        private String json;
        private String fingerprint;
    }
}
