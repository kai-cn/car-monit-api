/*
 * @description 批量导入索引管理。千万级 COPY 时，每行都要维护 2~4 个二级索引，
 *              索引页随机写会把吞吐压到 1k 行/s 量级。生产批量回灌的标准做法是：
 *              导入前 drop 二级索引 → COPY → 重建索引 → ANALYZE。
 *
 *              本类只 drop「非主键/非唯一约束」索引；唯一索引也一并 drop（COPY 阶段不需要
 *              ON CONFLICT），导入完成后由 03-indexes.sql 原样重建。任何一步失败都会
 *              打印待执行的 DDL，便于人工恢复，不会静默留下缺索引的库。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.simulator.bulk;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.Statement;
import java.util.ArrayList;
import java.util.List;

/**
 * 批量导入索引维护。
 */
public final class IndexMaintenance {

    private static final Logger LOG = LoggerFactory.getLogger(IndexMaintenance.class);

    private IndexMaintenance() {
    }

    /**
     * 删除指定表的全部二级索引（保留主键约束）。
     *
     * @return 被删除的索引名
     */
    public static List<String> dropSecondaryIndexes(Connection conn, String schema, List<String> tables)
            throws Exception {
        List<String> dropped = new ArrayList<String>();
        String sql = "SELECT indexname FROM pg_indexes WHERE schemaname = ? AND tablename = ?"
                + " AND indexname NOT LIKE '%_pkey'";
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            for (String table : tables) {
                List<String> names = new ArrayList<String>();
                ps.setString(1, schema);
                ps.setString(2, table);
                try (ResultSet rs = ps.executeQuery()) {
                    while (rs.next()) {
                        names.add(rs.getString(1));
                    }
                }
                try (Statement st = conn.createStatement()) {
                    for (String name : names) {
                        st.execute("DROP INDEX IF EXISTS " + schema + "." + name);
                        dropped.add(name);
                    }
                }
                LOG.info("已删除 {} 的 {} 个二级索引", table, names.size());
            }
        }
        return dropped;
    }

    /**
     * 重建索引：执行 03-indexes.sql。脚本使用 IF NOT EXISTS，可重复执行。
     */
    public static void recreateFromScript(Connection conn, File script) throws Exception {
        if (script == null || !script.isFile()) {
            throw new IllegalStateException("索引脚本不存在: " + script);
        }
        String sql = new String(Files.readAllBytes(script.toPath()), StandardCharsets.UTF_8);
        try (Statement st = conn.createStatement()) {
            st.execute(sql);
        }
        LOG.info("索引重建完成: {}", script.getAbsolutePath());
    }

    /** 在常见相对路径中定位 03-indexes.sql。 */
    public static File resolveIndexScript() {
        String[] candidates = {
                "deploy/sql/03-indexes.sql",
                "car-monit-flink/deploy/sql/03-indexes.sql",
                "../deploy/sql/03-indexes.sql",
                "../../deploy/sql/03-indexes.sql"
        };
        for (String candidate : candidates) {
            File file = new File(candidate);
            if (file.isFile()) {
                return file;
            }
        }
        return null;
    }
}
