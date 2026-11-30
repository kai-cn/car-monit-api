package com.ruoyi.base.flink.model;

import lombok.Data;

import java.io.Serializable;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;

@Data
public class ActiveTrail implements Serializable {
    private static final long serialVersionUID = 1L;
    public static final String OPEN = "OPEN";
    public static final String CLOSED = "CLOSED";

    private String trajectoryId;
    private String plateKey;
    private long startTime;
    private long endTime;
    private long lastPointTime;
    private long versionNo;
    private String lastVersionUuid;
    private String lifecycle = OPEN;
    private boolean complete;
    private List<TrailPoint> points = new ArrayList<>();
    private long createdAt;
    private int stateSchemaVersion = 1;

    public void addPoint(TrailPoint point) {
        if (point == null) {
            return;
        }
        for (TrailPoint existing : points) {
            if (existing.getPointUuid() != null && existing.getPointUuid().equals(point.getPointUuid())) {
                return;
            }
        }
        points.add(point);
        sortPoints();
        recomputeBounds();
    }

    public void upsertPoint(TrailPoint point) {
        if (point == null) {
            return;
        }
        points.removeIf(p -> p.getPointUuid() != null && p.getPointUuid().equals(point.getPointUuid()));
        points.add(point);
        sortPoints();
        recomputeBounds();
    }

    public boolean removePoint(String pointUuid) {
        if (pointUuid == null) {
            return false;
        }
        boolean removed = points.removeIf(p -> pointUuid.equals(p.getPointUuid()));
        if (removed) {
            sortPoints();
            recomputeBounds();
            if (points.isEmpty()) {
                startTime = 0L;
                endTime = 0L;
                lastPointTime = 0L;
            }
        }
        return removed;
    }

    public void sortPoints() {
        points.sort(Comparator.comparingLong(TrailPoint::getCaptureTime)
                .thenComparingInt(TrailPoint::getSortPriority)
                .thenComparing(p -> p.getPointUuid() == null ? "" : p.getPointUuid()));
    }

    public void recomputeBounds() {
        if (points.isEmpty()) {
            startTime = 0L;
            endTime = 0L;
            lastPointTime = 0L;
            return;
        }
        startTime = points.get(0).getCaptureTime();
        endTime = points.get(points.size() - 1).getCaptureTime();
        lastPointTime = endTime;
    }

    public boolean containsPoint(String pointUuid) {
        if (pointUuid == null) {
            return false;
        }
        for (TrailPoint point : points) {
            if (pointUuid.equals(point.getPointUuid())) {
                return true;
            }
        }
        return false;
    }
}
