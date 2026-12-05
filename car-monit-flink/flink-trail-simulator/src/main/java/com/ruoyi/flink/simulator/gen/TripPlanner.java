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

    public TripPlanner(RoadNetwork network) {
        this.network = network;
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

        for (RoadNetwork.Gantry gantry : gantries) {
            double segmentKm = Math.abs(gantry.getMileageKm() - cursorMileage);
            int speed = segmentSpeed(random, plan, gantry.getMileageKm(), minMileage, maxMileage);
            cursor = cursor.plusMillis((long) (segmentKm / speed * 3600_000D));
            cursorMileage = gantry.getMileageKm();

            if (serviceStop != null && !serviceStopVisited(plan)
                    && isPassed(cursorMileage, serviceStop.getMileageKm(), direction, entryToll.getMileageKm())) {
                int dwellMinutes = 8 + random.nextInt(18);
                TripPoint stop = TripPoint.service(serviceStop, cursor.plusSeconds(dwellMinutes * 60L / 2), serviceStop.getMileageKm());
                stop.setCaptured(random.nextDouble() < 0.75D);
                points.add(stop);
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
        points.sort(Comparator.comparing(TripPoint::getTime));
        return plan;
    }

    private boolean serviceStopVisited(TripPlan plan) {
        for (TripPoint point : plan.getPoints()) {
            if (point.getKind() == TripPoint.Kind.SERVICE) {
                return true;
            }
        }
        return false;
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
        List<RoadNetwork.ServiceArea> candidates = new ArrayList<RoadNetwork.ServiceArea>();
        for (RoadNetwork.ServiceArea service : network.getServices()) {
            if (!service.getRoadCode().equals(road.getCode())) {
                continue;
            }
            if (service.getMileageKm() > minMileage + 10 && service.getMileageKm() < maxMileage - 10) {
                candidates.add(service);
            }
        }
        if (candidates.isEmpty()) {
            return null;
        }
        return candidates.get(random.nextInt(candidates.size()));
    }

    private int segmentSpeed(Random random, TripPlan plan, double mileage, double minMileage, double maxMileage) {
        double base = plan.getVehicle().getPreferredSpeedKmh();
        // 出入口附近受匝道与收费广场影响降速
        double edge = Math.min(mileage - minMileage, maxMileage - mileage);
        double congestion = edge < 15D ? 0.72D : edge < 30D ? 0.9D : 1.0D;
        double jitter = 0.92D + random.nextDouble() * 0.16D;
        return (int) Math.max(40D, Math.min(125D, base * congestion * jitter));
    }

    private List<RoadNetwork.Gantry> gantriesBetween(RoadNetwork.Road road, int direction,
                                                     double minMileage, double maxMileage) {
        List<RoadNetwork.Gantry> list = new ArrayList<RoadNetwork.Gantry>();
        for (RoadNetwork.Gantry gantry : network.getGantries()) {
            if (!gantry.getRoadCode().equals(road.getCode()) || gantry.getDirection() != direction) {
                continue;
            }
            if (gantry.getMileageKm() > minMileage + 0.5D && gantry.getMileageKm() < maxMileage - 0.5D) {
                list.add(gantry);
            }
        }
        list.sort(Comparator.comparingDouble(RoadNetwork.Gantry::getMileageKm));
        if (direction == 1) {
            java.util.Collections.reverse(list);
        }
        return list;
    }

    private List<RoadNetwork.TollStation> tollsOf(RoadNetwork.Road road) {
        List<RoadNetwork.TollStation> tolls = new ArrayList<RoadNetwork.TollStation>();
        for (RoadNetwork.TollStation toll : network.getTolls()) {
            if (toll.getRoadCode().equals(road.getCode())) {
                tolls.add(toll);
            }
        }
        tolls.sort(Comparator.comparingDouble(RoadNetwork.TollStation::getMileageKm));
        return tolls;
    }

    private RoadNetwork.Road pickRoad(Random random) {
        if (network.getRoads().isEmpty()) {
            return null;
        }
        // 按门架数加权，路网越长的路线车流越大，符合实际
        int total = 0;
        List<Integer> weights = new ArrayList<Integer>();
        for (RoadNetwork.Road road : network.getRoads()) {
            int weight = Math.max(1, network.gantriesOf(road.getCode()).size());
            weights.add(weight);
            total += weight;
        }
        int r = random.nextInt(total);
        for (int i = 0; i < weights.size(); i++) {
            r -= weights.get(i);
            if (r < 0) {
                return network.getRoads().get(i);
            }
        }
        return network.getRoads().get(0);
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
