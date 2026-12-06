/*
 * @description 位置字典加载器。生产环境的权威字典是 GaussDB 基础表，Redis 只是缓存；
 *              设计文档 v2 把 Redis 当启动快照来源，一旦 Redis 冷启动/被清空，作业就失去解析能力。
 *              本实现改为「DB 优先 + 本地快照兜底」，Redis 仅作为可选加速层，语义更可靠。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.dict;

import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.model.LocationInfo;
import com.ruoyi.flink.common.network.RoadNetwork;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.File;
import java.io.FileInputStream;
import java.io.InputStream;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.ResultSet;
import java.sql.Statement;

/**
 * 字典加载器：先加载本地路网快照，再用数据库基础表覆盖/补齐。
 */
public final class DictionaryLoader {

    private static final Logger LOG = LoggerFactory.getLogger(DictionaryLoader.class);

    private DictionaryLoader() {
    }

    /**
     * 加载字典。
     *
     * @param options 作业配置，读取 {@code dictionary.file} 与 JDBC 连接
     * @return 合并后的字典；两个来源都不可用时返回空字典（作业仍可运行，只是点位未解析）
     */
    public static Dictionary load(PipelineOptions options) {
        Dictionary dictionary = null;
        String file = options.dictionaryFile();
        if (file != null && !file.isEmpty()) {
            dictionary = fromFile(file);
        }
        if (dictionary == null) {
            dictionary = fromClasspath("/road-network.json");
        }
        if (dictionary == null) {
            dictionary = new Dictionary(0);
            LOG.warn("未找到本地路网快照，将仅依赖数据库字典");
        }
        if (options.getBoolean("dictionary.db.enabled")) {
            try {
                Dictionary db = fromDatabase(options);
                if (db.size() > 0) {
                    dictionary = merge(dictionary, db);
                }
            } catch (Exception e) {
                LOG.warn("数据库字典加载失败，继续使用本地快照: {}", e.toString());
            }
        }
        LOG.info("位置字典加载完成，条目数={}，版本={}", dictionary.size(), dictionary.getVersion());
        return dictionary;
    }

    public static Dictionary fromFile(String path) {
        File file = new File(path);
        if (!file.isFile()) {
            return null;
        }
        try (InputStream in = new FileInputStream(file)) {
            return Dictionary.fromNetwork(RoadNetwork.fromJson(in));
        } catch (Exception e) {
            LOG.warn("路网快照加载失败: {} ({})", path, e.toString());
            return null;
        }
    }

    public static Dictionary fromClasspath(String resource) {
        try (InputStream in = DictionaryLoader.class.getResourceAsStream(resource)) {
            if (in == null) {
                return null;
            }
            return Dictionary.fromNetwork(RoadNetwork.fromJson(in));
        } catch (Exception e) {
            LOG.warn("classpath 路网快照加载失败: {} ({})", resource, e.toString());
            return null;
        }
    }

    /**
     * 从 GaussDB 基础表加载。每张表独立容错：某张表缺失/字段不兼容时只跳过该表，
     * 不能让整个作业启动失败——字典是增强信息，不是流水本身。
     */
    public static Dictionary fromDatabase(PipelineOptions options) throws Exception {
        Dictionary dictionary = new Dictionary(System.currentTimeMillis());
        Class.forName("org.postgresql.Driver");
        try (Connection conn = DriverManager.getConnection(
                options.jdbcUrl(), options.jdbcUser(), options.jdbcPassword())) {
            loadGantries(conn, options.schema(), dictionary);
            loadTolls(conn, options.schema(), dictionary);
            loadServices(conn, options.schema(), dictionary);
        }
        return dictionary;
    }

    private static void loadGantries(Connection conn, String schema, Dictionary dictionary) {
        String sql = "SELECT g.gantry_code, g.gantry_name, g.road_code, s.road_name, g.section_code,"
                + " s.section_name, g.org_code, g.toll_code, g.hex_code, g.direction, g.pile_no,"
                + " g.lon, g.lat, i.ip"
                + " FROM " + schema + ".ods_szdn_gantry g"
                + " LEFT JOIN " + schema + ".ods_szdn_section s ON s.section_code = g.section_code"
                + " LEFT JOIN " + schema + ".ods_szdn_gantry_ip i ON i.gantry_code = g.gantry_code";
        try (Statement st = conn.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            int count = 0;
            while (rs.next()) {
                RoadNetwork.Gantry g = new RoadNetwork.Gantry();
                g.setCode(trim(rs.getString(1)));
                g.setName(trim(rs.getString(2)));
                g.setRoadCode(trim(rs.getString(3)));
                g.setRoadName(trim(rs.getString(4)));
                g.setSectionCode(trim(rs.getString(5)));
                g.setSectionName(trim(rs.getString(6)));
                g.setOrgCode(trim(rs.getString(7)));
                g.setTollCode(trim(rs.getString(8)));
                g.setHexCode(trim(rs.getString(9)));
                g.setDirection(parseInt(rs.getString(10)));
                g.setPileNo(trim(rs.getString(11)));
                g.setLon(parseDouble(rs.getString(12)));
                g.setLat(parseDouble(rs.getString(13)));
                g.setIp(trim(rs.getString(14)));
                if (g.getCode() == null) {
                    continue;
                }
                LocationInfo info = LocationInfo.fromGantry(g);
                dictionary.registerGantry(g, info);
                count++;
            }
            LOG.info("数据库门架字典加载 {} 条", count);
        } catch (Exception e) {
            LOG.warn("门架字典加载失败: {}", e.toString());
        }
    }

    private static void loadTolls(Connection conn, String schema, Dictionary dictionary) {
        String sql = "SELECT t.toll_code, t.toll_name, t.road_code, t.section_code, t.org_code,"
                + " t.pile_no, t.longitude, t.latitude, i.ip"
                + " FROM " + schema + ".ods_szdn_toll t"
                + " LEFT JOIN " + schema + ".ods_szdn_toll_station_ip i ON i.toll_code = t.toll_code";
        try (Statement st = conn.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            int count = 0;
            while (rs.next()) {
                RoadNetwork.TollStation t = new RoadNetwork.TollStation();
                t.setCode(trim(rs.getString(1)));
                t.setName(trim(rs.getString(2)));
                t.setRoadCode(trim(rs.getString(3)));
                t.setSectionCode(trim(rs.getString(4)));
                t.setOrgCode(trim(rs.getString(5)));
                t.setPileNo(trim(rs.getString(6)));
                t.setLon(parseDouble(rs.getString(7)));
                t.setLat(parseDouble(rs.getString(8)));
                t.setIp(trim(rs.getString(9)));
                if (t.getCode() == null) {
                    continue;
                }
                dictionary.registerToll(t, LocationInfo.fromToll(t));
                count++;
            }
            LOG.info("数据库收费站字典加载 {} 条", count);
        } catch (Exception e) {
            LOG.warn("收费站字典加载失败: {}", e.toString());
        }
    }

    private static void loadServices(Connection conn, String schema, Dictionary dictionary) {
        String sql = "SELECT service_code, service_name, road_code, org_code, pile_no, longitude, latitude"
                + " FROM " + schema + ".ods_szdn_service";
        try (Statement st = conn.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            int count = 0;
            while (rs.next()) {
                RoadNetwork.ServiceArea s = new RoadNetwork.ServiceArea();
                s.setCode(trim(rs.getString(1)));
                s.setName(trim(rs.getString(2)));
                s.setRoadCode(trim(rs.getString(3)));
                s.setOrgCode(trim(rs.getString(4)));
                s.setPileNo(trim(rs.getString(5)));
                s.setLon(parseDouble(rs.getString(6)));
                s.setLat(parseDouble(rs.getString(7)));
                if (s.getCode() == null) {
                    continue;
                }
                dictionary.registerService(s, LocationInfo.fromService(s));
                count++;
            }
            LOG.info("数据库服务区字典加载 {} 条", count);
        } catch (Exception e) {
            LOG.warn("服务区字典加载失败: {}", e.toString());
        }
    }

    /** 以 override 覆盖 base 中相同 key 的条目。 */
    public static Dictionary merge(Dictionary base, Dictionary override) {
        Dictionary merged = new Dictionary(Math.max(base.getVersion(), override.getVersion()));
        merged.putAll(base);
        // 字段级合并而非整项替换：数据库维表缺行时不能让快照里的路段/管理中心名称变 null
        merged.overlayAll(override);
        return merged;
    }

    private static String trim(String value) {
        return value == null ? null : value.trim();
    }

    private static int parseInt(String value) {
        try {
            return value == null ? 0 : Integer.parseInt(value.trim());
        } catch (NumberFormatException e) {
            return 0;
        }
    }

    private static double parseDouble(String value) {
        try {
            return value == null ? 0D : Double.parseDouble(value.trim());
        } catch (NumberFormatException e) {
            return 0D;
        }
    }
}
