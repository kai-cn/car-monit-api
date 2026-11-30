package com.ruoyi.base.flink.model;

import lombok.Data;

import java.io.Serializable;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;

/**
 * 单车牌当前活跃轨迹（Flink keyed state 中保存的内容）。
 *
 * <p>只保留“进行中”的一条轨迹；超过 7 天的断链由 {@code TrailAggregator}
 * 关闭旧轨迹并新建。已经发布的历史版本不在这里重复保存。</p>
 */
@Data
public class ActiveTrail implements Serializable {

    private static final long serialVersionUID = 1L;

    public static final String OPEN = "OPEN";
    public static final String CLOSED = "CLOSED";

    /** 稳定轨迹 ID（同一次行程不变，贯穿多个版本） */
    private String trajectoryId;

    private String plateKey;

    /** 首点/末点业务时间（epoch millis） */
    private long startTime;
    private long endTime;
    private long lastPointTime;

    /** 已发布版本号与版本 UUID */
    private long versionNo;
    private String lastVersionUuid;

    /** OPEN / CLOSED */
    private String lifecycle = OPEN;

    /** 是否已满足出入口证据（对应 trailtype=1） */
    private boolean complete;

    /** 轨迹点按业务时间 + 来源优先级 + pointUuid 排序 */
    private List<TrailPoint> points = new ArrayList<>();

    /** 创建时间（仅用于状态排查） */
    private long createdAt;

    private int stateSchemaVersion = 1;

    public void addPoint(TrailPoint point) {
        if (point == null) {
            return;
        }
        for (TrailPoint existing : points) {
            if (existing.getPointUuid() != null
                    && existing.getPointUuid().equals(point.getPointUuid())) {
                return;
            }
        }
        points.add(point);
        sortPoints();
        recomputeBounds();
    }

    /** UPDATE 修正：同 pointUuid 的新内容覆盖旧点。 */
    public void upsertPoint(TrailPoint point) {
        if (point == null) {
            return;
        }
        points.removeIf(p -> p.getPointUuid() != null
                && p.getPointUuid().equals(point.getPointUuid()));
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
        points.sort(Comparator
                .comparingLong(TrailPoint::getCaptureTime)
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
