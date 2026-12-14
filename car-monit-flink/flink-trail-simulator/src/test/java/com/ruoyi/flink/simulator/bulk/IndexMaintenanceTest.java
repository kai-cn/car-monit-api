/*
 * @description IndexMaintenance.splitStatements 的守护测试。
 *
 *              这里测的不是「SQL 解析器」，而是一个具体事故：03-indexes.sql 里的
 *              DO $$ ... $$ 块内也有分号，按 ';' 裸切会把块切碎；而整段脚本一次性
 *              执行时，只要有一条语句在列存表上失败（BRIN 索引），整段重建会全部回滚。
 *              两个缺陷都会让「造数结束」变成「索引全没了」，所以必须逐条执行。
 * @author deepseek-v4.1-flash
 * @date 2026-12-14
 */
package com.ruoyi.flink.simulator.bulk;

import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class IndexMaintenanceTest {

    @Test
    @DisplayName("普通语句按分号切分，末尾无分号也能切出")
    void splitsPlainStatements() {
        List<String> out = IndexMaintenance.splitStatements(
                "CREATE INDEX a ON t (x);\nCREATE INDEX b ON t (y);\nCREATE INDEX c ON t (z)");
        assertEquals(3, out.size());
        assertEquals("CREATE INDEX a ON t (x)", out.get(0));
        assertEquals("CREATE INDEX c ON t (z)", out.get(2));
    }

    @Test
    @DisplayName("行注释被丢弃，不会把两条语句粘在一起")
    void dropsLineComments() {
        List<String> out = IndexMaintenance.splitStatements(
                "-- 头部说明; 这里的分号不算\nCREATE INDEX a ON t (x); -- 尾部注释\nCREATE INDEX b ON t (y);");
        assertEquals(2, out.size());
        assertEquals("CREATE INDEX a ON t (x)", out.get(0));
        assertEquals("CREATE INDEX b ON t (y)", out.get(1));
    }

    @Test
    @DisplayName("块注释整体丢弃")
    void dropsBlockComments() {
        List<String> out = IndexMaintenance.splitStatements(
                "/* 多行\n 注释 ; 分号\n */ CREATE INDEX a ON t (x);");
        assertEquals(1, out.size());
        assertTrue(out.get(0).contains("CREATE INDEX a ON t (x)"));
        assertFalse(out.get(0).contains("注释"));
    }

    @Test
    @DisplayName("DO $$ ... $$ 块内的分号不切分 —— 这是最关键的用例")
    void keepsDollarQuotedBlocksIntact() {
        String sql = "DO $$\nDECLARE v int;\nBEGIN\n  v := 1;\n  EXECUTE 'CREATE INDEX a ON t (x)';\nEND\n$$;\n"
                + "CREATE INDEX b ON t (y);";
        List<String> out = IndexMaintenance.splitStatements(sql);
        assertEquals(2, out.size(), "DO 块应算一条");
        assertTrue(out.get(0).startsWith("DO $$"));
        assertTrue(out.get(0).endsWith("$$"), "DO 块必须完整保留到结尾的 $$");
        assertEquals("CREATE INDEX b ON t (y)", out.get(1));
    }

    @Test
    @DisplayName("带 tag 的美元引用也能识别")
    void keepsTaggedDollarQuotesIntact() {
        List<String> out = IndexMaintenance.splitStatements(
                "DO $body$ BEGIN PERFORM 1; END $body$; SELECT 1;");
        assertEquals(2, out.size());
        assertTrue(out.get(0).contains("PERFORM 1;"));
    }

    @Test
    @DisplayName("单引号字符串里的分号不切分，'' 转义不误判结束")
    void keepsSemicolonInsideStringLiterals() {
        List<String> out = IndexMaintenance.splitStatements(
                "INSERT INTO t VALUES ('a;b', 'it''s;ok'); SELECT 2;");
        assertEquals(2, out.size());
        assertTrue(out.get(0).contains("'a;b'"));
        assertTrue(out.get(0).contains("'it''s;ok'"));
    }

    @Test
    @DisplayName("纯注释脚本切出 0 条，不会产生空语句")
    void blankScriptYieldsNothing() {
        assertTrue(IndexMaintenance.splitStatements("-- 只有注释\n\n   \n").isEmpty());
        assertTrue(IndexMaintenance.splitStatements("").isEmpty());
    }

    @Test
    @DisplayName("真实 03-indexes.sql 能切出多条，且 BRIN 语句单独成条")
    void splitsRealIndexScript() throws Exception {
        java.io.File script = IndexMaintenance.resolveIndexScript();
        if (script == null) {
            return; // 在模块目录下跑测试时可能找不到，交给集成测试覆盖
        }
        String sql = new String(java.nio.file.Files.readAllBytes(script.toPath()),
                java.nio.charset.StandardCharsets.UTF_8);
        List<String> out = IndexMaintenance.splitStatements(sql);
        assertTrue(out.size() >= 10, "03-indexes.sql 应切出至少 10 条，实际 " + out.size());
        long brin = out.stream().filter(s -> s.toUpperCase().contains("USING BRIN")).count();
        assertEquals(1, brin, "BRIN 索引应恰好单独成一条（列存上要被跳过）");
        assertTrue(out.stream().anyMatch(s -> s.startsWith("DO $$")), "DO 块应保留");
    }
}
