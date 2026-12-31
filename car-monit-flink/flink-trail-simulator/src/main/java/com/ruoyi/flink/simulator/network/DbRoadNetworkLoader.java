/*
 * @description 从业务库真实字典表加载路网，供模拟器生成「前端可直接展示」的流水与轨迹。
 *
 *              为什么需要它：模拟器原先只用 RoadNetworkFactory 的合成路网（合成门架/收费站/路段编码与 IP），
 *              而 car-monit-api 的轨迹解析依赖 zdata_location_dict / ods_szdn_gantry / ods_szdn_toll /
 *              ods_szdn_section 这些真实字典把 locationCode 翻译成站名、路段与桩号；car-monit-backend 画轨迹线
 *              又依赖 roadCode + pileNo 去匹配 geometry 表。合成编码在真实字典里查不到，最终 raodTrailList 为空，
 *              前端门架牌识流水、历史轨迹查询都画不出线。
 *
 *              本类按真实字典构造同构 RoadNetwork：编码、名称、IP、路段、桩号、经纬度全部取自库表，
 *              生成的流水/轨迹点能被 API 正常解析、被后端路线规划与 geometry 回退路径命中。
 * @author WorkBuddy AI
 * @date 2026-12-24
 * @usage 由 SimulatorCli 在 --network-source=db/auto 时调用；加载失败或数据不足时回退合成路网。
 */
package com.ruoyi.flink.simulator.network;

import com.ruoyi.flink.common.network.RoadNetwork;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * 真实字典路网加载器（只读查询，不修改任何字典表）。
 */
public final class DbRoadNetworkLoader {

    private static final Logger LOG = LoggerFactory.getLogger(DbRoadNetworkLoader.class);

    private DbRoadNetworkLoader() {
    }

    /** 位置字典里的一条 raw_code → standard_code 映射。 */
    private static final class LocationRow {
        String rawCode;
        String standardCode;
        String type;
        String name;
        String roadCode;
        String sectionCode;
        String pileNo;
        String ip;
    }

    /** 路段字典。 */
    private static final class SectionRow {
        String code;
        String name;
        String roadCode;
        String roadName;
        String orgCode;
        String orgName;
    }

    /**
     * 加载真实路网。
     *
     * @return 至少包含 1 条路线、2 个收费站、1 个门架的路网；否则返回 {@code null}（调用方回退合成路网）
     */
    public static RoadNetwork load(String jdbcUrl, String user, String password, String schema) throws Exception {
        if (jdbcUrl == null || jdbcUrl.trim().isEmpty()) {
            return null;
        }
        String safeSchema = (schema == null || schema.trim().isEmpty()) ? "jl_data01" : schema.trim();
        try {
            Class.forName("org.postgresql.Driver");
        } catch (ClassNotFoundException e) {
            throw new IllegalStateException("缺少 PostgreSQL 驱动", e);
        }
        try (Connection conn = DriverManager.getConnection(jdbcUrl, user, password)) {
            Map<String, LocationRow> locations = loadLocations(conn, safeSchema);
            Map<String, String> gantryIps = loadIps(conn, safeSchema, "ods_szdn_gantry_ip", "gantry_code");
            Map<String, String> tollIps = loadIps(conn, safeSchema, "ods_szdn_toll_station_ip", "toll_code");
            Map<String, SectionRow> sections = loadSections(conn, safeSchema);

            RoadNetwork network = new RoadNetwork();
            network.setVersion(1);
            network.setProvince("江西");

            Map<String, String> roadNames = new LinkedHashMap<String, String>();
            Map<String, String> orgNames = new HashMap<String, String>();
            for (SectionRow s : sections.values()) {
                if (s.roadCode != null && s.roadName != null) {
                    roadNames.put(s.roadCode, s.roadName);
                }
                if (s.orgCode != null && s.orgName != null) {
                    orgNames.put(s.orgCode, s.orgName);
                }
            }

            // 收费站先加载：门架要回填所属收费站名称
            Map<String, String> tollNames = new LinkedHashMap<String, String>();
            loadTolls(conn, safeSchema, network, tollIps, locations, sections, orgNames, roadNames, tollNames);
            loadGantries(conn, safeSchema, network, gantryIps, locations, sections, orgNames, roadNames, tollNames,
                    loadBorderLocationName(conn, safeSchema));
            loadServices(conn, safeSchema, network, locations, sections, orgNames, roadNames);

            buildRoads(network, sections, roadNames);

            if (network.getGantries().isEmpty() || network.getTolls().size() < 2) {
                LOG.warn("真实字典路网数据不足：门架 {}、收费站 {}、服务区 {}，回退合成路网",
                        network.getGantries().size(), network.getTolls().size(), network.getServices().size());
                return null;
            }
            LOG.info("真实字典路网加载完成：{} 条路线 / {} 门架 / {} 收费站 / {} 服务区 / {} 路段",
                    network.getRoads().size(), network.getGantries().size(), network.getTolls().size(),
                    network.getServices().size(), sections.size());
            return network;
        }
    }

    /**
     * 省界称重站点名：dim_location 里 {@code bwlocation:} 前缀的记录（实测只有
     * 「宜春管理中心金山省界」一条，legacy 称重 300/300 行的 location 都是它）。
     * 称重表的 location_id 靠这个名称回查 dim_location，用门架名会全部落空。
     */
    private static String loadBorderLocationName(Connection conn, String schema) {
        String sql = "SELECT name FROM " + schema + ".zdata_location_dict WHERE COALESCE(NULLIF(btrim(standard_code),''), raw_code) LIKE 'bwlocation:%' LIMIT 1";
        try (Statement st = conn.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            if (rs.next()) {
                return trim(rs.getString(1));
            }
        } catch (SQLException e) {
            LOG.warn("读取省界称重站点名失败: {}", e.getMessage());
        }
        return null;
    }

    private static Map<String, LocationRow> loadLocations(Connection conn, String schema) {
        Map<String, LocationRow> byStandard = new HashMap<String, LocationRow>();
        String sql = "SELECT raw_code, standard_code, type, name, roadcode, sectioncode, pile_no, longitude, latitude FROM "
                + schema + ".zdata_location_dict";
        try (Statement st = conn.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            while (rs.next()) {
                LocationRow row = new LocationRow();
                row.rawCode = trim(rs.getString(1));
                row.standardCode = trim(rs.getString(2));
                row.type = trim(rs.getString(3));
                row.name = trim(rs.getString(4));
                row.roadCode = trim(rs.getString(5));
                row.sectionCode = trim(rs.getString(6));
                row.pileNo = trim(rs.getString(7));
                String raw = row.rawCode == null ? "" : row.rawCode;
                int colon = raw.indexOf(':');
                if (colon >= 0 && colon + 1 < raw.length()) {
                    row.ip = raw.substring(colon + 1).trim();
                }
                if (row.standardCode != null && !byStandard.containsKey(row.standardCode)) {
                    byStandard.put(row.standardCode, row);
                }
            }
        } catch (SQLException e) {
            LOG.warn("读取 zdata_location_dict 失败，将仅依赖 IP 表: {}", e.getMessage());
        }
        return byStandard;
    }

    private static Map<String, String> loadIps(Connection conn, String schema, String table, String codeColumn) {
        Map<String, String> map = new HashMap<String, String>();
        String sql = "SELECT " + codeColumn + ", ip FROM " + schema + "." + table;
        try (Statement st = conn.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            while (rs.next()) {
                String code = trim(rs.getString(1));
                String ip = trim(rs.getString(2));
                if (code != null && ip != null && !map.containsKey(code)) {
                    map.put(code, ip);
                }
            }
        } catch (SQLException e) {
            LOG.warn("读取 {} 失败: {}", table, e.getMessage());
        }
        return map;
    }

    private static Map<String, SectionRow> loadSections(Connection conn, String schema) {
        Map<String, SectionRow> map = new LinkedHashMap<String, SectionRow>();
        String sql = "SELECT section_code, section_name, road_code, road_name, org_code, org_name FROM "
                + schema + ".ods_szdn_section";
        try (Statement st = conn.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            while (rs.next()) {
                SectionRow row = new SectionRow();
                row.code = trim(rs.getString(1));
                row.name = trim(rs.getString(2));
                row.roadCode = trim(rs.getString(3));
                row.roadName = trim(rs.getString(4));
                row.orgCode = trim(rs.getString(5));
                row.orgName = trim(rs.getString(6));
                if (row.code != null) {
                    map.put(row.code, row);
                }
            }
        } catch (SQLException e) {
            LOG.warn("读取 ods_szdn_section 失败: {}", e.getMessage());
        }
        return map;
    }

    private static void loadTolls(Connection conn, String schema, RoadNetwork network,
                                  Map<String, String> tollIps, Map<String, LocationRow> locations,
                                  Map<String, SectionRow> sections, Map<String, String> orgNames,
                                  Map<String, String> roadNames, Map<String, String> tollNames) {
        String sql = "SELECT toll_code, toll_name, road_code, section_code, org_code, org_name, hex_code,"
                + " pile_no, longitude, latitude FROM " + schema + ".ods_szdn_toll";
        int seq = 0;
        int skipped = 0;
        try (Statement st = conn.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            while (rs.next()) {
                String code = trim(rs.getString(1));
                String name = trim(rs.getString(2));
                String roadCode = trim(rs.getString(3));
                String sectionCode = trim(rs.getString(4));
                String orgCode = trim(rs.getString(5));
                String orgName = trim(rs.getString(6));
                String hexCode = trim(rs.getString(7));
                String pileNo = trim(rs.getString(8));
                Double lon = parseDouble(rs.getString(9));
                Double lat = parseDouble(rs.getString(10));
                Double mileage = parseMileageKm(pileNo, null);
                if (isBlank(code) || isBlank(roadCode) || lon == null || lat == null || mileage == null) {
                    skipped++;
                    continue;
                }
                LocationRow loc = locations.get(code);
                if (loc != null) {
                    if (isBlank(sectionCode)) {
                        sectionCode = loc.sectionCode;
                    }
                    if (isBlank(orgCode) && loc.rawCode != null && loc.rawCode.startsWith("org:")) {
                        orgCode = loc.rawCode.substring(4);
                    }
                }
                SectionRow sec = sectionCode == null ? null : sections.get(sectionCode);
                RoadNetwork.TollStation toll = new RoadNetwork.TollStation();
                toll.setCode(code);
                toll.setName(isBlank(name) ? code : name);
                toll.setRoadCode(roadCode);
                toll.setRoadName(roadNames.get(roadCode));
                toll.setSectionCode(sectionCode);
                if (sec != null) {
                    toll.setSectionName(sec.name);
                    if (isBlank(orgCode)) {
                        orgCode = sec.orgCode;
                    }
                    if (isBlank(orgName)) {
                        orgName = sec.orgName;
                    }
                }
                toll.setOrgCode(orgCode);
                toll.setOrgName(isBlank(orgName) ? orgNames.get(orgCode) : orgName);
                toll.setPileNo(pileNo);
                toll.setLon(lon);
                toll.setLat(lat);
                String ip = tollIps.get(code);
                if (isBlank(ip) && loc != null && loc.ip != null && loc.rawCode != null
                        && loc.rawCode.startsWith("stationip:")) {
                    ip = loc.ip;
                }
                toll.setIp(isBlank(ip) ? null : ip);
                toll.setMileageKm(mileage);
                toll.setSeq(seq++);
                network.getTolls().add(toll);
                tollNames.put(code, toll.getName());
            }
        } catch (SQLException e) {
            LOG.warn("读取 ods_szdn_toll 失败: {}", e.getMessage());
        }
        LOG.info("真实收费站字典加载 {} 条，跳过无效 {} 条", network.getTolls().size(), skipped);
    }

    private static void loadGantries(Connection conn, String schema, RoadNetwork network,
                                     Map<String, String> gantryIps, Map<String, LocationRow> locations,
                                     Map<String, SectionRow> sections, Map<String, String> orgNames,
                                     Map<String, String> roadNames, Map<String, String> tollNames,
                                     String borderLocationName) {
        String sql = "SELECT gantry_code, gantry_name, road_code, section_code, toll_code, org_code, hex_code,"
                + " direction, pile_no, lon, lat, gantry_type, boundary_gantry_type FROM "
                + schema + ".ods_szdn_gantry";
        int seq = 0;
        int skipped = 0;
        Map<String, Integer> perRoadSeq = new HashMap<String, Integer>();
        try (Statement st = conn.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            while (rs.next()) {
                String code = trim(rs.getString(1));
                String name = trim(rs.getString(2));
                String roadCode = trim(rs.getString(3));
                String sectionCode = trim(rs.getString(4));
                String tollCode = trim(rs.getString(5));
                String orgCode = trim(rs.getString(6));
                String hexCode = trim(rs.getString(7));
                String directionText = trim(rs.getString(8));
                String pileNo = trim(rs.getString(9));
                Double lon = parseDouble(rs.getString(10));
                Double lat = parseDouble(rs.getString(11));
                String gantryType = trim(rs.getString(12));
                String boundaryType = trim(rs.getString(13));
                Double mileage = parseMileageKm(pileNo, null);
                if (isBlank(code) || isBlank(roadCode) || lon == null || lat == null || mileage == null) {
                    skipped++;
                    continue;
                }
                LocationRow loc = locations.get(code);
                if (loc != null) {
                    if (isBlank(sectionCode)) {
                        sectionCode = loc.sectionCode;
                    }
                    if (isBlank(tollCode)) {
                        tollCode = loc.standardCode;
                    }
                }
                SectionRow sec = sectionCode == null ? null : sections.get(sectionCode);
                RoadNetwork.Gantry g = new RoadNetwork.Gantry();
                g.setCode(code);
                g.setName(isBlank(name) ? code : name);
                g.setRoadCode(roadCode);
                g.setRoadName(roadNames.get(roadCode));
                g.setSectionCode(sectionCode);
                if (sec != null) {
                    g.setSectionName(sec.name);
                    if (isBlank(orgCode)) {
                        orgCode = sec.orgCode;
                    }
                }
                g.setOrgCode(orgCode);
                g.setOrgName(orgNames.get(orgCode));
                g.setTollCode(tollCode);
                g.setTollName(tollCode == null ? null : tollNames.get(tollCode));
                g.setHexCode(hexCode);
                g.setDirection(parseDirection(directionText, pileNo));
                g.setPileNo(pileNo);
                g.setLon(lon);
                g.setLat(lat);
                String ip = gantryIps.get(code);
                if (isBlank(ip) && loc != null && loc.ip != null && loc.rawCode != null
                        && (loc.rawCode.startsWith("gantryip:") || loc.rawCode.startsWith("gantry:"))) {
                    ip = loc.ip;
                }
                g.setIp(isBlank(ip) ? null : ip);
                g.setMileageKm(mileage);
                Integer roadSeqValue = perRoadSeq.get(roadCode);
                int roadSeq = roadSeqValue == null ? 0 : roadSeqValue;
                g.setSeq(roadSeq);
                perRoadSeq.put(roadCode, roadSeq + 1);
                // 字典 sys_dict_data.boundary_gantry_type：0=边界入口门架，1=边界出口门架，
                // 空=普通门架。旧实现判 "2"（不存在于字典，实测字典 712 条只有 0/1），
                // 导致省界门架恒为 0 条、省界称重表全部字段落空。
                boolean border = "0".equals(boundaryType) || "1".equals(boundaryType);
                g.setBorder(border);
                if (border) {
                    g.setBorderName(borderLocationName != null ? borderLocationName : g.getName());
                }
                network.getGantries().add(g);
                seq++;
            }
        } catch (SQLException e) {
            LOG.warn("读取 ods_szdn_gantry 失败: {}", e.getMessage());
        }
        LOG.info("真实门架字典加载 {} 条，跳过无效 {} 条", network.getGantries().size(), skipped);
    }

    private static void loadServices(Connection conn, String schema, RoadNetwork network,
                                     Map<String, LocationRow> locations, Map<String, SectionRow> sections,
                                     Map<String, String> orgNames, Map<String, String> roadNames) {
        String sql = "SELECT service_code, service_name, road_code, section_code, section_name, org_code, org_name,"
                + " pile_no, longitude, latitude FROM " + schema + ".ods_szdn_service";
        int seq = 0;
        int skipped = 0;
        try (Statement st = conn.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            while (rs.next()) {
                String code = trim(rs.getString(1));
                String name = trim(rs.getString(2));
                String roadCode = trim(rs.getString(3));
                String sectionCode = trim(rs.getString(4));
                String sectionName = trim(rs.getString(5));
                String orgCode = trim(rs.getString(6));
                String orgName = trim(rs.getString(7));
                String pileNo = trim(rs.getString(8));
                Double lon = parseDouble(rs.getString(9));
                Double lat = parseDouble(rs.getString(10));
                Double mileage = parseMileageKm(pileNo, null);
                if (isBlank(code) || isBlank(roadCode) || lon == null || lat == null || mileage == null) {
                    skipped++;
                    continue;
                }
                LocationRow loc = locations.get(code);
                String ip = loc != null && loc.rawCode != null
                        && (loc.rawCode.startsWith("serviceip:") || loc.rawCode.startsWith("devip:"))
                        ? loc.ip : null;
                if (isBlank(ip)) {
                    // 没有位置字典 IP 的服务区无法被 API 的 devip:→serviceip: 字典解析，跳过以免生成不可解析点
                    skipped++;
                    continue;
                }
                RoadNetwork.ServiceArea s = new RoadNetwork.ServiceArea();
                s.setCode(code);
                s.setName(isBlank(name) ? code : name);
                s.setRoadCode(roadCode);
                s.setRoadName(roadNames.get(roadCode));
                s.setOrgCode(orgCode);
                s.setOrgName(isBlank(orgName) ? orgNames.get(orgCode) : orgName);
                s.setPileNo(pileNo);
                s.setLon(lon);
                s.setLat(lat);
                s.setIp(ip);
                s.setMileageKm(mileage);
                s.setSeq(seq++);
                network.getServices().add(s);
            }
        } catch (SQLException e) {
            LOG.warn("读取 ods_szdn_service 失败: {}", e.getMessage());
        }
        LOG.info("真实服务区字典加载 {} 条，跳过无效 {} 条", network.getServices().size(), skipped);
    }

    private static void buildRoads(RoadNetwork network, Map<String, SectionRow> sections,
                                   Map<String, String> roadNames) {
        Map<String, RoadNetwork.Road> roads = new LinkedHashMap<String, RoadNetwork.Road>();
        for (RoadNetwork.Gantry g : network.getGantries()) {
            road(roads, g.getRoadCode(), g.getRoadName());
        }
        for (RoadNetwork.TollStation t : network.getTolls()) {
            road(roads, t.getRoadCode(), t.getRoadName());
        }
        for (RoadNetwork.ServiceArea s : network.getServices()) {
            road(roads, s.getRoadCode(), s.getRoadName());
        }
        for (SectionRow sec : sections.values()) {
            if (!isBlank(sec.roadCode)) {
                road(roads, sec.roadCode, sec.roadName);
            }
        }
        for (RoadNetwork.Road r : roads.values()) {
            if (isBlank(r.getName())) {
                r.setName(roadNames.get(r.getCode()));
            }
        }
        // 把门架/收费站/服务区引用到的 sectionCode 也补进 Road.sections，保证事件与轨迹字段完整
        for (RoadNetwork.Gantry g : network.getGantries()) {
            addSection(roads.get(g.getRoadCode()), g.getSectionCode(), g.getSectionName(),
                    g.getOrgCode(), g.getOrgName());
        }
        for (RoadNetwork.TollStation t : network.getTolls()) {
            addSection(roads.get(t.getRoadCode()), t.getSectionCode(), t.getSectionName(),
                    t.getOrgCode(), t.getOrgName());
        }
        for (SectionRow sec : sections.values()) {
            if (!isBlank(sec.roadCode)) {
                RoadNetwork.Road r = roads.get(sec.roadCode);
                addSection(r, sec.code, sec.name, sec.orgCode, sec.orgName);
            }
        }
        network.setRoads(new ArrayList<RoadNetwork.Road>(roads.values()));
    }

    private static void road(Map<String, RoadNetwork.Road> roads, String code, String name) {
        if (isBlank(code) || roads.containsKey(code)) {
            return;
        }
        RoadNetwork.Road r = new RoadNetwork.Road();
        r.setCode(code);
        r.setName(name);
        roads.put(code, r);
    }

    private static void addSection(RoadNetwork.Road road, String code, String name, String orgCode, String orgName) {
        if (road == null || isBlank(code)) {
            return;
        }
        for (RoadNetwork.Section existing : road.getSections()) {
            if (code.equals(existing.getCode())) {
                return;
            }
        }
        RoadNetwork.Section s = new RoadNetwork.Section();
        s.setCode(code);
        s.setName(isBlank(name) ? code : name);
        s.setOrgCode(orgCode);
        s.setOrgName(orgName);
        road.getSections().add(s);
    }

    /**
     * 解析桩号/里程为公里数。兼容：
     * <ul>
     *   <li>真实门架 {@code ZK1396+010} / {@code YK458+524} / {@code K456+794}</li>
     *   <li>真实收费站/服务区数值字符串 {@code 456.773}</li>
     *   <li>合成路网 {@code YK105+952}</li>
     * </ul>
     */
    static Double parseMileageKm(String pileNo, String fallbackMileage) {
        if (!isBlank(pileNo)) {
            String s = pileNo.trim().toUpperCase(Locale.ROOT).replace(" ", "");
            int plus = s.indexOf('+');
            if (plus >= 0) {
                String kmPart = stripPilePrefix(s.substring(0, plus));
                String mPart = s.substring(plus + 1);
                Double km = parseDouble(kmPart);
                // 桩号小数位即公里小数：K456+794 -> 456.794；脏数据 K76+8339 / K3+71741 按小数点后移
                // （76.8339 / 3.71741），不能 meter/1000 变成 76+8.339 或 3+71.741 导致桩号突跳几十公里。
                if (km != null && mPart.matches("\\d{1,6}")) {
                    return Double.parseDouble(kmPart + "." + mPart);
                }
            } else {
                String num = stripPilePrefix(s);
                Double km = parseDouble(num);
                if (km != null) {
                    return km;
                }
            }
        }
        return parseDouble(fallbackMileage);
    }

    private static String stripPilePrefix(String text) {
        int i = 0;
        while (i < text.length() && Character.isLetter(text.charAt(i))) {
            i++;
        }
        return text.substring(i);
    }

    private static int parseDirection(String directionText, String pileNo) {
        if (!isBlank(directionText)) {
            String d = directionText.trim();
            if ("1".equals(d) || "下行".equals(d)) {
                return 1;
            }
            if ("0".equals(d) || "上行".equals(d)) {
                return 0;
            }
            try {
                return Integer.parseInt(d) == 0 ? 0 : 1;
            } catch (NumberFormatException ignored) {
                // 继续按桩号前缀兜底
            }
        }
        if (pileNo != null && pileNo.trim().toUpperCase(Locale.ROOT).startsWith("ZK")) {
            return 1;
        }
        return 0;
    }

    private static Double parseDouble(String text) {
        if (isBlank(text)) {
            return null;
        }
        try {
            double v = Double.parseDouble(text.trim());
            return Double.isNaN(v) || Double.isInfinite(v) ? null : v;
        } catch (NumberFormatException e) {
            return null;
        }
    }

    private static String trim(String text) {
        if (text == null) {
            return null;
        }
        String t = text.trim();
        return t.isEmpty() ? null : t;
    }

    private static boolean isBlank(String text) {
        return text == null || text.trim().isEmpty();
    }
}
