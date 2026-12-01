package com.ruoyi.simulator.network;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 默认高速路网工厂：在江西/湖南范围内构造 9 条真实走向走廊。
 * 走廊之间在互通城市复用同一收费站节点，保证整体连通。
 */
public final class NetworkFactory {

    private static final String ORG_CODE = "O001";
    private static final double GANTRY_INTERVAL_KM = 28.0;
    private static final double EARTH_RADIUS_KM = 6371.0088;

    private NetworkFactory() {
    }

    public static HighwayNetwork createDefault() {
        HighwayNetwork network = new HighwayNetwork();
        Map<String, City> cities = buildCities();
        Map<String, HighwayNode> cityNodes = new LinkedHashMap<>();
        int[] stationSeq = {0};
        int[] gantrySeq = {0};
        int[] ipSeq = {0};

        List<Corridor> corridors = buildCorridors();
        for (Corridor corridor : corridors) {
            cityNodes = createCorridor(network, corridor, cities, cityNodes,
                    stationSeq, gantrySeq, ipSeq);
        }
        return network;
    }

    private static Map<String, HighwayNode> createCorridor(HighwayNetwork network, Corridor corridor,
                                                           Map<String, City> cities,
                                                           Map<String, HighwayNode> cityNodes,
                                                           int[] stationSeq, int[] gantrySeq,
                                                           int[] ipSeq) {
        List<String> keys = corridor.cityKeys;
        City firstCity = cities.get(keys.get(0));
        HighwayNode prev = cityNodes.get(keys.get(0));
        if (prev == null) {
            prev = createStation(firstCity, corridor.code, corridor.code + "-S1", 0.0,
                    stationSeq, ipSeq);
            cityNodes.put(keys.get(0), prev);
            network.addNode(prev);
        }

        double cumulativeKm = 0.0;
        for (int i = 1; i < keys.size(); i++) {
            City toCity = cities.get(keys.get(i));
            double segmentKm = distanceKm(prev.getLon(), prev.getLat(), toCity.lon, toCity.lat);
            HighwayNode next = cityNodes.get(keys.get(i));
            if (next == null) {
                next = createStation(toCity, corridor.code, corridor.code + "-S" + (i + 1),
                        cumulativeKm + segmentKm, stationSeq, ipSeq);
                cityNodes.put(keys.get(i), next);
                network.addNode(next);
            }

            int gantryCount = Math.max(1, (int) Math.round(segmentKm / GANTRY_INTERVAL_KM));
            double stepKm = segmentKm / (gantryCount + 1);
            HighwayNode last = prev;
            for (int k = 1; k <= gantryCount; k++) {
                double ratio = (double) k / (gantryCount + 1);
                double lon = prev.getLon() + (toCity.lon - prev.getLon()) * ratio;
                double lat = prev.getLat() + (toCity.lat - prev.getLat()) * ratio;
                double pileKm = cumulativeKm + segmentKm * ratio;
                HighwayNode gantry = createGantry(corridor.code, corridor.code + "-S" + (i + 1),
                        lon, lat, pileKm, gantrySeq, ipSeq);
                network.addNode(gantry);
                network.addBidirectionalEdge(last.getId(), gantry.getId(), stepKm);
                last = gantry;
            }
            network.addBidirectionalEdge(last.getId(), next.getId(), stepKm);
            cumulativeKm += segmentKm;
            prev = next;
        }
        return cityNodes;
    }

    private static HighwayNode createStation(City city, String roadCode, String sectionCode,
                                             double pileKm, int[] stationSeq, int[] ipSeq) {
        int index = ++stationSeq[0];
        String code = String.format("T%03d", index);
        HighwayNode node = new HighwayNode();
        node.setId(code);
        node.setName(city.name + "收费站");
        node.setType(NodeType.STATION);
        node.setLon(city.lon);
        node.setLat(city.lat);
        node.setRoadCode(roadCode);
        node.setSectionCode(sectionCode);
        node.setOrgCode(ORG_CODE);
        node.setDeviceIp(ipFor(ipSeq[0]++));
        node.setPileNo(formatPileNo(pileKm));
        node.setStationCode(code);
        return node;
    }

    private static HighwayNode createGantry(String roadCode, String sectionCode, double lon, double lat,
                                            double pileKm, int[] gantrySeq, int[] ipSeq) {
        int index = ++gantrySeq[0];
        String code = String.format("G%03d", index);
        HighwayNode node = new HighwayNode();
        node.setId(code);
        node.setName(roadCode + "门架" + formatPileNo(pileKm));
        node.setType(NodeType.GANTRY);
        node.setLon(lon);
        node.setLat(lat);
        node.setRoadCode(roadCode);
        node.setSectionCode(sectionCode);
        node.setOrgCode(ORG_CODE);
        node.setDeviceIp(ipFor(ipSeq[0]++));
        node.setPileNo(formatPileNo(pileKm));
        node.setGantryCode(code);
        return node;
    }

    private static String ipFor(int index) {
        int second = 100 + (index / 250) % 50;
        int third = 100 + (index / 50) % 50;
        int fourth = index % 50 + 1;
        return "36." + second + "." + third + "." + fourth;
    }

    private static String formatPileNo(double km) {
        int totalMeters = (int) Math.round(km * 1000);
        int kilometer = totalMeters / 1000;
        int meter = totalMeters % 1000;
        return "K" + kilometer + "+" + String.format("%03d", meter);
    }

    /** Haversine 距离，单位 km。 */
    public static double distanceKm(double lon1, double lat1, double lon2, double lat2) {
        double radLat1 = Math.toRadians(lat1);
        double radLat2 = Math.toRadians(lat2);
        double deltaLat = Math.toRadians(lat2 - lat1);
        double deltaLon = Math.toRadians(lon2 - lon1);
        double a = Math.sin(deltaLat / 2) * Math.sin(deltaLat / 2)
                + Math.cos(radLat1) * Math.cos(radLat2)
                * Math.sin(deltaLon / 2) * Math.sin(deltaLon / 2);
        return 2 * EARTH_RADIUS_KM * Math.asin(Math.sqrt(a));
    }

    private static Map<String, City> buildCities() {
        Map<String, City> cities = new LinkedHashMap<>();
        put(cities, "pingxiang", "萍乡", 113.85, 27.62);
        put(cities, "yichun", "宜春", 114.42, 27.82);
        put(cities, "xinyu", "新余", 114.93, 27.82);
        put(cities, "zhangshu", "樟树", 115.55, 28.05);
        put(cities, "nanchang", "南昌", 115.89, 28.68);
        put(cities, "fuzhou", "抚州", 116.36, 27.95);
        put(cities, "yingtan", "鹰潭", 117.07, 28.26);
        put(cities, "shangrao", "上饶", 117.97, 28.45);
        put(cities, "yushan", "玉山", 118.24, 28.68);
        put(cities, "jiujiang", "九江", 115.99, 29.71);
        put(cities, "ruichang", "瑞昌", 115.68, 29.67);
        put(cities, "ganzhou", "赣州", 114.94, 25.83);
        put(cities, "suichuan", "遂川", 114.31, 26.32);
        put(cities, "jinggangshan", "井冈山", 114.17, 26.57);
        put(cities, "jian", "吉安", 114.99, 27.11);
        put(cities, "xiushui", "修水", 114.55, 29.03);
        put(cities, "jingdezhen", "景德镇", 117.18, 29.27);
        put(cities, "wannian", "万年", 117.06, 28.69);
        put(cities, "jinxi", "金溪", 116.76, 27.92);
        put(cities, "nancheng", "南城", 116.64, 27.57);
        put(cities, "guangchang", "广昌", 116.33, 26.84);
        put(cities, "ruijin", "瑞金", 116.03, 25.89);
        put(cities, "shicheng", "石城", 116.34, 26.33);
        put(cities, "ningdu", "宁都", 116.01, 26.47);
        put(cities, "xingguo", "兴国", 115.36, 26.34);
        put(cities, "taihe", "泰和", 114.91, 26.79);
        put(cities, "lianhua", "莲花", 113.96, 27.13);
        put(cities, "fengcheng", "丰城", 115.77, 28.16);
        put(cities, "xingan", "新干", 115.39, 27.75);
        put(cities, "yongfeng", "永丰", 115.44, 27.32);
        put(cities, "chongren", "崇仁", 116.06, 27.76);
        put(cities, "lean", "乐安", 115.83, 27.43);
        put(cities, "huichang", "会昌", 115.79, 25.60);
        put(cities, "yudu", "于都", 115.41, 25.95);
        put(cities, "nankang", "南康", 114.76, 25.66);
        put(cities, "chongyi", "崇义", 114.31, 25.69);
        put(cities, "rucheng", "汝城", 113.68, 25.55);
        put(cities, "wuyuan", "婺源", 117.86, 29.25);
        put(cities, "poyang", "鄱阳", 116.70, 29.00);
        return cities;
    }

    private static List<Corridor> buildCorridors() {
        List<Corridor> corridors = new ArrayList<>();
        corridors.add(new Corridor("G60", "pingxiang", "yichun", "xinyu", "zhangshu",
                "nanchang", "fuzhou", "yingtan", "shangrao", "yushan"));
        corridors.add(new Corridor("G70", "fuzhou", "nanchang", "jiujiang", "ruichang"));
        corridors.add(new Corridor("G45", "ganzhou", "suichuan", "jinggangshan", "jian",
                "yichun", "xiushui", "jiujiang"));
        corridors.add(new Corridor("G35", "jingdezhen", "wannian", "yingtan", "jinxi",
                "nancheng", "guangchang", "ruijin"));
        corridors.add(new Corridor("G72", "shicheng", "ningdu", "xingguo", "taihe",
                "jinggangshan", "lianhua", "pingxiang"));
        corridors.add(new Corridor("S81", "nanchang", "fengcheng", "zhangshu", "xingan",
                "yongfeng", "ningdu"));
        corridors.add(new Corridor("S46", "fuzhou", "chongren", "lean", "yongfeng", "jian"));
        corridors.add(new Corridor("G76", "ruijin", "huichang", "yudu", "ganzhou",
                "nankang", "chongyi", "rucheng"));
        corridors.add(new Corridor("G56", "wuyuan", "jingdezhen", "poyang",
                "jiujiang", "ruichang"));
        return corridors;
    }

    private static void put(Map<String, City> cities, String key, String name, double lon, double lat) {
        cities.put(key, new City(key, name, lon, lat));
    }

    private static final class City {
        private final String key;
        private final String name;
        private final double lon;
        private final double lat;

        private City(String key, String name, double lon, double lat) {
            this.key = key;
            this.name = name;
            this.lon = lon;
            this.lat = lat;
        }
    }

    private static final class Corridor {
        private final String code;
        private final List<String> cityKeys;

        private Corridor(String code, String... cityKeys) {
            this.code = code;
            this.cityKeys = new ArrayList<>();
            for (String key : cityKeys) {
                this.cityKeys.add(key);
            }
        }
    }
}
