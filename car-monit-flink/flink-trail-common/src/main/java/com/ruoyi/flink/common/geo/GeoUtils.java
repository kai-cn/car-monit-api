/*
 * @description 地理计算工具。轨迹合理性校验（相邻点隐含车速）和模拟器插值都依赖同一套球面距离算法，
 *              放在 common 保证「生成端认为合理」与「校验端认为合理」使用同一口径。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.geo;

/**
 * 地理距离与插值。
 */
public final class GeoUtils {

    /** 地球平均半径（米）。 */
    private static final double EARTH_RADIUS_M = 6371008.8D;

    private GeoUtils() {
    }

    /**
     * Haversine 球面距离。
     *
     * @return 两点间距离（米）
     */
    public static double distanceMeters(double lon1, double lat1, double lon2, double lat2) {
        double dLat = Math.toRadians(lat2 - lat1);
        double dLon = Math.toRadians(lon2 - lon1);
        double a = Math.sin(dLat / 2) * Math.sin(dLat / 2)
                + Math.cos(Math.toRadians(lat1)) * Math.cos(Math.toRadians(lat2))
                * Math.sin(dLon / 2) * Math.sin(dLon / 2);
        return 2 * EARTH_RADIUS_M * Math.asin(Math.min(1.0D, Math.sqrt(a)));
    }

    /**
     * 线性插值（经纬度平面近似）。用于在相邻门架之间补出平滑轨迹点，
     * 距离通常在 10km 量级，平面近似误差远小于 GPS 漂移，可接受。
     */
    public static double[] interpolate(double lon1, double lat1, double lon2, double lat2, double ratio) {
        double r = Math.max(0D, Math.min(1D, ratio));
        return new double[]{lon1 + (lon2 - lon1) * r, lat1 + (lat2 - lat1) * r};
    }

    /** 校验经纬度是否落在中国大陆合理范围，用于过滤设备脏坐标。 */
    public static boolean isPlausibleChinaCoordinate(double lon, double lat) {
        return lon > 73.0D && lon < 135.5D && lat > 3.5D && lat < 53.6D;
    }
}
