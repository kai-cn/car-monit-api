/*
 * @description Opt2ProjectionSource 真实 PG 冒烟：验证 EsBackfillCli / ConsistencyCli
 *              生成的投影子查询在所有 SearchTables 规格上均可直接执行且列别名齐全。
 *              默认跳过，需显式传 -Dpg.live=true 且本地 5433 有 opt2 库（traffic）。
 * @author WorkBuddy AI
 * @date 2026-12-26
 * @usage
 *   mvn -pl flink-trail-tools -am test -Dtest=Opt2ProjectionSourceLiveIT -Dpg.live=true -Dsurefire.failIfNoSpecifiedTests=false
 */
package com.ruoyi.flink.tools;

import com.ruoyi.flink.common.search.SearchTables;
import com.ruoyi.flink.common.search.Opt2ProjectionSource;
import com.ruoyi.flink.common.search.TableSpec;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfSystemProperty;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.ResultSet;
import java.sql.Statement;
import java.util.ArrayList;
import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

@EnabledIfSystemProperty(named = "pg.live", matches = "true")
class Opt2ProjectionSourceLiveIT {

    private static final String URL = System.getProperty("pg.url", "jdbc:postgresql://127.0.0.1:5433/traffic");
    private static final String USER = System.getProperty("pg.user", "postgres");
    private static final String PASSWORD = System.getProperty("pg.password", "pg-test-2026");

    @Test
    void allSearchTableProjectionsExecuteOnOpt2() throws Exception {
        Class.forName("org.postgresql.Driver");
        List<String> checked = new ArrayList<String>();
        try (Connection conn = DriverManager.getConnection(URL, USER, PASSWORD);
             Statement st = conn.createStatement()) {
            for (String logical : SearchTables.logicalNames()) {
                TableSpec spec = SearchTables.byLogical(logical);
                String sql = "SELECT count(*) FROM " + Opt2ProjectionSource.fromClause(spec, "jl_data01");
                try (ResultSet rs = st.executeQuery(sql)) {
                    assertTrue(rs.next(), "投影查询应返回计数: " + logical);
                    assertTrue(rs.getLong(1) >= 0, "行数非负: " + logical);
                    checked.add(logical + "=" + rs.getLong(1));
                }
            }
            TableSpec trail = SearchTables.byLogical("trail");
            String sql = "SELECT cid, point_count, first_capture_time, last_capture_time FROM "
                    + Opt2ProjectionSource.fromClause(trail, "jl_data01")
                    + " WHERE point_count > 0 LIMIT 1";
            try (ResultSet rs = st.executeQuery(sql)) {
                assertTrue(rs.next(), "轨迹投影应有非空轨迹样例");
                assertEquals(32, rs.getString(1).length(), "cid 应为 32 位 hex");
                assertTrue(rs.getObject(3) != null && rs.getObject(4) != null, "首末点时间应可投影");
            }
        }
        System.out.println("Opt2ProjectionSourceLiveIT PASS: " + checked);
    }
}
