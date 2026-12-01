package com.ruoyi.simulator.generator;

import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.simulator.network.HighwayNetwork;
import com.ruoyi.simulator.network.HighwayNode;
import com.ruoyi.simulator.network.NodeType;

import java.time.Instant;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.Set;
import java.util.UUID;

/**
 * 交通事件生成器：随机起终点 -> Dijkstra 路径 -> 按里程/速度生成入口、门架、出口事件。
 */
public class TrafficEventGenerator {

    public static final String FORMAT_LEGACY = "legacy";
    public static final String FORMAT_STANDARD = "standard";

    public static final String STATE_ENTER = "FeeStationEnter";
    public static final String STATE_GANTRY_CAPTURE = "GantryCapture";
    public static final String STATE_FEE_RECORD = "FeeRecord";
    public static final String STATE_EXIT = "FeeStationExit";

    private static final ZoneId CST = ZoneId.of("Asia/Shanghai");
    private static final DateTimeFormatter LEGACY_TIME =
            DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss").withZone(CST);
    private static final DateTimeFormatter ISO_TIME =
            DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSSXXX").withZone(CST);

    private static final char[] PROVINCES = {'赣', '湘'};
    private static final char[] PLATE_LETTERS = {
            'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'J', 'K', 'L', 'M',
            'N', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z'
    };
    private static final char[] PLATE_CHARS = {
            '0', '1', '2', '3', '4', '5', '6', '7', '8', '9',
            'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'J', 'K', 'L', 'M',
            'N', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z'
    };

    private static final int[][] VEHICLE_TYPES = {
            {2, 1200, 2400},
            {2, 2400, 4000},
            {3, 8000, 16000},
            {4, 16000, 26000},
            {6, 26000, 45000}
    };
    private static final String[] VEHICLE_CLASS = {"1", "2", "3", "4", "6"};
    private static final String[] VEHICLE_NAMES = {"一型客车", "二型客车", "三型货车", "四型货车", "六型货车"};

    private final HighwayNetwork network;
    private final Random random;
    private final String format;
    private final Set<String> usedPlates = new HashSet<>();
    private long bigIdSequence = 100000000L;

    public TrafficEventGenerator(HighwayNetwork network, long seed, String format) {
        if (network == null) {
            throw new IllegalArgumentException("network 不能为空");
        }
        String normalized = format == null ? FORMAT_LEGACY : format.trim().toLowerCase();
        if (!FORMAT_LEGACY.equals(normalized) && !FORMAT_STANDARD.equals(normalized)) {
            throw new IllegalArgumentException("不支持的格式: " + format + "（仅支持 legacy/standard）");
        }
        this.network = network;
        this.random = new Random(seed);
        this.format = normalized;
    }

    public String getFormat() {
        return format;
    }

    public List<SimulatedJourney> generate(int journeyCount, long baseTime) {
        if (journeyCount < 0) {
            throw new IllegalArgumentException("journeyCount 不能为负");
        }
        List<HighwayNode> stations = network.getStations();
        if (stations.size() < 2) {
            throw new IllegalStateException("收费站节点不足，无法生成行程");
        }
        List<SimulatedJourney> journeys = new ArrayList<>(journeyCount);
        for (int i = 0; i < journeyCount; i++) {
            HighwayNetwork.Route route = null;
            for (int attempt = 0; attempt < 500; attempt++) {
                HighwayNode from = stations.get(random.nextInt(stations.size()));
                HighwayNode to = stations.get(random.nextInt(stations.size()));
                if (from.getId().equals(to.getId())) {
                    continue;
                }
                HighwayNetwork.Route candidate = network.route(from.getId(), to.getId());
                if (candidate != null && !candidate.gantries().isEmpty()) {
                    route = candidate;
                    break;
                }
            }
            if (route == null) {
                throw new IllegalStateException("无法为第 " + (i + 1) + " 个行程找到可达路径");
            }
            journeys.add(buildJourney(randomVehicleProfile(), route, baseTime));
        }
        return journeys;
    }

    private SimulatedJourney buildJourney(VehicleProfile profile, HighwayNetwork.Route route, long baseTime) {
        List<HighwayNode> nodes = route.getNodes();
        int size = nodes.size();
        double[] cumulativeKm = new double[size];
        for (int i = 1; i < size; i++) {
            cumulativeKm[i] = cumulativeKm[i - 1] + route.getEdges().get(i - 1).getKm();
        }
        double totalKm = cumulativeKm[size - 1];

        Map<String, Integer> indexByNode = new HashMap<>();
        for (int i = 0; i < size; i++) {
            indexByNode.put(nodes.get(i).getId(), i);
        }

        double[] stopMsBefore = new double[size];
        double stopAccumulator = 0.0;
        for (int i = 0; i < size; i++) {
            stopMsBefore[i] = stopAccumulator;
            if (i > 0 && i < size - 1 && nodes.get(i).getType() == NodeType.STATION) {
                stopAccumulator += (60 + random.nextInt(121)) * 1000.0;
            }
        }
        double totalStopMs = stopAccumulator;

        double speedKmPerHour = 60.0 + random.nextDouble() * 50.0;
        List<HighwayNode> gantries = route.gantries();
        double lastCaptureExtraMs = gantries.size() * 1000.0;
        double durationMs = travelMs(totalKm, speedKmPerHour) + totalStopMs + lastCaptureExtraMs;
        long endLagMs = random.nextInt(121) * 60_000L;
        long startTime = baseTime - Math.round(durationMs) - endLagMs;
        if (startTime < 0) {
            startTime = Math.max(0L, baseTime - Math.round(durationMs));
        }

        HighwayNode entry = nodes.get(0);
        HighwayNode exit = nodes.get(size - 1);
        double fee = Math.round(totalKm * 0.55 * (1 + profile.getAxleCount() * 0.12) * 100.0) / 100.0;

        List<SimulatedEvent> events = new ArrayList<>();
        List<Double> cumulativeList = new ArrayList<>();
        List<String> expectedCodes = new ArrayList<>();

        events.add(buildEvent(profile.getPlate(), STATE_ENTER, startTime,
                enterData(profile, entry, startTime), locationForStation(entry), expectedCodes, entry.getStationCode()));
        cumulativeList.add(0.0);

        for (HighwayNode gantry : gantries) {
            Integer index = indexByNode.get(gantry.getId());
            int nodeIndex = index == null ? 0 : index;
            long feeTime = startTime + Math.round(travelMs(cumulativeKm[nodeIndex], speedKmPerHour)
                    + stopMsBefore[nodeIndex]);
            long captureTime = feeTime + 1000L;

            events.add(buildEvent(profile.getPlate(), STATE_FEE_RECORD, feeTime,
                    feeData(profile, gantry, feeTime, fee), locationForGantry(gantry),
                    expectedCodes, gantry.getGantryCode()));
            cumulativeList.add(cumulativeKm[nodeIndex]);

            events.add(buildEvent(profile.getPlate(), STATE_GANTRY_CAPTURE, captureTime,
                    gantryCaptureData(profile, gantry, captureTime), locationForGantryIp(gantry),
                    expectedCodes, gantry.getGantryCode()));
            cumulativeList.add(cumulativeKm[nodeIndex]);
        }

        long exitTime = startTime + Math.round(travelMs(totalKm, speedKmPerHour) + totalStopMs + lastCaptureExtraMs);
        events.add(buildEvent(profile.getPlate(), STATE_EXIT, exitTime,
                exitData(profile, entry, exit, exitTime), locationForStation(exit),
                expectedCodes, exit.getStationCode()));
        cumulativeList.add(totalKm);

        return new SimulatedJourney(profile.getPlate(), startTime, exitTime, totalKm,
                events, cumulativeList, expectedCodes);
    }

    private double travelMs(double km, double speedKmPerHour) {
        return km / speedKmPerHour * 3600_000.0;
    }

    private SimulatedEvent buildEvent(String plate, String stateType, long captureTime,
                                      JSONObject data, String locationCode,
                                      List<String> expectedCodes, String expectedCode) {
        JSONObject root = new JSONObject();
        if (FORMAT_LEGACY.equals(format)) {
            root.put("operationType", "INSERT");
            root.put("data", data);
        } else {
            String uuid = UUID.randomUUID().toString();
            root.put("schemaVersion", 1);
            root.put("eventId", "SIM:" + stateType + ":" + UUID.randomUUID());
            root.put("pointUuid", uuid);
            root.put("stateType", stateType);
            root.put("sourceSystem", "SIMULATOR");
            root.put("sourceKey", UUID.randomUUID().toString());
            root.put("plateRaw", plate);
            root.put("captureTime", ISO_TIME.format(Instant.ofEpochMilli(captureTime)));
            root.put("locationCode", locationCode);
            root.put("payload", data);
        }
        expectedCodes.add(expectedCode);
        return new SimulatedEvent(plate, stateType, captureTime, root.toJSONString());
    }

    private JSONObject enterData(VehicleProfile profile, HighwayNode entry, long time) {
        JSONObject data = new JSONObject();
        data.put("bigId", nextBigId());
        data.put("entime", LEGACY_TIME.format(Instant.ofEpochMilli(time)));
        data.put("vehicleid", profile.getPlate());
        data.put("entollstationid", entry.getStationCode());
        data.put("entollstationname", entry.getName());
        data.put("enaxlecount", profile.getAxleCount());
        data.put("enweight", profile.getWeight());
        data.put("vehicleclass", profile.getVehicleClass());
        data.put("vehicletype", profile.getVehicleType());
        return data;
    }

    private JSONObject feeData(VehicleProfile profile, HighwayNode gantry, long time, double fee) {
        JSONObject data = new JSONObject();
        data.put("big_id", nextBigId());
        data.put("vehicleplate", profile.getPlate());
        data.put("transtime", LEGACY_TIME.format(Instant.ofEpochMilli(time)));
        data.put("gantryid", gantry.getGantryCode());
        data.put("fee", fee);
        return data;
    }

    private JSONObject gantryCaptureData(VehicleProfile profile, HighwayNode gantry, long time) {
        JSONObject data = new JSONObject();
        data.put("big_id", nextBigId());
        data.put("platenumber", profile.getPlate());
        data.put("snapshottime", LEGACY_TIME.format(Instant.ofEpochMilli(time)));
        data.put("deviceip", gantry.getDeviceIp());
        data.put("gantrycode", gantry.getGantryCode());
        return data;
    }

    private JSONObject exitData(VehicleProfile profile, HighwayNode entry, HighwayNode exit, long time) {
        JSONObject data = new JSONObject();
        data.put("bigId", nextBigId());
        data.put("extime", LEGACY_TIME.format(Instant.ofEpochMilli(time)));
        data.put("exvehicleid", profile.getPlate());
        data.put("extollstationid", exit.getStationCode());
        data.put("extollstationname", exit.getName());
        data.put("exweight", profile.getWeight());
        data.put("exvehicleclass", profile.getVehicleClass());
        data.put("exvehicletype", profile.getVehicleType());
        data.put("enaxlecount", profile.getAxleCount());
        data.put("enweight", profile.getWeight());
        data.put("entollstationid", entry.getStationCode());
        return data;
    }

    private String locationForStation(HighwayNode station) {
        return "station:" + station.getStationCode();
    }

    private String locationForGantry(HighwayNode gantry) {
        return "gantry:" + gantry.getGantryCode();
    }

    private String locationForGantryIp(HighwayNode gantry) {
        return "gantryip:" + gantry.getDeviceIp();
    }

    private long nextBigId() {
        bigIdSequence += 1 + random.nextInt(4);
        return bigIdSequence;
    }

    private VehicleProfile randomVehicleProfile() {
        int index = random.nextInt(VEHICLE_TYPES.length);
        int[] type = VEHICLE_TYPES[index];
        int axleCount = type[0];
        double weight = type[1] + random.nextDouble() * (type[2] - type[1]);
        return new VehicleProfile(randomPlate(), VEHICLE_NAMES[index], VEHICLE_CLASS[index],
                axleCount, Math.round(weight * 10.0) / 10.0);
    }

    private String randomPlate() {
        for (int attempt = 0; attempt < 10000; attempt++) {
            StringBuilder builder = new StringBuilder(7);
            builder.append(PROVINCES[random.nextInt(PROVINCES.length)]);
            builder.append(PLATE_LETTERS[random.nextInt(PLATE_LETTERS.length)]);
            for (int i = 0; i < 5; i++) {
                builder.append(PLATE_CHARS[random.nextInt(PLATE_CHARS.length)]);
            }
            String plate = builder.toString();
            if (usedPlates.add(plate)) {
                return plate;
            }
        }
        throw new IllegalStateException("无法生成唯一车牌");
    }
}
