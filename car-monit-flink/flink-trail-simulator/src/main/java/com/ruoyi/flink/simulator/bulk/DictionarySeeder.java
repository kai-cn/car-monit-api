/*
 * @description 字典落库工具。把仿真路网写入 GaussDB 基础表（门架/收费站/服务区及其 IP 表），
 *              使 Flink 的「DB 优先」字典加载路径、car-monit-api 的名称模糊查询都能拿到真实维度数据。
 *              使用固定前缀 SIM- 作为主键，重复执行先删后插，保证幂等。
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
            count += seedGantries(conn, network);
            count += seedGantryIps(conn, network);
            count += seedTolls(conn, network);
            count += seedTollIps(conn, network);
            count += seedServices(conn, network);
            conn.commit();
        }
        return count;
    }

    private int seedGantries(Connection conn, RoadNetwork network) throws SQLException {
        exec(conn, "DELETE FROM ods_szdn_gantry WHERE id LIKE 'SIM-%'");
        String sql = "INSERT INTO ods_szdn_gantry (id, gantry_code, gantry_name, road_code, section_code,"
                + " toll_code, org_code, hex_code, direction, pile_no, lon, lat, mileage, gantry_type)"
                + " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)";
        int count = 0;
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            for (RoadNetwork.Gantry g : network.getGantries()) {
                ps.setString(1, "SIM-" + g.getCode());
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
        exec(conn, "DELETE FROM ods_szdn_toll WHERE id LIKE 'SIM-%'");
        String sql = "INSERT INTO ods_szdn_toll (id, road_code, toll_code, toll_name, pile_no, org_name,"
                + " hex_code, org_code, longitude, latitude, section_code)"
                + " VALUES (?,?,?,?,?,?,?,?,?,?,?)";
        int count = 0;
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            for (RoadNetwork.TollStation t : network.getTolls()) {
                ps.setString(1, "SIM-" + t.getCode());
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
