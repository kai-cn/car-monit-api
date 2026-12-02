/*
 * @description 路线几何工具。用 Catmull-Rom 样条把城市锚点拟合成平滑曲线并按等距重采样，
 *              使门架落点沿真实走向分布，而不是锚点之间的直线折线——
 *              直线折线会让大屏上的轨迹出现明显折角，不符合高速实际形态。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.simulator.network;

import com.ruoyi.flink.common.geo.GeoUtils;

import java.util.ArrayList;
import java.util.List;

/**
 * 折线/样条几何工具。
 */
public final class RoadGeometry {

    private RoadGeometry() {
    }

    /**
     * Catmull-Rom 样条插值并按固定距离重采样。
     *
     * @param anchors 锚点 {lon, lat}，至少 2 个
     * @param stepMeters 重采样间距（米）
     * @return 等距折线点
     */
    public static List<double[]> spline(List<double[]> anchors, double stepMeters) {
        if (anchors.size() < 2) {
            throw new IllegalArgumentException("锚点至少需要 2 个");
        }
        List<double[]> dense = new ArrayList<double[]>();
        for (int i = 0; i < anchors.size() - 1; i++) {
            double[] p0 = anchors.get(Math.max(0, i - 1));
            double[] p1 = anchors.get(i);
            double[] p2 = anchors.get(i + 1);
            double[] p3 = anchors.get(Math.min(anchors.size() - 1, i + 2));
            int steps = 80;
            for (int s = 0; s < steps; s++) {
                double t = (double) s / steps;
                dense.add(catmullRom(p0, p1, p2, p3, t));
            }
        }
        dense.add(anchors.get(anchors.size() - 1));

        // 按距离等距重采样，保证门架间距与真实里程一致
        List<double[]> result = new ArrayList<double[]>();
        result.add(dense.get(0));
        double accumulated = 0D;
        for (int i = 1; i < dense.size(); i++) {
            double[] prev = dense.get(i - 1);
            double[] curr = dense.get(i);
            accumulated += GeoUtils.distanceMeters(prev[0], prev[1], curr[0], curr[1]);
            if (accumulated >= stepMeters) {
                result.add(curr);
                accumulated = 0D;
            }
        }
        if (result.size() < 2) {
            result.add(dense.get(dense.size() - 1));
        }
        return result;
    }

    /** 累计里程数组，长度与点集一致。 */
    public static double[] cumulative(List<double[]> points) {
        double[] cumulative = new double[points.size()];
        for (int i = 1; i < points.size(); i++) {
            double[] a = points.get(i - 1);
            double[] b = points.get(i);
            cumulative[i] = cumulative[i - 1] + GeoUtils.distanceMeters(a[0], a[1], b[0], b[1]);
        }
        return cumulative;
    }

    /** 二分查找指定里程对应的点下标。 */
    public static int indexAt(double[] cumulative, double distance) {
        int low = 0;
        int high = cumulative.length - 1;
        while (low < high) {
            int mid = (low + high) >>> 1;
            if (cumulative[mid] < distance) {
                low = mid + 1;
            } else {
                high = mid;
            }
        }
        return Math.min(low, cumulative.length - 1);
    }

    /** 返回位于 [fromMeters, toMeters] 区间的点（含边界）。 */
    public static List<double[]> slice(List<double[]> points, double[] cumulative, double fromMeters, double toMeters) {
        List<double[]> result = new ArrayList<double[]>();
        for (int i = 0; i < points.size(); i++) {
            if (cumulative[i] >= fromMeters && cumulative[i] <= toMeters) {
                result.add(points.get(i));
            }
        }
        return result;
    }

    private static double[] catmullRom(double[] p0, double[] p1, double[] p2, double[] p3, double t) {
        double t2 = t * t;
        double t3 = t2 * t;
        double x = 0.5D * ((2 * p1[0]) + (-p0[0] + p2[0]) * t
                + (2 * p0[0] - 5 * p1[0] + 4 * p2[0] - p3[0]) * t2
                + (-p0[0] + 3 * p1[0] - 3 * p2[0] + p3[0]) * t3);
        double y = 0.5D * ((2 * p1[1]) + (-p0[1] + p2[1]) * t
                + (2 * p0[1] - 5 * p1[1] + 4 * p2[1] - p3[1]) * t2
                + (-p0[1] + 3 * p1[1] - 3 * p2[1] + p3[1]) * t3);
        return new double[]{x, y};
    }
}
