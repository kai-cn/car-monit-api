package com.ruoyi.simulator.generator;

import com.alibaba.fastjson2.JSON;
import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.simulator.network.HighwayNetwork;
import com.ruoyi.simulator.network.HighwayNode;
import com.ruoyi.simulator.network.NodeType;

import java.time.Instant;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Random;
import java.util.Set;

/**
 * 真实感流水生成器。
 *
 * <p>算法：</p>
 * <ol>
 *   <li>从收费站集合中选择入口/出口，Dijkstra 规划最短路径；</li>
 *   <li>路径上每个门架产生 FeeRecord + GantryCapture 两条流水；</li>
 *   <li>时间按 边距离 / 车速 累加，城市互通增加 1~3 分钟通行耗时；</li>
 *   <li>车牌、车型、颜色、轴数、重量、速度均随机但保持行程内一致；</li>
 *   <li>所有事件时间落在过去，避免 Flink 未来时间校验拦截。</li>
 * </ol>
 */
public class TrafficEventGenerator {

    private static final ZoneId SHANGHAI = ZoneId.of("Asia/Shanghai");
    private static final DateTimeFormatter SQL_TIME = DateTimeFormatter
            .ofPattern("yyyy-MM-dd HH:mm:ss").withZone(SHANGHAI);
    private static final DateTimeFormatter ISO_TIME = DateTimeFormatter
            .ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSSXXX").withZone(SHANGHAI);
    private static final String[] PROVINCES = {"赣", "赣", "赣", "湘", "闽", "粤", "浙", "皖"};
    private static final char[] LETTERS = "ABCDEFGHJKLMNPQRSTUVWXYZ".toCharArray();

    private final HighwayNetwork network;
    private final Random random;
    private final String format;
    private final long plateSeq;

    public TrafficEventGenerator(HighwayNetwork network, long seed, String format) {
        this.network = network;
        this.random = new Random(seed);
        this.format = format == null ? "legacy" : format.toLowerCase(Locale.ROOT);
        this.plateSeq = Math.abs(seed) % 10000L;
    }

    public List<SimulatedJourney> generate(int count, long baseTimeMillis) {
        List<SimulatedJourney> journeys = new ArrayList<>();
        List<HighwayNode> stations = network.stations();
        Set<String> usedPlates = new HashSet<>();
        for (int i = 0; i < count; i++) {
            HighwayNetwork.Route route = null;
            HighwayNode entry = null;
            HighwayNode exit = null;
            for (int attempt = 0; attempt < 300; attempt++) {
                entry = stations.get(random.nextInt(stations.size()));
                exit = stations.get(random.nextInt(stations.size()));
                if (entry.getCode().equals(exit.getCode())) {
                    continue;
                }
                route = network.shortestPath(entry.getId(), exit.getId());
                if (route == null) {
                    continue;
                }
                int gantryCount = route.gantries().size();
                if (route.getTotalKm() >= 60 && route.getTotalKm() <= 320
                        && gantryCount >= 2 && gantryCount <= 12) {
                    break;
                }
                route = null;
            }
            if (route == null) {
                throw new IllegalStateException("无法为第 " + i + " 个行程规划合理路线");
            }

            String plate = uniquePlate(usedPlates);
            VehicleProfile vehicle = vehicle(plate);
            long start = baseTimeMillis - (long) random.nextInt(7200) * 1000L;
            double speed = (80.0 + random.nextInt(31)) * vehicle.getSpeedFactor();
            SimulatedJourney journey = buildJourney(route, entry, exit, vehicle, start, speed);
            journeys.add(journey);
        }
        return journeys;
    }

    private SimulatedJourney buildJourney(HighwayNetwork.Route route, HighwayNode entry,
                                          HighwayNode exit, VehicleProfile vehicle,
                                          long start, double speed) {
        SimulatedJourney journey = new SimulatedJourney(vehicle.getPlate(), entry, exit,
                start, start, route.getTotalKm());
        for (HighwayNode node : route.gantries()) {
            journey.getGantries().add(node);
        }

        long now = start;
        double cumulative = 0.0;
        journey.getEvents().add(enterEvent(vehicle, entry, now));
        journey.getEventCumulativeKm().add(cumulative);
        List<HighwayNode> nodes = route.getNodes();
        for (int i = 0; i + 1 < nodes.size(); i++) {
            HighwayNode target = nodes.get(i + 1);
            double km = route.getEdges().get(i).getDistanceKm();
            cumulative += km;
            now += Math.max(30_000L, (long) (km / speed * 3600_000L));
            if (target.getType() == NodeType.CITY) {
                now += 60_000L + random.nextInt(120_000);
            } else if (target.getType() == NodeType.GANTRY) {
                journey.getEvents().add(feeEvent(vehicle, target, now));
                journey.getEventCumulativeKm().add(cumulative);
                now += 2_000L;
                journey.getEvents().add(gantryEvent(vehicle, target, now));
                journey.getEventCumulativeKm().add(cumulative);
            } else if (target.getType() == NodeType.TOLL) {
                journey.getEvents().add(exitEvent(vehicle, target, now, entry));
                journey.getEventCumulativeKm().add(cumulative);
            }
        }
        // 用最后一条事件时间作为结束时间
        long end = journey.getEvents().isEmpty() ? start
                : journey.getEvents().get(journey.getEvents().size() - 1).getCaptureTime();
        SimulatedJourney finalJourney = new SimulatedJourney(vehicle.getPlate(), entry, exit,
                start, end, route.getTotalKm());
        finalJourney.getGantries().addAll(journey.getGantries());
        finalJourney.getEvents().addAll(journey.getEvents());
        finalJourney.getEventCumulativeKm().addAll(journey.getEventCumulativeKm());
        return finalJourney;
    }

    private SimulatedEvent enterEvent(VehicleProfile vehicle, HighwayNode station, long time) {
        JSONObject data = new JSONObject();
        String id = "E-" + vehicle.getPlate() + "-" + station.getCode();
        data.put("bigId", id);
        data.put("entime", SQL_TIME.format(Instant.ofEpochMilli(time)));
        data.put("vehicleid", vehicle.getPlate());
        data.put("entollstationid", station.getCode());
        data.put("entollstationname", station.getName());
        data.put("entolllaneid", station.getCode() + "-01");
        data.put("enaxlecount", vehicle.getAxleCount());
        data.put("enweight", vehicle.getWeight());
        data.put("vehicleclass", String.valueOf(vehicle.getVehicleClass()));
        data.put("vehicletype", String.valueOf(vehicle.getVehicleType()));
        data.put("mediatype", "ETC");
        data.put("platecolor", vehicle.getPlateColor());
        data.put("platecolorcode", vehicle.getPlateColorCode());
        data.put("lon", format(station.getLon()));
        data.put("lat", format(station.getLat()));
        data.put("orgcode", station.getOrgCode());
        return event("FeeStationEnter", time, station, build(data, station, "FeeStationEnter", id), true);
    }

    private SimulatedEvent feeEvent(VehicleProfile vehicle, HighwayNode gantry, long time) {
        JSONObject data = new JSONObject();
        String id = "F-" + vehicle.getPlate() + "-" + gantry.getCode();
        data.put("big_id", id);
        data.put("vehicleplate", vehicle.getPlate());
        data.put("transtime", SQL_TIME.format(Instant.ofEpochMilli(time)));
        data.put("gantryid", gantry.getCode());
        data.put("gantryhex", "HEX" + gantry.getCode());
        data.put("gantrytype", "1");
        data.put("fee", String.format(Locale.ROOT, "%.2f", 8.0 + random.nextDouble() * 30));
        data.put("feemileage", String.format(Locale.ROOT, "%.1f", 10 + random.nextDouble() * 60));
        data.put("axlecount", vehicle.getAxleCount());
        data.put("vehicleclass", String.valueOf(vehicle.getVehicleClass()));
        data.put("platecolor", vehicle.getPlateColor());
        data.put("platecolorcode", vehicle.getPlateColorCode());
        data.put("lon", format(gantry.getLon()));
        data.put("lat", format(gantry.getLat()));
        data.put("sectioncode", gantry.getSectionCode());
        data.put("orgcode", gantry.getOrgCode());
        return event("FeeRecord", time, gantry, build(data, gantry, "FeeRecord", id), false);
    }

    private SimulatedEvent gantryEvent(VehicleProfile vehicle, HighwayNode gantry, long time) {
        JSONObject data = new JSONObject();
        String id = "G-" + vehicle.getPlate() + "-" + gantry.getCode();
        data.put("big_id", id);
        data.put("platenumber", vehicle.getPlate());
        data.put("snapshottime", SQL_TIME.format(Instant.ofEpochMilli(time)));
        data.put("deviceip", gantry.getDeviceIp());
        data.put("gantrycode", gantry.getCode());
        data.put("gantryname", gantry.getName());
        data.put("laneid", 1 + random.nextInt(4));
        data.put("direction", 0);
        data.put("platecolor", vehicle.getPlateColor());
        data.put("platecolorcode", vehicle.getPlateColorCode());
        data.put("cartypecode", vehicle.getVehicleType());
        data.put("lon", format(gantry.getLon()));
        data.put("lat", format(gantry.getLat()));
        data.put("pileno", gantry.getPileNo());
        data.put("sectioncode", gantry.getSectionCode());
        data.put("orgcode", gantry.getOrgCode());
        return event("GantryCapture", time, gantry, build(data, gantry, "GantryCapture", id), true);
    }

    private SimulatedEvent exitEvent(VehicleProfile vehicle, HighwayNode station, long time,
                                     HighwayNode entry) {
        JSONObject data = new JSONObject();
        String id = "X-" + vehicle.getPlate() + "-" + station.getCode();
        data.put("bigId", id);
        data.put("extime", SQL_TIME.format(Instant.ofEpochMilli(time)));
        data.put("exvehicleid", vehicle.getPlate());
        data.put("extollstationid", station.getCode());
        data.put("extollstationname", station.getName());
        data.put("extolllaneid", station.getCode() + "-02");
        data.put("exweight", vehicle.getWeight() + random.nextInt(400));
        data.put("exvehicleclass", vehicle.getVehicleClass());
        data.put("exvehicletype", vehicle.getVehicleType());
        data.put("enaxlecount", vehicle.getAxleCount());
        data.put("enweight", vehicle.getWeight());
        data.put("entollstationid", entry.getCode());
        data.put("fee", String.format(Locale.ROOT, "%.2f", 30 + random.nextDouble() * 120));
        data.put("mediatype", "ETC");
        data.put("platecolor", vehicle.getPlateColor());
        data.put("platecolorcode", vehicle.getPlateColorCode());
        data.put("lon", format(station.getLon()));
        data.put("lat", format(station.getLat()));
        data.put("orgcode", station.getOrgCode());
        return event("FeeStationExit", time, station, build(data, station, "FeeStationExit", id), true);
    }

    private String build(JSONObject data, HighwayNode node, String stateType, String pointUuid) {
        if ("standard".equals(format)) {
            JSONObject root = new JSONObject();
            root.put("schemaVersion", 1);
            root.put("eventId", "IOTDA_SIM:" + stateType + ":" + pointUuid);
            root.put("pointUuid", pointUuid);
            root.put("stateType", stateType);
            root.put("sourceSystem", "HUAWEI_IOTDA_SIM");
            root.put("sourceTable", sourceTable(stateType));
            root.put("sourceKey", pointUuid);
            root.put("plateRaw", data.getString("platenumber") != null
                    ? data.getString("platenumber") : data.getString("vehicleid") != null
                    ? data.getString("vehicleid") : data.getString("vehicleplate") != null
                    ? data.getString("vehicleplate") : data.getString("exvehicleid"));
            String time = data.getString("snapshottime") != null ? data.getString("snapshottime")
                    : data.getString("transtime") != null ? data.getString("transtime")
                    : data.getString("entime") != null ? data.getString("entime")
                    : data.getString("extime");
            long millis = java.time.LocalDateTime
                    .parse(time, DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss"))
                    .atZone(SHANGHAI).toInstant().toEpochMilli();
            root.put("captureTime", ISO_TIME.format(Instant.ofEpochMilli(millis)));
            root.put("locationCode", "FeeStationEnter".equals(stateType)
                    || "FeeStationExit".equals(stateType)
                    ? "station:" + node.getCode()
                    : "FeeRecord".equals(stateType)
                    ? "gantry:" + node.getCode() : "gantryip:" + node.getDeviceIp());
            root.put("payload", data);
            return JSON.toJSONString(root);
        }
        JSONObject root = new JSONObject();
        root.put("operationType", "INSERT");
        root.put("data", data);
        return JSON.toJSONString(root);
    }

    private String sourceTable(String stateType) {
        switch (stateType) {
            case "GantryCapture":
                return "ods_rt_szdn_snapshot_flow_addcode";
            case "FeeRecord":
                return "ods_lwzxsfsj_fee_records_01";
            case "FeeStationEnter":
                return "ods_lwzxsfsj_fee_station_enter_01";
            case "FeeStationExit":
                return "ods_lwzxsfsj_fee_station_exit_01";
            default:
                return "device-raw-data";
        }
    }

    private SimulatedEvent event(String stateType, long time, HighwayNode node,
                                 String json, boolean capture) {
        return new SimulatedEvent(stateType, time, node.getCode(), node.getName(),
                node.getLon(), node.getLat(), json);
    }

    private VehicleProfile vehicle(String plate) {
        int colorIndex = random.nextInt(3);
        int[] colors = {0, 1, 6};
        String[] colorNames = {"蓝", "黄", "白"};
        int vehicleClass = random.nextInt(3);
        int[] types = {11, 12, 21};
        int axles = 2 + random.nextInt(vehicleClass == 2 ? 4 : 2);
        int weight = 1500 + random.nextInt(vehicleClass == 2 ? 20000 : 2500);
        double factor = 0.9 + random.nextDouble() * 0.2;
        return new VehicleProfile(plate, colors[colorIndex], colorNames[colorIndex],
                vehicleClass, types[vehicleClass], axles, weight, factor);
    }

    private String uniquePlate(Set<String> used) {
        for (int attempt = 0; attempt < 1000; attempt++) {
            String province = PROVINCES[random.nextInt(PROVINCES.length)];
            char letter = LETTERS[random.nextInt(LETTERS.length)];
            long seq = plateSeq + random.nextInt(90000) + 10000;
            String plate = province + letter + String.format("%05d", seq % 100000);
            if (used.add(plate)) {
                return plate;
            }
        }
        throw new IllegalStateException("车牌空间耗尽");
    }

    private String format(double value) {
        return String.format(Locale.ROOT, "%.6f", value);
    }
}
