/*
 * @description 字典落库工具。把仿真路网写入 GaussDB 基础表（门架/收费站/服务区及其 IP 表），
 *              使 Flink 的「DB 优先」字典加载路径、car-monit-api 的名称模糊查询都能拿到真实维度数据。
 *              门架/收费站/路段主键使用保留整数段 20000–29999（对应 ODS 主键 smallint），
 *              service/gantry_ip/location_dict 使用 900000+（对应 integer），重复执行先删后插，保证幂等。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.simulator.bulk;

import com.ruoyi.flink.common.network.RoadNetwork;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.SQLException;

/**
 * 基础字典播种器。
 */
public class DictionarySeeder {

    /** 造数专用主键段：20,000–29,999。避开现网真实主键（门架 1,943 / 收费站 626 / 路段 91），
     *  同时不超过 smallint 上限 32,767（ODS 主键已整型化为 smallint）。 */
    private static final int SIM_ID_BASE = 20000;
    private static final int SIM_ID_MAX = 29999;


    private static final Logger LOG = LoggerFactory.getLogger(DictionarySeeder.class);

    private final String jdbcUrl;
    private final String user;
    private final String password;
    private final String schema;

    public DictionarySeeder(String jdbcUrl, String user, String password) {
        this(jdbcUrl, user, password, "jl_data01");
    }

    public DictionarySeeder(String jdbcUrl, String user, String password, String schema) {
        this.jdbcUrl = jdbcUrl;
        this.user = user;
        this.password = password;
        this.schema = schema;
    }

    /**
     * 写入字典。
     *
     * @return 写入的记录数
     */
    public int seed(RoadNetwork network) throws SQLException {
        try {
            Class.forName("org.postgresql.Driver");
        } catch (ClassNotFoundException e) {
            throw new IllegalStateException("缺少 PostgreSQL 驱动", e);
        }
        int count = 0;
        try (Connection conn = DriverManager.getConnection(jdbcUrl, user, password)) {
            // search_path 必须在 autocommit 下设置：若在事务内 SET，后续任何一条语句失败
            // （例如往列存表 DELETE）会让事务 abort，SET 随事务一起回滚，之后所有语句都报
            // "relation does not exist"——真实原因是事务已中止，错误信息完全误导。
            conn.setAutoCommit(true);
            try (java.sql.Statement st = conn.createStatement()) {
                st.execute("SET search_path TO " + schema);
            }
            conn.setAutoCommit(false);
            count += seedSections(conn, network);
            count += seedGantries(conn, network);
            count += seedGantryIps(conn, network);
            count += seedTolls(conn, network);
            count += seedTollIps(conn, network);
            count += seedServices(conn, network);
            count += seedLocationDict(conn, network);
            conn.commit();
        }
        return count;
    }

    /** 播种路段字典：轨迹点 sectionCode → roadCode 依赖 ods_szdn_section。 */
    private int seedSections(Connection conn, RoadNetwork network) throws SQLException {
        exec(conn, "DELETE FROM ods_szdn_section WHERE id BETWEEN " + SIM_ID_BASE + " AND " + SIM_ID_MAX);
        String sql = "INSERT INTO ods_szdn_section (id, road_code, road_name, section_code, section_name,"
                + " org_code, org_name) VALUES (?,?,?,?,?,?,?)";
        int count = 0;
        int id = SIM_ID_BASE;
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            for (RoadNetwork.Road road : network.getRoads()) {
                for (RoadNetwork.Section sec : road.getSections()) {
                    if (id > SIM_ID_MAX) {
                        throw new SQLException("路段造数超过主键段上限 " + SIM_ID_MAX + "，请缩小造数规模");
                    }
                    ps.setInt(1, id++);
                    ps.setString(2, road.getCode());
                    ps.setString(3, road.getName());
                    ps.setString(4, sec.getCode());
                    ps.setString(5, sec.getName());
                    ps.setString(6, sec.getOrgCode());
                    ps.setString(7, sec.getOrgName());
                    ps.addBatch();
                    count++;
                }
            }
            ps.executeBatch();
        }
        LOG.info("路段字典写入 {} 条", count);
        return count;
    }

    /**
     * 播种位置字典：API 的 changeData 用 raw_code（gantryip:/stationip:/serviceip:）翻译成
     * 标准编码、站名、路段、桩号与经纬度；缺这张表时轨迹点只有裸 IP，前端无法显示设备名称/路线。
     */
    private int seedLocationDict(Connection conn, RoadNetwork network) {
        int count = 0;
        java.sql.Savepoint savepoint = null;
        try {
            savepoint = conn.setSavepoint("seed_location_dict");
            exec(conn, "DELETE FROM zdata_location_dict WHERE id >= 900000");
            String sql = "INSERT INTO zdata_location_dict (id, type, name, raw_code, standard_code, roadcode,"
                    + " roadname, sectioncode, sectionname, tollcode, tollname, orgcode, orgname,"
                    + " latitude, longitude, pile_no) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)";
            try (PreparedStatement ps = conn.prepareStatement(sql)) {
                long id = 900000L;
                for (RoadNetwork.Gantry g : network.getGantries()) {
                    String raw = g.getIp() != null && !g.getIp().trim().isEmpty()
                            ? "gantryip:" + g.getIp().trim() : "gantry:" + g.getCode();
                    ps.setLong(1, id++);
                    ps.setString(2, "gantry");
                    ps.setString(3, g.getName());
                    ps.setString(4, raw);
                    ps.setString(5, g.getCode());
                    ps.setString(6, g.getRoadCode());
                    ps.setString(7, g.getRoadName());
                    ps.setString(8, g.getSectionCode());
                    ps.setString(9, g.getSectionName());
                    ps.setString(10, g.getTollCode());
                    ps.setString(11, g.getTollName());
                    ps.setString(12, g.getOrgCode());
                    ps.setString(13, g.getOrgName());
                    ps.setDouble(14, g.getLat());
                    ps.setDouble(15, g.getLon());
                    ps.setString(16, g.getPileNo());
                    ps.addBatch();
                    count++;
                }
                for (RoadNetwork.TollStation t : network.getTolls()) {
                    String raw = t.getIp() != null && !t.getIp().trim().isEmpty()
                            ? "stationip:" + t.getIp().trim() : "station:" + t.getCode();
                    ps.setLong(1, id++);
                    ps.setString(2, "toll");
                    ps.setString(3, t.getName());
                    ps.setString(4, raw);
                    ps.setString(5, t.getCode());
                    ps.setString(6, t.getRoadCode());
                    ps.setString(7, t.getRoadName());
                    ps.setString(8, t.getSectionCode());
                    ps.setString(9, t.getSectionName());
                    ps.setString(10, t.getCode());
                    ps.setString(11, t.getName());
                    ps.setString(12, t.getOrgCode());
                    ps.setString(13, t.getOrgName());
                    ps.setDouble(14, t.getLat());
                    ps.setDouble(15, t.getLon());
                    ps.setString(16, t.getPileNo());
                    ps.addBatch();
                    count++;
                }
                for (RoadNetwork.ServiceArea s : network.getServices()) {
                    String raw = s.getIp() != null && !s.getIp().trim().isEmpty()
                            ? "serviceip:" + s.getIp().trim() : "service:" + s.getCode();
                    ps.setLong(1, id++);
                    ps.setString(2, "service");
                    ps.setString(3, s.getName());
                    ps.setString(4, raw);
                    ps.setString(5, s.getCode());
                    ps.setString(6, s.getRoadCode());
                    ps.setString(7, s.getRoadName());
                    ps.setString(8, null);
                    ps.setString(9, null);
                    ps.setString(10, null);
                    ps.setString(11, null);
                    ps.setString(12, s.getOrgCode());
                    ps.setString(13, s.getOrgName());
                    ps.setDouble(14, s.getLat());
                    ps.setDouble(15, s.getLon());
                    ps.setString(16, s.getPileNo());
                    ps.addBatch();
                    count++;
                }
                ps.executeBatch();
            }
            LOG.info("位置字典写入 {} 条", count);
        } catch (SQLException e) {
            LOG.warn("位置字典播种失败（表不存在或列不兼容，已跳过）: {}", e.getMessage());
            try {
                if (savepoint != null) {
                    conn.rollback(savepoint);
                }
            } catch (SQLException ignored) {
                // ignore
            }
            return 0;
        }
        return count;
    }

    private int seedGantries(Connection conn, RoadNetwork network) throws SQLException {
        exec(conn, "DELETE FROM ods_szdn_gantry WHERE id BETWEEN " + SIM_ID_BASE + " AND " + SIM_ID_MAX);
        String sql = "INSERT INTO ods_szdn_gantry (id, gantry_code, gantry_name, road_code, section_code,"
                + " toll_code, org_code, hex_code, direction, pile_no, lon, lat, mileage, gantry_type)"
                + " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)";
        int count = 0;
        int id = SIM_ID_BASE;
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            for (RoadNetwork.Gantry g : network.getGantries()) {
                if (id > SIM_ID_MAX) {
                    throw new SQLException("门架造数超过主键段上限 " + SIM_ID_MAX + "，请缩小造数规模");
                }
                ps.setInt(1, id++);
                ps.setString(2, g.getCode());
                ps.setString(3, g.getName());
                ps.setString(4, g.getRoadCode());
                ps.setString(5, g.getSectionCode());
                ps.setString(6, g.getTollCode());
                ps.setString(7, g.getOrgCode());
                ps.setString(8, g.getHexCode());
                ps.setString(9, String.valueOf(g.getDirection()));
                ps.setString(10, g.getPileNo());
                ps.setString(11, String.valueOf(g.getLon()));
                ps.setString(12, String.valueOf(g.getLat()));
                ps.setString(13, String.valueOf(g.getMileageKm()));
                ps.setString(14, g.isBorder() ? "2" : "1");
                ps.addBatch();
                if (++count % 500 == 0) {
                    ps.executeBatch();
                }
            }
            ps.executeBatch();
        }
        LOG.info("门架字典写入 {} 条", count);
        return count;
    }

    private int seedGantryIps(Connection conn, RoadNetwork network) throws SQLException {
        exec(conn, "DELETE FROM ods_szdn_gantry_ip WHERE id >= 900000");
        String sql = "INSERT INTO ods_szdn_gantry_ip (id, gantry_code, gantry_name, org_code, ip, brand, type)"
                + " VALUES (?,?,?,?,?,?,?)";
        int count = 0;
        long id = 900000L;
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            for (RoadNetwork.Gantry g : network.getGantries()) {
                ps.setLong(1, id++);
                ps.setString(2, g.getCode());
                ps.setString(3, g.getName());
                ps.setString(4, g.getOrgCode());
                ps.setString(5, g.getIp());
                ps.setString(6, "HUAWEI");
                ps.setString(7, "gantry");
                ps.addBatch();
                count++;
            }
            ps.executeBatch();
        }
        LOG.info("门架IP字典写入 {} 条", count);
        return count;
    }

    private int seedTolls(Connection conn, RoadNetwork network) throws SQLException {
        exec(conn, "DELETE FROM ods_szdn_toll WHERE id BETWEEN " + SIM_ID_BASE + " AND " + SIM_ID_MAX);
        String sql = "INSERT INTO ods_szdn_toll (id, road_code, toll_code, toll_name, pile_no, org_name,"
                + " hex_code, org_code, longitude, latitude, section_code)"
                + " VALUES (?,?,?,?,?,?,?,?,?,?,?)";
        int count = 0;
        int id = SIM_ID_BASE;
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            for (RoadNetwork.TollStation t : network.getTolls()) {
                if (id > SIM_ID_MAX) {
                    throw new SQLException("收费站造数超过主键段上限 " + SIM_ID_MAX + "，请缩小造数规模");
                }
                ps.setInt(1, id++);
                ps.setString(2, t.getRoadCode());
                ps.setString(3, t.getCode());
                ps.setString(4, t.getName());
                ps.setString(5, t.getPileNo());
                ps.setString(6, t.getOrgName());
                ps.setString(7, t.getCode());
                ps.setString(8, t.getOrgCode());
                ps.setString(9, String.valueOf(t.getLon()));
                ps.setString(10, String.valueOf(t.getLat()));
                ps.setString(11, t.getSectionCode());
                ps.addBatch();
                count++;
            }
            ps.executeBatch();
        }
        LOG.info("收费站字典写入 {} 条", count);
        return count;
    }

    private int seedTollIps(Connection conn, RoadNetwork network) throws SQLException {
        exec(conn, "DELETE FROM ods_szdn_toll_station_ip WHERE id >= 900000");
        String sql = "INSERT INTO ods_szdn_toll_station_ip (id, toll_code, toll_name, org_code, ip, brand)"
                + " VALUES (?,?,?,?,?,?)";
        int count = 0;
        long id = 900000L;
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            for (RoadNetwork.TollStation t : network.getTolls()) {
                ps.setLong(1, id++);
                ps.setString(2, t.getCode());
                ps.setString(3, t.getName());
                ps.setString(4, t.getOrgCode());
                ps.setString(5, t.getIp());
                ps.setString(6, "HUAWEI");
                ps.addBatch();
                count++;
            }
            ps.executeBatch();
        }
        LOG.info("收费站IP字典写入 {} 条", count);
        return count;
    }

    private int seedServices(Connection conn, RoadNetwork network) throws SQLException {
        exec(conn, "DELETE FROM ods_szdn_service WHERE service_code LIKE 'S%' AND id >= 900000");
        String sql = "INSERT INTO ods_szdn_service (id, road_code, service_code, service_name, pile_no,"
                + " org_code, org_name, longitude, latitude, section_code, section_name)"
                + " VALUES (?,?,?,?,?,?,?,?,?,?,?)";
        int count = 0;
        int id = 900000;
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            for (RoadNetwork.ServiceArea s : network.getServices()) {
                ps.setInt(1, id++);
                ps.setString(2, s.getRoadCode());
                ps.setString(3, s.getCode());
                ps.setString(4, s.getName());
                ps.setString(5, s.getPileNo());
                ps.setString(6, s.getOrgCode());
                ps.setString(7, s.getOrgName());
                ps.setString(8, String.valueOf(s.getLon()));
                ps.setString(9, String.valueOf(s.getLat()));
                ps.setString(10, s.getRoadCode());
                ps.setString(11, s.getRoadName());
                ps.addBatch();
                count++;
            }
            ps.executeBatch();
        }
        LOG.info("服务区字典写入 {} 条", count);
        return count;
    }

    private void exec(Connection conn, String sql) throws SQLException {
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.executeUpdate();
        } catch (SQLException e) {
            LOG.warn("字典清理跳过: {} ({})", sql, e.getMessage());
            conn.rollback();
        }
    }
}
