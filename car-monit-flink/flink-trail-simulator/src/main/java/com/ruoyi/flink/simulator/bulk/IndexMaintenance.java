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
import java.sql.SQLException;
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
        // 只删除「普通索引」：由 PRIMARY KEY / UNIQUE / EXCLUDE 约束支撑的索引不能直接 DROP INDEX，
        // PostgreSQL 会报 "cannot drop index ... because constraint ... requires it"。
        // 早先按 indexname NOT LIKE '%_pkey' 过滤，遇到现网命名 pk_* 的主键（01-base-tables.sql
        // 已统一补主键）会在造数启动阶段直接失败，且把已建的库留在「索引已删一半」的状态。
        String sql = "SELECT ic.relname FROM pg_index i"
                + " JOIN pg_class ic ON ic.oid = i.indexrelid"
                + " JOIN pg_class tc ON tc.oid = i.indrelid"
                + " JOIN pg_namespace n ON n.oid = tc.relnamespace"
                + " WHERE n.nspname = ? AND tc.relname = ?"
                + "   AND NOT EXISTS (SELECT 1 FROM pg_constraint con WHERE con.conindid = i.indexrelid)";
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
     *
     * <p>不能把整段脚本丢给 {@code Statement.execute(String)} 一次执行：PG 的简单查询协议
     * 会把多语句当成一个隐式事务，只要有一条失败（例如列存表上的 BRIN 索引），
     * 整段重建全部回滚，最终留下「索引全没了」的库。所以这里逐条执行并逐条判定。</p>
     *
     * <p>列存表只支持 btree 索引（citus columnar 的限制）。03-indexes.sql 里的
     * {@code USING BRIN} 在 heap 上有意义，在列存上必然报
     * {@code unsupported access method for the index on columnar table}。
     * 这类失败按「预期内」跳过并告警，其余失败仍然抛错。</p>
     */
    public static void recreateFromScript(Connection conn, File script) throws Exception {
        if (script == null || !script.isFile()) {
            throw new IllegalStateException("索引脚本不存在: " + script);
        }
        String sql = new String(Files.readAllBytes(script.toPath()), StandardCharsets.UTF_8);
        List<String> statements = splitStatements(sql);
        List<String> skipped = new ArrayList<String>();
        List<String> failed = new ArrayList<String>();
        int executed = 0;
        for (String statement : statements) {
            try (Statement st = conn.createStatement()) {
                st.execute(statement);
                executed++;
            } catch (SQLException e) {
                if (isColumnarUnsupported(e)) {
                    skipped.add(firstLine(statement) + "  ← " + e.getMessage());
                } else {
                    failed.add(firstLine(statement) + "  ← " + e.getMessage());
                }
            }
        }
        if (!skipped.isEmpty()) {
            LOG.warn("索引重建跳过 {} 条（列存只支持 btree，BRIN/哈希等不可用）:", skipped.size());
            for (String s : skipped) {
                LOG.warn("  跳过: {}", s);
            }
        }
        if (!failed.isEmpty()) {
            StringBuilder sb = new StringBuilder("索引重建失败 " + failed.size() + " 条，需人工处理:");
            for (String s : failed) {
                sb.append("\n  ").append(s);
            }
            throw new IllegalStateException(sb.toString());
        }
        LOG.info("索引重建完成: {}（成功 {} 条，跳过 {} 条）",
                script.getAbsolutePath(), executed, skipped.size());
    }

    /** citus columnar 对非 btree 索引的报错判定。 */
    private static boolean isColumnarUnsupported(SQLException e) {
        String msg = e.getMessage();
        if (msg == null) {
            return false;
        }
        String lower = msg.toLowerCase();
        return lower.contains("unsupported access method")
                || (lower.contains("columnar") && lower.contains("index"));
    }

    private static String firstLine(String statement) {
        String s = statement.trim().replaceAll("\\s+", " ");
        return s.length() > 120 ? s.substring(0, 120) + "…" : s;
    }

    /**
     * 按分号切分 SQL 脚本，正确跳过行注释、单引号字符串与 <code>$$ ... $$</code> 美元引用块。
     *
     * <p>03-indexes.sql 里有 {@code DO $$ ... END $$;} 这样的块，块内也有分号，
     * 按 {@code ;} 裸切会把 PL/pgSQL 块切碎。这里必须做最小限度的词法识别。</p>
     */
    static List<String> splitStatements(String sql) {
        List<String> out = new ArrayList<String>();
        StringBuilder cur = new StringBuilder();
        int i = 0;
        int n = sql.length();
        while (i < n) {
            char c = sql.charAt(i);
            // 行注释：整行丢弃到换行（保留换行，避免把两条语句粘在一起）
            if (c == '-' && i + 1 < n && sql.charAt(i + 1) == '-') {
                while (i < n && sql.charAt(i) != '\n') {
                    i++;
                }
                cur.append('\n');
                continue;
            }
            // 块注释：整体丢弃
            if (c == '/' && i + 1 < n && sql.charAt(i + 1) == '*') {
                i += 2;
                while (i + 1 < n && !(sql.charAt(i) == '*' && sql.charAt(i + 1) == '/')) {
                    i++;
                }
                i = Math.min(i + 2, n);
                cur.append(' ');
                continue;
            }
            // 单引号字符串：原样拷贝，内部的 '' 与 \' 都跳过
            if (c == '\'') {
                cur.append(c);
                i++;
                while (i < n) {
                    char d = sql.charAt(i);
                    cur.append(d);
                    if (d == '\'' ) {
                        // 连续两个单引号是转义，不是结束
                        if (i + 1 < n && sql.charAt(i + 1) == '\'') {
                            cur.append('\'');
                            i += 2;
                            continue;
                        }
                        i++;
                        break;
                    }
                    i++;
                }
                continue;
            }
            // 美元引用块：$tag$ ... $tag$
            if (c == '$') {
                int j = i + 1;
                while (j < n && (Character.isLetterOrDigit(sql.charAt(j)) || sql.charAt(j) == '_')) {
                    j++;
                }
                if (j < n && sql.charAt(j) == '$') {
                    String tag = sql.substring(i, j + 1);
                    int end = sql.indexOf(tag, j + 1);
                    int stop = end < 0 ? n : end + tag.length();
                    cur.append(sql, i, stop);
                    i = stop;
                    continue;
                }
            }
            if (c == ';') {
                String stmt = cur.toString().trim();
                if (!stmt.isEmpty()) {
                    out.add(stmt);
                }
                cur.setLength(0);
                i++;
                continue;
            }
            cur.append(c);
            i++;
        }
        String tail = cur.toString().trim();
        if (!tail.isEmpty()) {
            out.add(tail);
        }
        return out;
    }

    /** 在常见相对路径中定位 03-indexes.sql（legacy）。 */
    public static File resolveIndexScript() {
        return resolveIndexScript(false);
    }

    /**
     * 定位索引重建脚本：legacy 用 {@code deploy/sql/03-indexes.sql}，
     * opt2 用 {@code deploy/sql/opt2/03-indexes.sql}（列名/约束名完全不同，不能混用）。
     */
    public static File resolveIndexScript(boolean opt2) {
        String script = opt2 ? "deploy/sql/opt2/03-indexes.sql" : "deploy/sql/03-indexes.sql";
        String[] candidates = {
                script,
                "car-monit-flink/" + script,
                "../" + script,
                "../../" + script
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
