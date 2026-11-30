package com.ruoyi.simulator.network;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 构建一条可在地图上还原的江西高速仿真路网。
 *
 * <p>做法：按真实城市大致坐标定义若干高速走廊，在城市之间按约 25~30km 插入门架，
 * 城市节点作为互通/收费站入口，多个走廊共享城市节点形成连通图。坐标采用线性插值，
 * 因此地图上的折线会沿真实高速走向展开，不会随机跳点。</p>
 */
public final class NetworkFactory {

    private NetworkFactory() {
    }

    public static HighwayNetwork createDefault() {
        HighwayNetwork network = new HighwayNetwork();
        Builder builder = new Builder(network);
        builder.corridor("G60", "沪昆高速", "萍乡", "宜春", "新余", "樟树", "丰城",
                "南昌南", "进贤", "东乡", "鹰潭", "弋阳", "上饶", "玉山");
        builder.corridor("G70", "福银高速", "九江", "德安", "永修", "南昌北", "南昌南",
                "抚州", "南城", "黎川");
        builder.corridor("G45", "大广高速", "修水", "铜鼓", "宜丰", "吉安", "泰和", "赣州", "龙南");
        builder.corridor("G35", "济广高速", "景德镇", "鹰潭", "南城", "广昌");
        builder.corridor("G72", "泉南高速", "吉安", "宁都", "石城");
        builder.corridor("S81", "铜宜高速", "宜丰", "新余");
        builder.corridor("S46", "抚吉高速", "抚州", "吉安");
        builder.corridor("G76", "厦蓉高速", "赣州", "瑞金", "石城");
        builder.corridor("G56", "杭瑞高速", "九江", "景德镇");
        builder.createStations();
        return network;
    }

    private static class Builder {
        private final HighwayNetwork network;
        private final Map<String, City> cities = new LinkedHashMap<>();
        private final Map<String, HighwayNode> cityNodes = new HashMap<>();
        private int gantrySeq = 0;
        private int tollSeq = 0;
        private int sectionSeq = 0;

        Builder(HighwayNetwork network) {
            this.network = network;
            initCities();
        }

        void corridor(String roadCode, String roadName, String... cityNames) {
            for (int i = 0; i + 1 < cityNames.length; i++) {
                City from = cities.get(cityNames[i]);
                City to = cities.get(cityNames[i + 1]);
                if (from == null || to == null) {
                    throw new IllegalArgumentException("未定义城市坐标: "
                            + cityNames[i] + "/" + cityNames[i + 1]);
                }
                HighwayNode fromNode = ensureCity(from);
                HighwayNode toNode = ensureCity(to);
                double distance = HighwayNetwork.haversine(fromNode, toNode);
                int gantries = Math.max(1, (int) Math.round(distance / 28.0));
                sectionSeq++;
                String sectionCode = "SEC-" + roadCode + "-" + String.format("%03d", sectionSeq);
                String sectionName = roadName + "-" + from.name + "至" + to.name + "段";
                HighwayNode previous = fromNode;
                double cumulative = 0.0;
                for (int g = 1; g <= gantries; g++) {
                    double t = (double) g / (gantries + 1);
                    double lon = from.lon + (to.lon - from.lon) * t;
                    double lat = from.lat + (to.lat - from.lat) * t;
                    // 给中间点一个很小的横向偏移，避免所有点严格共线
                    double curve = ((g % 2 == 0) ? 1 : -1) * 0.008 * Math.sin(t * Math.PI);
                    lon += curve;
                    lat += curve * 0.5;
                    cumulative += HighwayNetwork.haversine(previous, new HighwayNode(
                            "tmp" + g, NodeType.GANTRY, "tmp", "tmp", lon, lat,
                            "", "", "", "", "", "", "", "", ""));
                    gantrySeq++;
                    String code = "G" + roadCode.replaceAll("[^0-9]", "")
                            + String.format("%06d", gantrySeq);
                    HighwayNode gantry = new HighwayNode(
                            "GANTRY-" + code, NodeType.GANTRY, code,
                            from.name + "-" + to.name + "门架" + g,
                            lon, lat, roadCode, roadName, sectionCode, sectionName,
                            orgCode(from.name), orgName(from.name),
                            pileNo(cumulative), gantryIp(roadCode, gantrySeq), from.name);
                    network.addNode(gantry);
                    network.addEdge(previous.getId(), gantry.getId(),
                            HighwayNetwork.haversine(previous, gantry));
                    previous = gantry;
                }
                cumulative += HighwayNetwork.haversine(previous, toNode);
                network.addEdge(previous.getId(), toNode.getId(),
                        HighwayNetwork.haversine(previous, toNode));
            }
        }

        void createStations() {
            for (City city : cities.values()) {
                HighwayNode cityNode = cityNodes.get(city.name);
                if (cityNode == null) {
                    continue;
                }
                tollSeq++;
                String code = "T" + String.format("%04d", tollSeq);
                HighwayNode toll = new HighwayNode(
                        "TOLL-" + code, NodeType.TOLL, code, city.name + "收费站",
                        city.lon + 0.012, city.lat - 0.008,
                        "", "", "SEC-" + code, city.name + "收费站",
                        orgCode(city.name), orgName(city.name),
                        "K0+000", stationIp(tollSeq), city.name);
                network.addNode(toll);
                network.addEdge(cityNode.getId(), toll.getId(), 2.0);
            }
        }

        private HighwayNode ensureCity(City city) {
            HighwayNode existing = cityNodes.get(city.name);
            if (existing != null) {
                return existing;
            }
            String code = "C" + String.format("%03d", cities.size() + cityNodes.size());
            HighwayNode node = new HighwayNode(
                    "CITY-" + city.name, NodeType.CITY, code, city.name,
                    city.lon, city.lat, "", "", "", "",
                    orgCode(city.name), orgName(city.name), "K0+000", null, city.name);
            network.addNode(node);
            cityNodes.put(city.name, node);
            return node;
        }

        private void initCities() {
            put("萍乡", 113.854, 27.622);
            put("宜春", 114.416, 27.815);
            put("新余", 114.917, 27.817);
            put("樟树", 115.546, 28.055);
            put("丰城", 115.771, 28.160);
            put("南昌南", 115.920, 28.580);
            put("南昌北", 115.880, 28.780);
            put("进贤", 116.241, 28.377);
            put("东乡", 116.603, 28.247);
            put("鹰潭", 117.069, 28.260);
            put("弋阳", 117.449, 28.378);
            put("上饶", 117.943, 28.454);
            put("玉山", 118.245, 28.682);
            put("九江", 115.992, 29.712);
            put("德安", 115.756, 29.328);
            put("永修", 115.809, 29.012);
            put("抚州", 116.358, 27.949);
            put("南城", 116.639, 27.570);
            put("黎川", 116.914, 27.294);
            put("修水", 114.546, 29.026);
            put("铜鼓", 114.370, 28.521);
            put("宜丰", 114.781, 28.388);
            put("吉安", 114.992, 27.113);
            put("泰和", 114.909, 26.790);
            put("赣州", 114.935, 25.831);
            put("龙南", 114.789, 24.911);
            put("景德镇", 117.178, 29.269);
            put("广昌", 116.325, 26.837);
            put("宁都", 116.013, 26.472);
            put("石城", 116.342, 26.326);
            put("瑞金", 116.027, 25.886);
        }

        private void put(String name, double lon, double lat) {
            cities.put(name, new City(name, lon, lat));
        }

        private String gantryIp(String roadCode, int seq) {
            int b = 1 + Math.abs(roadCode.hashCode()) % 200;
            int c = 1 + (seq / 250) % 250;
            int d = 1 + seq % 250;
            return "36." + b + "." + c + "." + d;
        }

        private String stationIp(int seq) {
            int c = 1 + (seq / 250) % 250;
            int d = 1 + seq % 250;
            return "36.200." + c + "." + d;
        }

        private String pileNo(double km) {
            int whole = (int) Math.floor(km);
            int meters = (int) Math.round((km - whole) * 1000);
            return "K" + whole + "+" + String.format("%03d", meters);
        }

        private String orgCode(String city) {
            if (Arrays.asList("吉安", "泰和", "赣州", "龙南", "宁都", "石城", "瑞金", "广昌")
                    .contains(city)) {
                return "030000009";
            }
            if (Arrays.asList("宜春", "萍乡", "新余", "樟树", "丰城").contains(city)) {
                return "030000008";
            }
            if (Arrays.asList("上饶", "鹰潭", "弋阳", "东乡", "进贤", "玉山").contains(city)) {
                return "020110016";
            }
            return "030000011";
        }

        private String orgName(String city) {
            if (Arrays.asList("吉安", "泰和", "赣州", "龙南", "宁都", "石城", "瑞金", "广昌")
                    .contains(city)) {
                return "吉安管理中心";
            }
            if (Arrays.asList("宜春", "萍乡", "新余", "樟树", "丰城").contains(city)) {
                return "宜春管理中心";
            }
            if (Arrays.asList("上饶", "鹰潭", "弋阳", "东乡", "进贤", "玉山").contains(city)) {
                return "南昌南管理中心";
            }
            return "南昌东管理中心";
        }
    }

    private static class City {
        final String name;
        final double lon;
        final double lat;

        City(String name, double lon, double lat) {
            this.name = name;
            this.lon = lon;
            this.lat = lat;
        }
    }
}
