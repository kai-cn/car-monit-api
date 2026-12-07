/*
 * @description BUG-06 第一层（入库前类型预校验）的规则表测试。
 *              不连数据库：用 TableSchema.of 直接组装列清单。
 * @author deepseek-v4.1-flash
 * @date 2026-12-07
 */
package com.ruoyi.flink.common.jdbc;

import org.junit.jupiter.api.Test;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

class TableSchemaValidateTest {

    private static TableSchema schema(String name, String type, boolean nullable) {
        List<TableSchema.Column> cols = new ArrayList<TableSchema.Column>();
        cols.add(new TableSchema.Column(name, type, nullable));
        return TableSchema.of("s", "t", cols, null);
    }

    // ---------- bigint（BUG-06 原始案例：big_id 非数字） ----------

    @Test
    void bigintRejectsNonNumericString() {
        TableSchema s = schema("big_id", "bigint", false);
        String err = s.validate(new Object[]{"not-a-number"});
        assertNotNull(err);
        assertTrue(err.contains("big_id"));
        assertNull(s.validate(new Object[]{"8750626974581170001"}));
    }

    @Test
    void bigintAcceptsNumericStringAndLong() {
        TableSchema s = schema("big_id", "bigint", false);
        assertNull(s.validate(new Object[]{"8750626974581170001"}));
        assertNull(s.validate(new Object[]{12345678901L}));
        assertNull(s.validate(new Object[]{80}));
    }

    @Test
    void bigintRejectsFractionalString() {
        // 数据库 '123.0'::bigint 会静默取整——对 big_id 是数据损坏，预校验必须拒绝
        TableSchema s = schema("big_id", "bigint", false);
        assertNotNull(s.validate(new Object[]{"123.45"}));
    }

    // ---------- integer / smallint 越界 ----------

    @Test
    void integerRejectsOutOfRange() {
        TableSchema s = schema("speed", "integer", true);
        assertNull(s.validate(new Object[]{80}));
        assertNotNull(s.validate(new Object[]{9999999999L}));
        assertNotNull(s.validate(new Object[]{-9999999999L}));
    }

    @Test
    void smallintRejectsOutOfRange() {
        TableSchema s = schema("lane", "smallint", true);
        assertNull(s.validate(new Object[]{3}));
        assertNotNull(s.validate(new Object[]{70000}));
    }

    // ---------- numeric / double ----------

    @Test
    void numericRejectsGarbage() {
        TableSchema s = schema("toll", "numeric(12,2)", true);
        assertNull(s.validate(new Object[]{"123.45"}));
        assertNull(s.validate(new Object[]{123.45}));
        assertNotNull(s.validate(new Object[]{"abc"}));
    }

    // ---------- timestamp ----------

    @Test
    void timestampRejectsGarbageAcceptsVariants() {
        TableSchema s = schema("snapshottime", "timestamp", true);
        assertNull(s.validate(new Object[]{"2026-12-07 12:00:00"}));
        assertNull(s.validate(new Object[]{"2026-12-07T12:00:00"}));
        assertNotNull(s.validate(new Object[]{"not-a-time"}));
        assertNotNull(s.validate(new Object[]{""}));
    }

    // ---------- boolean ----------

    @Test
    void booleanAcceptsCommonForms() {
        TableSchema s = schema("flag", "boolean", true);
        for (Object v : new Object[]{"true", "FALSE", "t", "f", "1", "0", true, false}) {
            assertNull(s.validate(new Object[]{v}));
        }
        assertNotNull(s.validate(new Object[]{"maybe"}));
    }

    // ---------- 非空列缺失 ----------

    @Test
    void nonNullableColumnRejectsMissingValue() {
        TableSchema s = schema("cid", "character varying", false);
        assertNotNull(s.validate(new Object[]{null}));
        assertNull(s.validate(new Object[]{"CID-1"}));
    }

    @Test
    void nullableColumnAcceptsMissingValue() {
        TableSchema s = schema("remark", "text", true);
        assertNull(s.validate(new Object[]{null}));
    }

    // ---------- varchar 长度预校验（毒丸 huge 用例） ----------

    @Test
    void varcharRejectsOverLength() {
        TableSchema s = schema("gantryname", "character varying(128)", true);
        assertNull(s.validate(new Object[]{repeat('X', 128)}));
        String err = s.validate(new Object[]{repeat('X', 129)});
        assertNotNull(err);
        assertTrue(err.contains("超长"), err);
        assertTrue(err.contains("gantryname"), err);
    }

    @Test
    void varcharCountsChineseCharacters() {
        // PostgreSQL varchar(n) 按字符计数；5 个汉字应允许进入 varchar(5)
        TableSchema s = schema("name", "character varying(5)", true);
        assertNull(s.validate(new Object[]{"吉安南收费"}));
    }

    @Test
    void textColumnHasNoLengthLimit() {
        TableSchema s = schema("raw", "text", true);
        assertNull(s.validate(new Object[]{repeat('Y', 4096)}));
    }

    private static String repeat(char c, int count) {
        char[] chars = new char[count];
        Arrays.fill(chars, c);
        return new String(chars);
    }

    // ---------- 混合列：返回首个错误且列序对齐 ----------

    @Test
    void multiColumnReturnsFirstErrorAligned() {
        List<TableSchema.Column> cols = Arrays.asList(
                new TableSchema.Column("big_id", "bigint", false),
                new TableSchema.Column("speed", "integer", true),
                new TableSchema.Column("toll", "numeric(12,2)", true));
        TableSchema s = TableSchema.of("s", "t", cols, "big_id");
        assertNull(s.validate(new Object[]{"123", 80, "10.5"}));
        String err = s.validate(new Object[]{"123", "oops", "10.5"});
        assertNotNull(err);
        assertTrue(err.contains("speed"));
        String err2 = s.validate(new Object[]{"xyz", 80, "10.5"});
        assertNotNull(err2);
        assertTrue(err2.contains("big_id"));
    }
}
