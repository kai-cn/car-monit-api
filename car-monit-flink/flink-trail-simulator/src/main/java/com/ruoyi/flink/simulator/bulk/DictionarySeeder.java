/*
 * @description 真实 ODS 字典校验器（原“合成字典播种器”已移除）。
 *
 *              为什么不再播种：ODS 基础表是唯一主数据，主键必须是真实业务键（门架/收费站/路段/
 *              服务区已有真实 legacy 数据），造数器不得生成 900000/20000 之类假主键，也不得
 *              向 ODS 写入合成字典；否则流水里的 gantry_id/toll_id/section_id 指向的是假数据，
 *              前端字典、Flink 维表、API 查询全部对不上。
 *
 *              现在只做一件事：校验 RoadNetwork 中所有编码都能在真实 ODS 基础表中找到；
 *              缺任何一个就报错并列出示例，不修改数据库。
 * @author kai-cn
 * @date 2026-12-29
 */
package com.ruoyi.flink.simulator.bulk;

import com.ruoyi.flink.common.network.RoadNetwork;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;

/**
 * 真实 ODS 字典校验器（保留类名以兼容既有 CLI 参数）。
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
     * 兼容旧调用：只校验，不写库。
     *
     * @return 校验通过的编码数
     */
    public int seed(RoadNetwork network) throws SQLException {
        return validate(network);
    }

    /**
     * 校验路网编码全部来自真实 ODS 基础表，不执行任何 INSERT/UPDATE/DELETE。
     *
     * @return 校验通过的编码数
     */
    public int validate(RoadNetwork network) throws SQLException {
        if (jdbcUrl == null || jdbcUrl.trim().isEmpty()) {
            throw new IllegalArgumentException("校验真实 ODS 字典需要 --jdbc-url");
        }
        try {
            Class.forName("org.postgresql.Driver");
        } catch (ClassNotFoundException e) {
            throw new IllegalStateException("缺少 PostgreSQL 驱动", e);
        }
        String safeSchema = (schema == null || schema.trim().isEmpty()) ? "jl_data01" : schema.trim();
        try (Connection conn = DriverManager.getConnection(jdbcUrl, user, password)) {
            conn.setAutoCommit(true);
            try (Statement st = conn.createStatement()) {
                st.execute("SET search_path TO " + safeSchema);
            }
            Set<String> gantryCodes = loadCodes(conn, safeSchema, "ods_szdn_gantry", "gantry_code");
            Set<String> tollCodes = loadCodes(conn, safeSchema, "ods_szdn_toll", "toll_code");
            // 流水出入口站编码在 legacy 中对应 ods_szdn_toll.state_code，这里一并视为合法
            tollCodes.addAll(loadCodes(conn, safeSchema, "ods_szdn_toll", "state_code"));
            Set<String> sectionCodes = loadCodes(conn, safeSchema, "ods_szdn_section", "section_code");
            Set<String> serviceCodes = loadCodes(conn, safeSchema, "ods_szdn_service", "service_code");

            List<String> missingGantry = new ArrayList<String>();
            for (RoadNetwork.Gantry g : network.getGantries()) {
                if (g.getCode() != null && !gantryCodes.contains(g.getCode())) {
                    missingGantry.add(g.getCode());
                }
            }
            List<String> missingToll = new ArrayList<String>();
            for (RoadNetwork.TollStation t : network.getTolls()) {
                if (t.getCode() != null && !tollCodes.contains(t.getCode())) {
                    missingToll.add(t.getCode());
                }
            }
            List<String> missingSection = new ArrayList<String>();
            for (RoadNetwork.Road road : network.getRoads()) {
                for (RoadNetwork.Section s : road.getSections()) {
                    if (s.getCode() != null && !sectionCodes.contains(s.getCode())) {
                        missingSection.add(s.getCode());
                    }
                }
            }
            List<String> missingService = new ArrayList<String>();
            for (RoadNetwork.ServiceArea s : network.getServices()) {
                if (s.getCode() != null && !serviceCodes.contains(s.getCode())) {
                    missingService.add(s.getCode());
                }
            }
            failIfMissing("门架", missingGantry);
            failIfMissing("收费站", missingToll);
            failIfMissing("路段", missingSection);
            failIfMissing("服务区", missingService);

            int checked = network.getGantries().size() + network.getTolls().size()
                    + network.getServices().size();
            for (RoadNetwork.Road road : network.getRoads()) {
                checked += road.getSections().size();
            }
            LOG.info("真实 ODS 字典校验通过：门架 {} / 收费站 {} / 路段 {} / 服务区 {}（共 {} 个键，未写库）",
                    network.getGantries().size(), network.getTolls().size(),
                    countSections(network), network.getServices().size(), checked);
            return checked;
        }
    }

    private static int countSections(RoadNetwork network) {
        int n = 0;
        for (RoadNetwork.Road road : network.getRoads()) {
            n += road.getSections().size();
        }
        return n;
    }

    private static Set<String> loadCodes(Connection conn, String schema, String table, String column)
            throws SQLException {
        Set<String> set = new LinkedHashSet<String>();
        String sql = "SELECT DISTINCT " + column + " FROM " + schema + "." + table
                + " WHERE " + column + " IS NOT NULL";
        try (Statement st = conn.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            while (rs.next()) {
                String v = rs.getString(1);
                if (v != null && !v.trim().isEmpty()) {
                    set.add(v.trim());
                }
            }
        }
        return set;
    }

    private static void failIfMissing(String label, List<String> missing) throws SQLException {
        if (missing.isEmpty()) {
            return;
        }
        Set<String> uniq = new LinkedHashSet<String>(missing);
        List<String> examples = new ArrayList<String>(uniq);
        if (examples.size() > 10) {
            examples = examples.subList(0, 10);
        }
        throw new SQLException("造数器只能使用真实 ODS 键：" + label + "缺少 " + uniq.size()
                + " 个编码（示例 " + examples + "），请先补齐 ODS 基础表或使用 --network-source=db");
    }
}
