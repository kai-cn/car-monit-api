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
     * 路网索引。真实 ODS 里同一 road_code 可能跨多个独立桩号体系的 section（各自从 K0 编号，
     * 地理上相隔上百公里）。按 roadCode 混排门架会产生「来回横跨百公里」的非物理路径；
     * 因此按 sectionCode（缺失时回退 roadCode）划分桩号链，入口/出口收费站、门架、服务区
     * 全部在同一桩号链内选取，并在建链时剔除前后均偏离 >25km 的孤立桩号录入离群点。
     */
    private static final class ChainUnit {
        final String key;
        final RoadNetwork.Road road;
        final List<RoadNetwork.TollStation> tolls = new ArrayList<>();
        final List<int[]> tollPairs = new ArrayList<>();
        int weight;

        ChainUnit(String key, RoadNetwork.Road road) {
            this.key = key;
            this.road = road;
        }
    }

    private static String chainKeyOf(String sectionCode, String roadCode) {
        return sectionCode != null && !sectionCode.trim().isEmpty() ? sectionCode.trim() : roadCode;
    }

    private final java.util.Map<String, List<RoadNetwork.Gantry>> gantriesByRoadDir =
            new java.util.HashMap<>();
    private final java.util.Map<String, List<RoadNetwork.ServiceArea>> servicesByChain =
            new java.util.HashMap<>();
    private final List<ChainUnit> chains = new ArrayList<>();
    private final long[] chainWeightPrefix;
    private final long chainWeightTotal;

    public TripPlanner(RoadNetwork network) {
        this.network = network;

        java.util.Map<String, ChainUnit> byKey = new java.util.LinkedHashMap<>();
        java.util.Map<String, List<RoadNetwork.Gantry>> ascByChainDir = new java.util.HashMap<>();

        for (RoadNetwork.Gantry gantry : network.getGantries()) {
            if (gantry.getRoadCode() == null || gantry.getMileageKm() < 0) {
                continue;
            }
            String key = chainKeyOf(gantry.getSectionCode(), gantry.getRoadCode());
            ChainUnit unit = byKey.computeIfAbsent(key, k -> new ChainUnit(k, network.road(gantry.getRoadCode()) != null
                    ? network.road(gantry.getRoadCode()) : fallbackRoad(gantry.getRoadCode(), gantry.getRoadName())));
            if (unit.road.getName() == null) {
                unit.road.setName(gantry.getRoadName());
            }
            String gk = key + "|" + gantry.getDirection();
            ascByChainDir.computeIfAbsent(gk, k -> new ArrayList<>()).add(gantry);
        }
        for (java.util.Map.Entry<String, List<RoadNetwork.Gantry>> e : ascByChainDir.entrySet()) {
            List<RoadNetwork.Gantry> list = e.getValue();
            list.sort(Comparator.comparingDouble(RoadNetwork.Gantry::getMileageKm));
            list = pruneOutlierGantries(list);
            String key = e.getKey().substring(0, e.getKey().lastIndexOf('|'));
            int dir = Integer.parseInt(e.getKey().substring(e.getKey().lastIndexOf('|') + 1));
            gantriesByRoadDir.put(key + "|" + dir, list);
            List<RoadNetwork.Gantry> reversed = new ArrayList<>(list);
            java.util.Collections.reverse(reversed);
            gantriesByRoadDir.put(key + "|" + dir + "r", reversed);
        }

        for (RoadNetwork.TollStation toll : network.getTolls()) {
            String key = chainKeyOf(toll.getSectionCode(), toll.getRoadCode());
            ChainUnit unit = byKey.computeIfAbsent(key, k -> new ChainUnit(k, network.road(toll.getRoadCode()) != null
                    ? network.road(toll.getRoadCode()) : fallbackRoad(toll.getRoadCode(), toll.getRoadName())));
            unit.tolls.add(toll);
        }
        for (ChainUnit unit : byKey.values()) {
            unit.tolls.sort(Comparator.comparingDouble(RoadNetwork.TollStation::getMileageKm));
            for (int i = 0; i < unit.tolls.size(); i++) {
                for (int j = i + 1; j < unit.tolls.size(); j++) {
                    double d = unit.tolls.get(j).getMileageKm() - unit.tolls.get(i).getMileageKm();
                    if (d >= 20D) {
                        unit.tollPairs.add(new int[]{i, j});
                    }
                }
            }
        }

        for (RoadNetwork.ServiceArea service : network.getServices()) {
            ChainUnit best = null;
            double bestKm = Double.MAX_VALUE;
            for (ChainUnit unit : byKey.values()) {
                for (RoadNetwork.TollStation t : unit.tolls) {
                    double d = GeoUtils.distanceMeters(service.getLon(), service.getLat(), t.getLon(), t.getLat()) / 1000D;
                    if (d < bestKm) {
                        bestKm = d;
                        best = unit;
                    }
                }
            }
            if (best != null && bestKm < 30D) {
                servicesByChain.computeIfAbsent(best.key, k -> new ArrayList<>()).add(service);
            }
        }
        for (List<RoadNetwork.ServiceArea> list : servicesByChain.values()) {
            list.sort(Comparator.comparingDouble(RoadNetwork.ServiceArea::getMileageKm));
        }

        long[] prefix = new long[byKey.size() + 1];
        int n = 0;
        for (ChainUnit unit : byKey.values()) {
            boolean g0 = !gantriesByRoadDir.getOrDefault(unit.key + "|0", java.util.Collections.<RoadNetwork.Gantry>emptyList()).isEmpty();
            boolean g1 = !gantriesByRoadDir.getOrDefault(unit.key + "|1", java.util.Collections.<RoadNetwork.Gantry>emptyList()).isEmpty();
            if (unit.tollPairs.isEmpty() || (!g0 && !g1)) {
                continue;
            }
            unit.weight = Math.max(1, unit.tolls.size() * (g0 && g1 ? 2 : 1));
            n++;
            prefix[n] = prefix[n - 1] + unit.weight;
            chains.add(unit);
        }
        // 过滤掉不可规划的路由单元后重算紧凑前缀和
        long[] compact = new long[chains.size() + 1];
        for (int i = 0; i < chains.size(); i++) {
            compact[i + 1] = compact[i] + chains.get(i).weight;
        }
        this.chainWeightPrefix = compact;
        this.chainWeightTotal = Math.max(1L, compact[compact.length - 1]);
    }

    private static RoadNetwork.Road fallbackRoad(String code, String name) {
        RoadNetwork.Road r = new RoadNetwork.Road();
        r.setCode(code);
        r.setName(name);
        return r;
    }

    /** 剔除桩号录入离群导致的地理毛刺：与前后相邻门架都相距 >25km 的单点视为孤立噪声。 */
    private static List<RoadNetwork.Gantry> pruneOutlierGantries(List<RoadNetwork.Gantry> sorted) {
        List<RoadNetwork.Gantry> out = new ArrayList<>(sorted.size());
        for (int i = 0; i < sorted.size(); i++) {
            RoadNetwork.Gantry cur = sorted.get(i);
            if (!out.isEmpty() && i + 1 < sorted.size()) {
                RoadNetwork.Gantry prev = out.get(out.size() - 1);
                RoadNetwork.Gantry next = sorted.get(i + 1);
                double dPrev = GeoUtils.distanceMeters(prev.getLon(), prev.getLat(), cur.getLon(), cur.getLat()) / 1000D;
                double dNext = GeoUtils.distanceMeters(cur.getLon(), cur.getLat(), next.getLon(), next.getLat()) / 1000D;
                double dSkip = GeoUtils.distanceMeters(prev.getLon(), prev.getLat(), next.getLon(), next.getLat()) / 1000D;
                if (dPrev > 25D && dNext > 25D && dSkip < Math.min(dPrev, dNext) * 0.6D) {
                    continue;
                }
            }
            out.add(cur);
        }
        return out;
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
        ChainUnit chain = pickChain(random);
        if (chain == null) {
            return null;
        }
        RoadNetwork.Road road = chain.road;
        int direction = random.nextInt(2);
        // 下行反向行程门架表要求链内该方向有门架
        if (gantriesByRoadDir.getOrDefault(chain.key + "|" + direction, java.util.Collections.<RoadNetwork.Gantry>emptyList()).isEmpty()) {
            direction = 1 - direction;
        }
        List<RoadNetwork.TollStation> tolls = chain.tolls;
        int[] pair = chain.tollPairs.get(random.nextInt(chain.tollPairs.size()));
        int entryIdx = direction == 0 ? pair[0] : pair[1];
        int exitIdx = direction == 0 ? pair[1] : pair[0];
        RoadNetwork.TollStation entryToll = tolls.get(entryIdx);
        RoadNetwork.TollStation exitToll = tolls.get(exitIdx);
        double distanceKm = Math.abs(exitToll.getMileageKm() - entryToll.getMileageKm());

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
        List<RoadNetwork.Gantry> gantries = gantriesBetween(chain.key, direction, minMileage, maxMileage);

        List<TripPoint> points = plan.getPoints();
        points.add(TripPoint.toll(entryToll, plan.getEntryTime(), true));

        Instant cursor = plan.getEntryTime();
        double cursorMileage = entryToll.getMileageKm();
        // 真实 ODS 字典里存在同桩号的不同门架（如 K704+778 两条并行匝道）甚至跨路段桩号回绕，
        // 用 pile_no 差算时间会让相邻门架只隔 1 秒而图上相距数公里（车速数万 km/h）。
        // 行程时间必须与「描点几何」自洽：按上一抓拍点与当前门架的真实大圆距离推进时间轴。
        double lastLon = entryToll.getLon();
        double lastLat = entryToll.getLat();
        RoadNetwork.ServiceArea serviceStop = pickServiceStop(random, chain.key, minMileage, maxMileage, distanceKm);
        boolean serviceVisited = false;

        for (RoadNetwork.Gantry gantry : gantries) {
            int speed = segmentSpeed(random, plan, gantry.getMileageKm(), minMileage, maxMileage);
            // 先经过服务区再到达当前门架：必须按「上一位置 → 服务区」行驶、停留、再按「服务区 → 当前门架」行驶推进时间轴，
            // 不能先把 cursor 推到门架时刻再插服务区（否则服务区→下一门架只剩半个停留时长，产生数百 km/h 超速段）。
            if (serviceStop != null && !serviceVisited
                    && isPassed(gantry.getMileageKm(), serviceStop.getMileageKm(), direction, entryToll.getMileageKm())) {
                double toServiceKm = GeoUtils.distanceMeters(lastLon, lastLat, serviceStop.getLon(), serviceStop.getLat()) / 1000D;
                if (toServiceKm < 0.05D) {
                    toServiceKm = Math.max(0.05D, Math.abs(serviceStop.getMileageKm() - cursorMileage));
                }
                cursor = cursor.plusMillis((long) (toServiceKm / speed * 3600_000D));
                int dwellMinutes = 8 + random.nextInt(18);
                TripPoint stop = TripPoint.service(serviceStop, cursor, serviceStop.getMileageKm());
                stop.setCaptured(random.nextDouble() < 0.75D);
                points.add(stop);
                serviceVisited = true;
                cursor = cursor.plusSeconds(dwellMinutes * 60L);
                cursorMileage = serviceStop.getMileageKm();
                lastLon = serviceStop.getLon();
                lastLat = serviceStop.getLat();
            }

            double segmentKm = Math.abs(gantry.getMileageKm() - cursorMileage);
            double travelKm = GeoUtils.distanceMeters(lastLon, lastLat, gantry.getLon(), gantry.getLat()) / 1000D;
            if (travelKm < 0.05D) {
                travelKm = Math.max(0.05D, segmentKm);
            }
            cursor = cursor.plusMillis((long) (travelKm / speed * 3600_000D));
            cursorMileage = gantry.getMileageKm();
            lastLon = gantry.getLon();
            lastLat = gantry.getLat();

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

        double exitDistance = GeoUtils.distanceMeters(lastLon, lastLat, exitToll.getLon(), exitToll.getLat()) / 1000D;
        if (exitDistance < 0.05D) {
            exitDistance = Math.max(0.05D, Math.abs(exitToll.getMileageKm() - cursorMileage));
        }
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

    private RoadNetwork.ServiceArea pickServiceStop(Random random, String chainKey,
                                                    double minMileage, double maxMileage, double distanceKm) {
        if (distanceKm < 60D || random.nextDouble() > 0.22D) {
            return null;
        }
        List<RoadNetwork.ServiceArea> services = servicesByChain.get(chainKey);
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
    private List<RoadNetwork.Gantry> gantriesBetween(String chainKey, int direction,
                                                     double minMileage, double maxMileage) {
        List<RoadNetwork.Gantry> sorted = gantriesByRoadDir.get(
                chainKey + "|" + direction + (direction == 1 ? "r" : ""));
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

    private ChainUnit pickChain(Random random) {
        if (chains.isEmpty()) {
            return null;
        }
        long r = (long) (random.nextDouble() * chainWeightTotal);
        int idx = java.util.Arrays.binarySearch(chainWeightPrefix, r);
        if (idx >= 0) {
            return chains.get(Math.min(idx, chains.size() - 1));
        }
        int ins = -idx - 1;
        return chains.get(Math.min(ins, chains.size() - 1));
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
