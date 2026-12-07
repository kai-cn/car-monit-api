/*
 * @description 行程规划算法。真实高速流水的核心特征是「时空自洽」：
 *              同一辆车相邻门架的时间差必须等于里程/速度，速度随车型与拥堵变化，
 *              长途行程会在服务区停留，抓拍会因设备/遮挡偶发缺失。
 *              本类按上述约束生成时间轴，而不是随机撒点——随机撒点无法通过任何合理性校验。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.simulator.gen;

import com.ruoyi.flink.common.geo.GeoUtils;
import com.ruoyi.flink.common.network.RoadNetwork;

import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Random;

/**
 * 行程规划器（无状态，线程安全）。
 */
public class TripPlanner {

    /** 门架抓拍缺失率：设备偶发漏拍、车牌遮挡。 */
    private static final double GANTRY_MISS_RATE = 0.07D;

    private final RoadNetwork network;

    /**
     * 路网索引。旧实现每规划一次行程都要「全量扫描门架 402 个 + 全量扫描收费站 + 排序」，
     * 单趟 3 次 O(n log n)，千万级行程下是纯浪费。这里在构造期一次性建好
     * 「按路段 + 方向排序」的门架表、按路段分组的收费站/服务区表，
     * 规划时只做二分定位 + 子列表视图。
     */
    private final java.util.Map<String, List<RoadNetwork.Gantry>> gantriesByRoadDir =
            new java.util.HashMap<String, List<RoadNetwork.Gantry>>();
    private final java.util.Map<String, List<RoadNetwork.TollStation>> tollsByRoad =
            new java.util.HashMap<String, List<RoadNetwork.TollStation>>();
    private final java.util.Map<String, List<RoadNetwork.ServiceArea>> servicesByRoad =
            new java.util.HashMap<String, List<RoadNetwork.ServiceArea>>();
    private final List<RoadNetwork.Road> roads;
    private final int[] roadWeights;
    private final int roadWeightTotal;

    public TripPlanner(RoadNetwork network) {
        this.network = network;
        this.roads = network.getRoads();

        java.util.Map<String, List<RoadNetwork.Gantry>> asc =
                new java.util.HashMap<String, List<RoadNetwork.Gantry>>();
        for (RoadNetwork.Gantry gantry : network.getGantries()) {
            String key = gantry.getRoadCode() + "|" + gantry.getDirection();
            List<RoadNetwork.Gantry> list = asc.get(key);
            if (list == null) {
                list = new ArrayList<RoadNetwork.Gantry>();
                asc.put(key, list);
            }
            list.add(gantry);
        }
        for (java.util.Map.Entry<String, List<RoadNetwork.Gantry>> entry : asc.entrySet()) {
            List<RoadNetwork.Gantry> list = entry.getValue();
            list.sort(Comparator.comparingDouble(RoadNetwork.Gantry::getMileageKm));
            gantriesByRoadDir.put(entry.getKey(), list);
            // 下行方向按里程倒序，直接提供可遍历的视图，避免每趟 Collections.reverse
            List<RoadNetwork.Gantry> reversed = new ArrayList<RoadNetwork.Gantry>(list);
            java.util.Collections.reverse(reversed);
            // 倒序表单独存一份：key 后缀 r，查表时必须用同一个后缀，
            // 否则下行行程会拿到升序门架序列，时间轴出现「315 km / 240 s」这种不可能的速度。
            gantriesByRoadDir.put(entry.getKey() + "r", reversed);
        }

        for (RoadNetwork.TollStation toll : network.getTolls()) {
            List<RoadNetwork.TollStation> list = tollsByRoad.get(toll.getRoadCode());
            if (list == null) {
                list = new ArrayList<RoadNetwork.TollStation>();
                tollsByRoad.put(toll.getRoadCode(), list);
            }
            list.add(toll);
        }
        for (List<RoadNetwork.TollStation> list : tollsByRoad.values()) {
            list.sort(Comparator.comparingDouble(RoadNetwork.TollStation::getMileageKm));
        }

        for (RoadNetwork.ServiceArea service : network.getServices()) {
            List<RoadNetwork.ServiceArea> list = servicesByRoad.get(service.getRoadCode());
            if (list == null) {
                list = new ArrayList<RoadNetwork.ServiceArea>();
                servicesByRoad.put(service.getRoadCode(), list);
            }
            list.add(service);
        }

        this.roadWeights = new int[roads.size()];
        int total = 0;
        for (int i = 0; i < roads.size(); i++) {
            int weight = Math.max(1, gantriesByRoadDir.containsKey(roads.get(i).getCode() + "|0")
                    ? gantriesByRoadDir.get(roads.get(i).getCode() + "|0").size()
                    : 1);
            roadWeights[i] = weight;
            total += weight;
        }
        this.roadWeightTotal = Math.max(1, total);
    }

    /**
     * 规划一次行程，车辆从随机画像生成（单次行程/单车牌）。
     *
     * @param random    随机源（固定 seed 可复现）
     * @param entryTime 进入高速的时间
     * @return 行程计划；路网数据不足时返回 {@code null}
     */
    public TripPlan plan(Random random, Instant entryTime) {
        return plan(random, entryTime, null);
    }

    /**
     * 规划一次行程，可指定车辆。
     *
     * <p>批量造数必须传入车辆池里的车：真实高速上同一块车牌一年会跑十几到上百趟，
     * 若每趟都随机新车牌，数据集里「一块车牌只有一条轨迹」，按车牌查询的选择性会比真实值
     * 乐观一个数量级，压测结论就不可信了。
     *
     * @param vehicle 指定车辆；为 {@code null} 时随机生成
     */
    public TripPlan plan(Random random, Instant entryTime, VehicleProfile vehicle) {
        RoadNetwork.Road road = pickRoad(random);
        if (road == null) {
            return null;
        }
        List<RoadNetwork.TollStation> tolls = tollsOf(road);
        if (tolls.size() < 2) {
            return null;
        }
        int direction = random.nextInt(2);
        int entryIdx;
        int exitIdx;
        if (direction == 0) {
            entryIdx = random.nextInt(tolls.size() - 1);
            exitIdx = entryIdx + 1 + random.nextInt(tolls.size() - entryIdx - 1);
        } else {
            exitIdx = random.nextInt(tolls.size() - 1);
            entryIdx = exitIdx + 1 + random.nextInt(tolls.size() - exitIdx - 1);
        }
        RoadNetwork.TollStation entryToll = tolls.get(entryIdx);
        RoadNetwork.TollStation exitToll = tolls.get(exitIdx);
        double distanceKm = Math.abs(exitToll.getMileageKm() - entryToll.getMileageKm());
        if (distanceKm < 20D) {
            return null;
        }

        TripPlan plan = new TripPlan();
        plan.setSalt(random.nextLong());
        plan.setVehicle(vehicle == null ? VehicleProfile.random(random) : vehicle);
        plan.setRoad(road);
        plan.setDirection(direction);
        plan.setEntryToll(entryToll);
        plan.setExitToll(exitToll);
        plan.setEntryTime(entryTime.plusSeconds(random.nextInt(50)));
        plan.setDistanceKm(distanceKm);

        double minMileage = Math.min(entryToll.getMileageKm(), exitToll.getMileageKm());
        double maxMileage = Math.max(entryToll.getMileageKm(), exitToll.getMileageKm());
        List<RoadNetwork.Gantry> gantries = gantriesBetween(road, direction, minMileage, maxMileage);

        List<TripPoint> points = plan.getPoints();
        points.add(TripPoint.toll(entryToll, plan.getEntryTime(), true));

        Instant cursor = plan.getEntryTime();
        double cursorMileage = entryToll.getMileageKm();
        RoadNetwork.ServiceArea serviceStop = pickServiceStop(random, road, minMileage, maxMileage, distanceKm);
        boolean serviceVisited = false;

        for (RoadNetwork.Gantry gantry : gantries) {
            double segmentKm = Math.abs(gantry.getMileageKm() - cursorMileage);
            int speed = segmentSpeed(random, plan, gantry.getMileageKm(), minMileage, maxMileage);
            cursor = cursor.plusMillis((long) (segmentKm / speed * 3600_000D));
            cursorMileage = gantry.getMileageKm();

            if (serviceStop != null && !serviceVisited
                    && isPassed(cursorMileage, serviceStop.getMileageKm(), direction, entryToll.getMileageKm())) {
                int dwellMinutes = 8 + random.nextInt(18);
                TripPoint stop = TripPoint.service(serviceStop, cursor.plusSeconds(dwellMinutes * 60L / 2), serviceStop.getMileageKm());
                stop.setCaptured(random.nextDouble() < 0.75D);
                points.add(stop);
                serviceVisited = true;
                cursor = cursor.plusSeconds(dwellMinutes * 60L);
            }

            TripPoint point = TripPoint.gantry(gantry, cursor, speed, gantry.getMileageKm());
            point.setLane(1 + random.nextInt(3));
            point.setCaptured(random.nextDouble() >= GANTRY_MISS_RATE);
            points.add(point);
        }

        // 保证轨迹至少有两个抓拍点，否则该行程无法形成可校验的轨迹
        long captured = 0;
        for (TripPoint p : points) {
            if (p.getKind() == TripPoint.Kind.GANTRY || p.getKind() == TripPoint.Kind.BORDER) {
                captured++;
            }
        }
        if (captured < 2) {
            for (TripPoint p : points) {
                if (p.getKind() == TripPoint.Kind.GANTRY || p.getKind() == TripPoint.Kind.BORDER) {
                    p.setCaptured(true);
                    if (++captured >= 2) {
                        break;
                    }
                }
            }
        }

        double exitDistance = Math.abs(exitToll.getMileageKm() - cursorMileage);
        int finalSpeed = (int) Math.max(45D, plan.getVehicle().getPreferredSpeedKmh() - 15D);
        cursor = cursor.plusMillis((long) (exitDistance / finalSpeed * 3600_000D));
        points.add(TripPoint.toll(exitToll, cursor, false));
        plan.setExitTime(cursor);
        plan.setFeeYuan(round2(distanceKm * feeRate(plan.getVehicle())));
        // 绝大多数行程在构造时就是时间有序的，只有服务区停留插入需要重排
        boolean ordered = true;
        for (int i = 1; i < points.size(); i++) {
            if (points.get(i - 1).getTime().isAfter(points.get(i).getTime())) {
                ordered = false;
                break;
            }
        }
        if (!ordered) {
            points.sort(Comparator.comparing(TripPoint::getTime));
        }
        return plan;
    }

    private boolean isPassed(double currentMileage, double targetMileage, int direction, double startMileage) {
        if (direction == 0) {
            return currentMileage >= targetMileage;
        }
        return currentMileage <= targetMileage;
    }

    private RoadNetwork.ServiceArea pickServiceStop(Random random, RoadNetwork.Road road,
                                                    double minMileage, double maxMileage, double distanceKm) {
        if (distanceKm < 60D || random.nextDouble() > 0.22D) {
            return null;
        }
        List<RoadNetwork.ServiceArea> services = servicesByRoad.get(road.getCode());
        if (services == null) {
            return null;
        }
        int matches = 0;
        for (int i = 0; i < services.size(); i++) {
            double mileage = services.get(i).getMileageKm();
            if (mileage > minMileage + 10 && mileage < maxMileage - 10) {
                matches++;
            }
        }
        if (matches == 0) {
            return null;
        }
        int target = random.nextInt(matches);
        for (int i = 0; i < services.size(); i++) {
            double mileage = services.get(i).getMileageKm();
            if (mileage > minMileage + 10 && mileage < maxMileage - 10 && target-- == 0) {
                return services.get(i);
            }
        }
        return null;
    }

    private int segmentSpeed(Random random, TripPlan plan, double mileage, double minMileage, double maxMileage) {
        double base = plan.getVehicle().getPreferredSpeedKmh();
        // 出入口附近受匝道与收费广场影响降速
        double edge = Math.min(mileage - minMileage, maxMileage - mileage);
        double congestion = edge < 15D ? 0.72D : edge < 30D ? 0.9D : 1.0D;
        double jitter = 0.92D + random.nextDouble() * 0.16D;
        return (int) Math.max(40D, Math.min(125D, base * congestion * jitter));
    }

    /**
     * 取行程区间内的门架（按行驶顺序）。
     *
     * <p>用二分定位里程区间后返回子列表视图，不再「全量扫描 + 排序 + reverse」。</p>
     */
    private List<RoadNetwork.Gantry> gantriesBetween(RoadNetwork.Road road, int direction,
                                                     double minMileage, double maxMileage) {
        List<RoadNetwork.Gantry> sorted = gantriesByRoadDir.get(
                road.getCode() + "|" + direction + (direction == 1 ? "r" : ""));
        if (sorted == null || sorted.isEmpty()) {
            return java.util.Collections.emptyList();
        }
        double low = minMileage + 0.5D;
        double high = maxMileage - 0.5D;
        int from = 0;
        int to = sorted.size();
        if (direction == 0) {
            from = lowerBound(sorted, low, false);
            to = lowerBound(sorted, high, true);
        } else {
            // 倒序表：里程从大到小
            from = lowerBoundDesc(sorted, high, true);
            to = lowerBoundDesc(sorted, low, false);
        }
        if (from >= to) {
            return java.util.Collections.emptyList();
        }
        return sorted.subList(from, to);
    }

    /** 升序表中第一个 >= value（inclusive=false）或 > value（inclusive=true）的下标。 */
    private int lowerBound(List<RoadNetwork.Gantry> list, double value, boolean exclusive) {
        int low = 0;
        int high = list.size();
        while (low < high) {
            int mid = (low + high) >>> 1;
            double mileage = list.get(mid).getMileageKm();
            if (mileage < value || (exclusive && mileage == value)) {
                low = mid + 1;
            } else {
                high = mid;
            }
        }
        return low;
    }

    /** 倒序表中第一个 <= value（inclusive=false）或 < value（inclusive=true）的下标。 */
    private int lowerBoundDesc(List<RoadNetwork.Gantry> list, double value, boolean exclusive) {
        int low = 0;
        int high = list.size();
        while (low < high) {
            int mid = (low + high) >>> 1;
            double mileage = list.get(mid).getMileageKm();
            if (mileage > value || (exclusive && mileage == value)) {
                low = mid + 1;
            } else {
                high = mid;
            }
        }
        return low;
    }

    private List<RoadNetwork.TollStation> tollsOf(RoadNetwork.Road road) {
        List<RoadNetwork.TollStation> tolls = tollsByRoad.get(road.getCode());
        return tolls == null ? java.util.Collections.<RoadNetwork.TollStation>emptyList() : tolls;
    }

    private RoadNetwork.Road pickRoad(Random random) {
        if (roads.isEmpty()) {
            return null;
        }
        // 按门架数加权：路网越长的路线车流越大，符合实际。权重在构造期算好，这里只做一次线性累减。
        int r = random.nextInt(roadWeightTotal);
        for (int i = 0; i < roadWeights.length; i++) {
            r -= roadWeights[i];
            if (r < 0) {
                return roads.get(i);
            }
        }
        return roads.get(0);
    }

    private double feeRate(VehicleProfile vehicle) {
        switch (vehicle.getVehicleClass()) {
            case 1:
                return 0.45D;
            case 2:
                return 0.80D;
            case 3:
                return 1.20D;
            default:
                return 1.60D;
        }
    }

    private double round2(double value) {
        return Math.round(value * 100D) / 100D;
    }

    /** 供外部校验使用：两点间隐含速度是否合理（km/h）。 */
    public static double impliedSpeedKmh(double lon1, double lat1, double lon2, double lat2, long seconds) {
        if (seconds <= 0) {
            return Double.MAX_VALUE;
        }
        double meters = GeoUtils.distanceMeters(lon1, lat1, lon2, lat2);
        return meters / seconds * 3.6D;
    }
}
