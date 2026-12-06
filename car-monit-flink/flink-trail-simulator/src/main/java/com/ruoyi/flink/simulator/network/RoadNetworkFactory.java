/*
 * @description 确定性路网生成器。模拟数据能否「在地图上画出合理轨迹」取决于路网是否真实：
 *              门架必须沿高速公路曲线等距分布、桩号随里程递增、上下行分离、收费站/服务区落在路边。
 *              本类用江西境内 5 条真实高速的走向锚点 + Catmull-Rom 样条重采样生成路网，
 *              同一 seed 永远得到同一张路网，保证模拟器与 Flink 字典、CI 断言三者一致。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.simulator.network;

import com.ruoyi.flink.common.geo.GeoUtils;
import com.ruoyi.flink.common.network.RoadNetwork;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Random;

/**
 * 路网工厂：构建江西省内 5 条高速公路的仿真路网。
 *
 * <p>锚点取自真实城市经纬度，仅用于生成形态合理的路线，不代表实际工程测量数据。</p>
 */
public final class RoadNetworkFactory {

    /** 门架平均间距（米）。真实高速门架间距约 6~12km。 */
    private static final double GANTRY_SPACING_M = 9000D;

    /** 重采样步长（米）。 */
    private static final double SAMPLE_STEP_M = 250D;

    private RoadNetworkFactory() {
    }

    /** 构建默认路网（固定 seed，保证可重复）。 */
    public static RoadNetwork build() {
        return build(20261202L);
    }

    public static RoadNetwork build(long seed) {
        Random random = new Random(seed);
        RoadNetwork network = new RoadNetwork();
        network.setVersion(1);
        network.setProvince("江西");

        List<RoadSpec> specs = Arrays.asList(
                spec("G35", "济广高速公路", "030000001", "景德镇管理中心", new String[][]{
                        {"117.1840", "29.2730", "景德镇"}, {"117.1280", "28.9630", "乐平"},
                        {"117.0690", "28.2600", "鹰潭"}, {"116.7550", "27.9180", "金溪"},
                        {"116.6390", "27.5700", "南城"}, {"116.5250", "27.2190", "南丰"},
                        {"116.3250", "26.8370", "广昌"}, {"116.0270", "25.8850", "瑞金"},
                        {"115.7860", "25.6000", "会昌"}, {"115.6460", "24.9550", "寻乌"}}),
                spec("G60", "沪昆高速公路", "030000002", "南昌西管理中心", new String[][]{
                        {"118.2450", "28.6820", "玉山"}, {"117.9430", "28.4550", "上饶"},
                        {"117.4490", "28.3780", "弋阳"}, {"117.0690", "28.2600", "鹰潭"},
                        {"116.6030", "28.2470", "东乡"}, {"116.3580", "27.9490", "抚州"},
                        {"116.2410", "28.3770", "进贤"}, {"115.8580", "28.6830", "南昌"},
                        {"115.3750", "28.4170", "高安"}, {"114.4170", "27.8040", "宜春"},
                        {"113.8550", "27.6220", "萍乡"}}),
                spec("G70", "福银高速公路", "030000003", "九江管理中心", new String[][]{
                        {"115.9920", "29.7120", "九江"}, {"115.7560", "29.3280", "德安"},
                        {"115.8320", "29.0120", "永修"}, {"115.8580", "28.6830", "南昌"},
                        {"116.3580", "27.9490", "抚州"}, {"116.6390", "27.5700", "南城"},
                        {"116.9140", "27.2830", "黎川"}}),
                spec("G45", "大广高速公路", "030000004", "吉安管理中心", new String[][]{
                        {"114.5460", "29.0260", "修水"}, {"114.3710", "28.5210", "铜鼓"},
                        {"114.7810", "28.3880", "宜丰"}, {"114.4170", "27.8040", "宜春"},
                        {"114.6190", "27.3920", "安福"}, {"114.9920", "27.1130", "吉安"},
                        {"114.9090", "26.7900", "泰和"}, {"114.5200", "26.3230", "遂川"},
                        {"114.9350", "25.8310", "赣州"}, {"114.9220", "25.3860", "信丰"},
                        {"114.7890", "24.9100", "龙南"}}),
                spec("S69", "樟吉高速公路", "030000005", "吉安管理中心", new String[][]{
                        {"115.5460", "28.0550", "樟树"}, {"115.3870", "27.7410", "新干"},
                        {"115.1350", "27.2130", "吉水"}, {"114.9920", "27.1130", "吉安"}})
        );

        for (RoadSpec spec : specs) {
            network.getRoads().add(spec.road);
            buildRoad(network, spec, random);
        }
        return network;
    }

    private static RoadSpec spec(String code, String name, String orgCode, String orgName, String[][] anchorRows) {
        RoadSpec spec = new RoadSpec();
        RoadNetwork.Road road = new RoadNetwork.Road();
        road.setCode(code);
        road.setName(name);
        List<double[]> anchors = new ArrayList<double[]>();
        List<String> cities = new ArrayList<String>();
        for (String[] row : anchorRows) {
            anchors.add(new double[]{Double.parseDouble(row[0]), Double.parseDouble(row[1])});
            cities.add(row[2]);
        }
        // 每两个锚点构成一个路段，路段名即「起点城市-终点城市」
        for (int i = 0; i < cities.size() - 1; i += 2) {
            RoadNetwork.Section section = new RoadNetwork.Section();
            section.setCode(String.format("200R%s%03d", code.replaceAll("\\D", ""), i / 2 + 1));
            section.setName(cities.get(i) + "-" + cities.get(Math.min(i + 1, cities.size() - 1)));
            section.setOrgCode(orgCode);
            section.setOrgName(orgName);
            road.getSections().add(section);
        }
        if (road.getSections().isEmpty()) {
            RoadNetwork.Section section = new RoadNetwork.Section();
            section.setCode(String.format("200R%s001", code.replaceAll("\\D", "")));
            section.setName(cities.get(0));
            section.setOrgCode(orgCode);
            section.setOrgName(orgName);
            road.getSections().add(section);
        }
        spec.road = road;
        spec.anchors = anchors;
        spec.cities = cities;
        spec.orgCode = orgCode;
        return spec;
    }

    private static void buildRoad(RoadNetwork network, RoadSpec spec, Random random) {
        RoadNetwork.Road road = spec.road;
        List<double[]> polyline = RoadGeometry.spline(spec.anchors, SAMPLE_STEP_M);
        double[] cumulative = RoadGeometry.cumulative(polyline);
        double totalMeters = cumulative[cumulative.length - 1];
        int sectionCount = road.getSections().size();

        int seq = 0;
        RoadNetwork.Gantry lastUp = null;
        RoadNetwork.Gantry lastDown = null;
        double nextGantryAt = 2000D;
        while (nextGantryAt < totalMeters - 1000D) {
            int idx = RoadGeometry.indexAt(cumulative, nextGantryAt);
            double[] point = polyline.get(idx);
            RoadNetwork.Section section = road.getSections().get(
                    Math.min(sectionCount - 1, (int) (nextGantryAt / totalMeters * sectionCount)));
            String city = nearestCity(polyline, cumulative, nextGantryAt, spec);
            String nextCity = nextCity(spec.cities, city);
            int km = (int) (nextGantryAt / 1000D);
            String name = city + "互通-" + nextCity + "枢纽门架K" + km;

            RoadNetwork.Gantry up = gantry(road, section, seq, nextGantryAt, point, 0, name);
            RoadNetwork.Gantry down = gantry(road, section, seq, nextGantryAt, point, 1,
                    nextCity + "互通-" + city + "枢纽门架K" + km);
            network.getGantries().add(up);
            network.getGantries().add(down);
            // 省界断面每方向只有一个。早先按「最后 7% 里程」批量标记，导致同一条路上
            // 十几个门架共用同一个省界名：字典里这些门架的名字全变成「赣浙省界（玉山）」，
            // 轨迹的 route_gantries 去重后只剩 1 项，按门架名查轨迹直接失效。
            lastUp = up;
            lastDown = down;
            seq++;
            nextGantryAt += GANTRY_SPACING_M + random.nextInt(2500);
        }

        // 只把「最靠近路网末端」的那一对门架作为省界断面
        if (lastUp != null) {
            lastUp.setBorder(true);
            lastUp.setBorderName(borderName(road.getCode()));
        }
        if (lastDown != null) {
            lastDown.setBorder(true);
            lastDown.setBorderName(borderName(road.getCode()));
        }

        for (int i = 0; i <= sectionCount; i++) {
            double ratio = sectionCount == 0 ? 0D : (double) i / sectionCount;
            double mileage = Math.max(500D, Math.min(totalMeters - 500D, ratio * totalMeters));
            int idx = RoadGeometry.indexAt(cumulative, mileage);
            double[] point = polyline.get(idx);
            String city = nearestCity(polyline, cumulative, mileage, spec);
            RoadNetwork.Section section = road.getSections().get(Math.min(sectionCount - 1, Math.max(0, i - 1)));
            RoadNetwork.TollStation toll = new RoadNetwork.TollStation();
            // 编码对齐现网布局：G + 4 位路线号 + 2 位省码(36) + 3 位机构 + 4 位序号
            // 例：G0035360070080。省码位置固定为 [5,7)，供 trailtype 省域判定使用。
            toll.setCode(String.format("G%04d36%03d%04d", roadNum(road), orgSeq(spec.orgCode), i + 1));
            toll.setName(city + (i == 0 ? "北" : i == sectionCount ? "南" : "") + "收费站");
            toll.setRoadCode(road.getCode());
            toll.setRoadName(road.getName());
            toll.setSectionCode(section.getCode());
            toll.setSectionName(section.getName());
            toll.setOrgCode(section.getOrgCode());
            toll.setOrgName(section.getOrgName());
            toll.setMileageKm(mileage / 1000D);
            toll.setPileNo(pileNo(mileage, 0));
            toll.setLon(round6(point[0]));
            toll.setLat(round6(point[1]));
            toll.setIp(ip(road.getCode(), 200 + i));
            toll.setSeq(i);
            network.getTolls().add(toll);
        }

        // 省界外虚拟收费站：用于生成「跨省行程」（入口或出口在省外）。
        // 位置放在路线末端之外 3km，编码省码取相邻省份，轨迹在省界处自然结束/开始。
        addExternalToll(network, road, spec, totalMeters);

        double serviceAt = 30000D;
        int serviceSeq = 0;
        while (serviceAt < totalMeters - 5000D) {
            int idx = RoadGeometry.indexAt(cumulative, serviceAt);
            double[] point = polyline.get(idx);
            String city = nearestCity(polyline, cumulative, serviceAt, spec);
            RoadNetwork.Section section = road.getSections().get(Math.min(sectionCount - 1,
                    (int) (serviceAt / totalMeters * sectionCount)));
            RoadNetwork.ServiceArea service = new RoadNetwork.ServiceArea();
            service.setCode(String.format("S%s%04d", road.getCode().replaceAll("\\D", ""), serviceSeq + 1));
            service.setName(city + (serviceSeq % 2 == 0 ? "服务区" : "停车区"));
            service.setRoadCode(road.getCode());
            service.setRoadName(road.getName());
            service.setOrgCode(section.getOrgCode());
            service.setOrgName(section.getOrgName());
            service.setMileageKm(serviceAt / 1000D);
            service.setPileNo(pileNo(serviceAt, serviceSeq % 2));
            service.setLon(round6(point[0]));
            service.setLat(round6(point[1]));
            service.setIp(ip(road.getCode(), 300 + serviceSeq));
            service.setSeq(serviceSeq);
            network.getServices().add(service);
            serviceAt += 45000D + random.nextInt(8000);
            serviceSeq++;
        }
    }

    private static void addExternalToll(RoadNetwork network, RoadNetwork.Road road,
                                        RoadSpec spec, double totalMeters) {
        String province;
        String name;
        switch (road.getCode()) {
            case "G35":
                province = "44";
                name = "广东平远站";
                break;
            case "G45":
                province = "44";
                name = "广东连平站";
                break;
            case "G60":
                province = "33";
                name = "浙江常山站";
                break;
            case "G70":
                province = "35";
                name = "福建光泽站";
                break;
            default:
                // 省内支线（S69）不构造省外站点
                return;
        }
        RoadNetwork.TollStation toll = new RoadNetwork.TollStation();
        toll.setCode(String.format("G%04d%s%03d%04d", roadNum(road), province, 900, 1));
        toll.setName(name);
        toll.setRoadCode(road.getCode());
        toll.setRoadName(road.getName());
        RoadNetwork.Section section = road.getSections().get(road.getSections().size() - 1);
        toll.setSectionCode(section.getCode());
        toll.setSectionName(section.getName());
        toll.setOrgCode(section.getOrgCode());
        toll.setOrgName(section.getOrgName());
        toll.setMileageKm(totalMeters / 1000D + 3D);
        toll.setPileNo(pileNo(totalMeters + 3000D, 0));
        double[] end = spec.anchors.get(spec.anchors.size() - 1);
        toll.setLon(round6(end[0] + 0.02D));
        toll.setLat(round6(end[1] + 0.02D));
        toll.setIp(ip(road.getCode(), 900));
        toll.setSeq(900);
        network.getTolls().add(toll);
    }

    private static RoadNetwork.Gantry gantry(RoadNetwork.Road road, RoadNetwork.Section section, int seq,
                                             double mileage, double[] point, int direction, String name) {
        RoadNetwork.Gantry gantry = new RoadNetwork.Gantry();
        // 编码对齐现网布局：G + 4 位路线号 + 2 位省码(36) + 3 位路段 + 4 位门架序号 + 方向 + 010
        // 例：G151736058000810010（与现网样本同构）
        gantry.setCode(String.format("G%04d36%03d%04d%d010",
                roadNum(road), sectionIndex(road, section), seq, direction));
        gantry.setName(name);
        gantry.setRoadCode(road.getCode());
        gantry.setRoadName(road.getName());
        gantry.setSectionCode(section.getCode());
        gantry.setSectionName(section.getName());
        gantry.setOrgCode(section.getOrgCode());
        gantry.setOrgName(section.getOrgName());
        gantry.setDirection(direction);
        gantry.setMileageKm(mileage / 1000D);
        gantry.setPileNo(pileNo(mileage, direction));
        gantry.setHexCode(String.format("%06X", Math.abs((road.getCode() + "#" + seq + "#" + direction).hashCode()) % 0xFFFFFF));
        gantry.setLon(round6(point[0] + (direction == 0 ? 0.0006 : -0.0006)));
        gantry.setLat(round6(point[1] + (direction == 0 ? 0.0004 : -0.0004)));
        gantry.setIp(ip(road.getCode(), seq * 2 + direction + 1));
        gantry.setSeq(seq);
        return gantry;
    }

    private static int sectionIndex(RoadNetwork.Road road, RoadNetwork.Section section) {
        int idx = road.getSections().indexOf(section);
        return idx < 0 ? 0 : idx + 1;
    }

    /** 路线号（去掉字母前缀），用于构造与现网同构的站点编码。 */
    private static int roadNum(RoadNetwork.Road road) {
        return Integer.parseInt(road.getCode().replaceAll("\\D", ""));
    }

    /** 机构号末 3 位，用于构造站点编码。 */
    private static int orgSeq(String orgCode) {
        String digits = orgCode == null ? "" : orgCode.replaceAll("\\D", "");
        if (digits.length() <= 3) {
            return 1;
        }
        return Integer.parseInt(digits.substring(digits.length() - 3));
    }

    private static String borderName(String roadCode) {
        if ("G35".equals(roadCode)) {
            return "赣粤省界（寻乌）";
        }
        if ("G45".equals(roadCode)) {
            return "赣粤省界（龙南）";
        }
        if ("G60".equals(roadCode)) {
            return "赣浙省界（玉山）";
        }
        return "赣闽省界（黎川）";
    }

    private static String pileNo(double mileageMeters, int direction) {
        int km = (int) (mileageMeters / 1000D);
        int meter = (int) (mileageMeters % 1000D);
        return String.format("%s%d+%03d", direction == 0 ? "YK" : "ZK", km, meter);
    }

    private static String ip(String roadCode, int seq) {
        int roadNum = Integer.parseInt(roadCode.replaceAll("\\D", ""));
        return String.format("36.%d.%d.%d", 100 + (roadNum % 40), (seq / 250) % 250, seq % 250);
    }

    private static double round6(double value) {
        return Math.round(value * 1000000D) / 1000000D;
    }

    private static String nearestCity(List<double[]> polyline, double[] cumulative, double mileage, RoadSpec spec) {
        int idx = RoadGeometry.indexAt(cumulative, mileage);
        double[] point = polyline.get(idx);
        int best = 0;
        double bestDistance = Double.MAX_VALUE;
        for (int i = 0; i < spec.anchors.size(); i++) {
            double d = GeoUtils.distanceMeters(point[0], point[1],
                    spec.anchors.get(i)[0], spec.anchors.get(i)[1]);
            if (d < bestDistance) {
                bestDistance = d;
                best = i;
            }
        }
        return spec.cities.get(Math.min(best, spec.cities.size() - 1));
    }

    private static String nextCity(List<String> cities, String current) {
        int idx = cities.indexOf(current);
        if (idx >= 0 && idx + 1 < cities.size()) {
            return cities.get(idx + 1);
        }
        return cities.get(Math.max(0, cities.size() - 1));
    }

    /** 单条路线的构建参数。 */
    private static final class RoadSpec {
        private RoadNetwork.Road road;
        private List<double[]> anchors;
        private List<String> cities;
        private String orgCode;
    }
}
