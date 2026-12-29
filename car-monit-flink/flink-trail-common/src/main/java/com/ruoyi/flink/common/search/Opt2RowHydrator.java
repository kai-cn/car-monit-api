/*
 * @description opt2 整行回查器：ES 同步作业（CDC/Outbox 实时路径）在 index 前按主键
 *              从 PG 读回整行（走 Opt2ProjectionSource 同一份投影 SQL，含维表 join），
 *              保证实时写入的 ES 文档与回灌（es-backfill）文档形状一致、字段完整。
 *
 *              为什么需要：CDC v2 事件 payload 是事件投影（仅含主键/时间键/随行可用列），
 *              直接 index 会让 ES 文档缺 plate_norm / plate_color_code / payfee / gantryid
 *              等查询字段；ES 用 index（非 partial update）整文档替换，所以必须用整行重建。
 *
 * @author WorkBuddy AI
 * @date 2026-12-28
 */
package com.ruoyi.flink.common.search;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.ResultSetMetaData;
import java.sql.SQLException;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * opt2 单行加载器（线程不安全：每个 Flink sink writer 各自持有）。
 */
public final class Opt2RowHydrator implements AutoCloseable {

    private final Connection conn;
    private final String schema;
    private final Map<String, PreparedStatement> stmts = new HashMap<String, PreparedStatement>();

    public Opt2RowHydrator(String jdbcUrl, String user, String password, String schema) throws SQLException {
        this.conn = DriverManager.getConnection(jdbcUrl, user, password);
        this.schema = schema;
    }

    /**
     * 按主键读回整行并映射成 legacy 列名（与 es-backfill 同一套别名）。
     *
     * @return 行；行不存在（并发删除）返回 null
     */
    public Map<String, Object> load(TableSpec spec, String pk) {
        if (spec == null || pk == null || pk.isEmpty()) {
            return null;
        }
        try {
            PreparedStatement ps = stmt(spec);
            if ("big_id".equals(spec.keyColumn())) {
                ps.setLong(1, Long.parseLong(pk));
            } else {
                ps.setString(1, pk);
            }
            try (ResultSet rs = ps.executeQuery()) {
                if (!rs.next()) {
                    return null;
                }
                ResultSetMetaData md = rs.getMetaData();
                Map<String, Object> row = new LinkedHashMap<String, Object>();
                for (int i = 1; i <= md.getColumnCount(); i++) {
                    row.put(md.getColumnLabel(i), rs.getObject(i));
                }
                if ("trail".equals(spec.logicalName())) {
                    // 首末点时间由 Java 解码 bin 得到（SQL 侧 plpgsql 解码 2.7ms/行，太贵）
                    SearchDocumentMapper.fillTrailCaptureTimes(row);
                }
                return row;
            }
        } catch (SQLException e) {
            throw new IllegalStateException("opt2 整行回查失败 table=" + spec.logicalName()
                    + " pk=" + pk + ": " + e.getMessage(), e);
        }
    }

    private PreparedStatement stmt(TableSpec spec) throws SQLException {
        PreparedStatement ps = stmts.get(spec.logicalName());
        if (ps != null) {
            return ps;
        }
        // 主键比较必须带显式类型转换，否则 uuid 列与文本参数会报
        // operator does not exist: uuid = character varying（06 号 cid uuid 迁移后实测）。
        // bytea 列（未迁移的旧库）仍按 32hex 解码比较，两种形态都走唯一索引。
        String keyPredicate = "\"" + spec.keyColumn() + "\" = ?";
        if ("cid".equals(spec.keyColumn())) {
            keyPredicate = "\"cid\" = ?::uuid";
            if ("bytea".equalsIgnoreCase(cidColumnType(spec))) {
                keyPredicate = "\"cid\" = decode(?, 'hex')";
            }
        }
        String sql = "SELECT * FROM " + Opt2ProjectionSource.fromClause(spec, schema)
                + " WHERE " + keyPredicate;
        ps = conn.prepareStatement(sql);
        stmts.put(spec.logicalName(), ps);
        return ps;
    }

    /** cid 列的实际类型（uuid / bytea），用于选择等值比较的写法。 */
    private String cidColumnType(TableSpec spec) throws SQLException {
        String sql = "SELECT udt_name FROM information_schema.columns"
                + " WHERE table_schema = ? AND table_name = ? AND column_name = 'cid'";
        try (PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setString(1, schema);
            ps.setString(2, spec.physicalTable());
            try (ResultSet rs = ps.executeQuery()) {
                return rs.next() ? rs.getString(1) : "uuid";
            }
        }
    }

    @Override
    public void close() throws Exception {
        for (PreparedStatement ps : stmts.values()) {
            try {
                ps.close();
            } catch (SQLException ignore) {
                // ignore
            }
        }
        stmts.clear();
        if (conn != null && !conn.isClosed()) {
            conn.close();
        }
    }
}
