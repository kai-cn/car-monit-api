/*
 * @description SQL 脚本执行器。建表脚本包含 DO $$ ... $$ 块与函数定义，不能简单按分号切分；
 *              优先整段执行（PG 简单查询协议支持多语句），失败时再按空行切分逐条执行并报告具体语句。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.tools;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.sql.Connection;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.ArrayList;
import java.util.List;

/**
 * SQL 文件执行器。
 */
public final class SqlRunner {

    private static final Logger LOG = LoggerFactory.getLogger(SqlRunner.class);

    private SqlRunner() {
    }

    public static void executeFile(Connection conn, File file) throws Exception {
        String sql = new String(Files.readAllBytes(file.toPath()), StandardCharsets.UTF_8);
        execute(conn, sql, file.getName());
    }

    public static void execute(Connection conn, String sql, String label) throws SQLException {
        try (Statement statement = conn.createStatement()) {
            statement.execute(sql);
            LOG.info("SQL 脚本执行成功: {}", label);
        } catch (SQLException e) {
            LOG.warn("整段执行失败，改为逐条执行: {} ({})", label, e.getMessage());
            for (String part : split(sql)) {
                try (Statement statement = conn.createStatement()) {
                    statement.execute(part);
                } catch (SQLException ex) {
                    throw new SQLException("执行失败 [" + label + "]: " + firstLine(part) + " -> " + ex.getMessage(), ex);
                }
            }
            LOG.info("SQL 脚本逐条执行成功: {}", label);
        }
    }

    /** 按「空行分隔」切分语句，避免破坏 $$ 函数体。 */
    private static List<String> split(String sql) {
        List<String> parts = new ArrayList<String>();
        StringBuilder current = new StringBuilder();
        boolean inDollar = false;
        for (String line : sql.split("\n")) {
            String trimmed = line.trim();
            if (trimmed.startsWith("--")) {
                continue;
            }
            if (trimmed.contains("$$")) {
                inDollar = !inDollar;
            }
            if (!inDollar && trimmed.isEmpty()) {
                if (current.toString().trim().length() > 0) {
                    parts.add(current.toString());
                    current.setLength(0);
                }
                continue;
            }
            current.append(line).append('\n');
        }
        if (current.toString().trim().length() > 0) {
            parts.add(current.toString());
        }
        return parts;
    }

    private static String firstLine(String sql) {
        int idx = sql.indexOf('\n');
        String line = idx > 0 ? sql.substring(0, idx) : sql;
        return line.length() > 120 ? line.substring(0, 120) : line;
    }
}
