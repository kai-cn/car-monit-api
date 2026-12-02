/*
 * @description 本地批量造数联调入口。启动内嵌 PostgreSQL → 建表 → 播种字典 → COPY 生成
 *              指定行数的流水与轨迹数据 → 输出各表行数与吞吐。用于在没有 GaussDB 的机器上
 *              验证「千万级数据生成脚本」本身可用，并给出可外推的吞吐基线。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 * @usage java -jar flink-trail-tools.jar gen-local --rows=200000 --seed-trails=true
 */
package com.ruoyi.flink.tools;

import com.ruoyi.flink.simulator.bulk.BulkDataGenerator;
import com.ruoyi.flink.simulator.bulk.DictionarySeeder;
import com.ruoyi.flink.simulator.network.RoadNetworkFactory;
import com.ruoyi.flink.tools.embedded.EmbeddedPg;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.File;
import java.sql.Connection;
import java.sql.ResultSet;
import java.sql.Statement;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * 本地批量造数。
 */
public final class BulkLocalCli {

    private static final Logger LOG = LoggerFactory.getLogger(BulkLocalCli.class);

    private BulkLocalCli() {
    }

    public static int run(Map<String, String> opts) throws Exception {
        long rows = Long.parseLong(opts.getOrDefault("rows", "200000"));
        int threads = Integer.parseInt(opts.getOrDefault("threads", "2"));
        int days = Integer.parseInt(opts.getOrDefault("days", "90"));
        boolean seedTrails = Boolean.parseBoolean(opts.getOrDefault("seed-trails", "true"));
        long seed = Long.parseLong(opts.getOrDefault("seed", "20261202"));
        File sqlDir = resolveSqlDir(opts.get("sql-dir"));

        try (EmbeddedPg pg = EmbeddedPg.startForBulkLoad()) {
            try (Connection conn = pg.connection()) {
                for (String file : new String[]{"01-base-tables.sql", "02-trail-tables.sql", "03-indexes.sql"}) {
                    SqlRunner.executeFile(conn, new File(sqlDir, file));
                }
            }
            new DictionarySeeder(pg.jdbcUrl(), "postgres", "").seed(RoadNetworkFactory.build(seed));

            long begin = System.currentTimeMillis();
            Map<String, Long> written = new BulkDataGenerator(pg.jdbcUrl(), "postgres", "",
                    "jl_data01", seed, days, seedTrails).generate(rows, RoadNetworkFactory.build(seed), threads);
            long elapsed = System.currentTimeMillis() - begin;

            long total = 0L;
            for (Long value : written.values()) {
                total += value;
            }
            double seconds = Math.max(1L, elapsed) / 1000D;
            LOG.info("批量造数完成: 目标/表={}, 总行数={}, 耗时={}s, 吞吐={} 行/s",
                    rows, total, String.format("%.1f", seconds), String.format("%.0f", total / seconds));

            try (Connection conn = pg.connection(); Statement st = conn.createStatement()) {
                st.execute("SET search_path TO jl_data01");
                StringBuilder sb = new StringBuilder("==================== 造数结果 ====================\n");
                for (String table : new String[]{"ods_rt_szdn_snapshot_flow_addcode",
                        "ods_lwzxsfsj_fee_records_01", "ods_rt_szdn_snapshot_flow_stationcapture_addcode",
                        "ods_rt_szdn_snapshot_flow_provcapture_addcode",
                        "ods_szdn_province_border_vehicle_weight_newstructure",
                        "ods_lwzxsfsj_fee_station_enter_01", "ods_lwzxsfsj_fee_station_exit_01",
                        "ods_cxzt_fwqclls", "zdata_trail_fitting"}) {
                    try (ResultSet rs = st.executeQuery("SELECT count(*) FROM " + table)) {
                        rs.next();
                        sb.append(String.format("  %-60s %d%n", table, rs.getLong(1)));
                    }
                }
                System.out.println(sb);
            }
            return 0;
        }
    }

    private static File resolveSqlDir(String configured) {
        if (configured != null && !configured.isEmpty()) {
            return new File(configured);
        }
        String[] candidates = {"deploy/sql", "car-monit-flink/deploy/sql", "../deploy/sql"};
        for (String candidate : candidates) {
            File dir = new File(candidate);
            if (new File(dir, "01-base-tables.sql").isFile()) {
                return dir;
            }
        }
        throw new IllegalStateException("未找到 deploy/sql，请通过 --sql-dir 指定");
    }

    /** 供 ToolCli 复用。 */
    public static Map<String, String> defaults() {
        Map<String, String> map = new LinkedHashMap<String, String>();
        map.put("rows", "200000");
        return map;
    }
}
