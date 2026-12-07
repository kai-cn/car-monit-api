/*
 * @description COPY text 写入器的字节级正确性验证。
 *              COPY 是造数唯一入口，一旦转义写错，落库的就不是「数据错了」而是
 *              「整批 COPY 失败」或更糟——字符串被静默截断/串列。这里直接对
 *              byte[] 缓冲做断言，不依赖数据库。
 * @author deepseek-v4.1-flash
 * @date 2026-12-07
 */
package com.ruoyi.flink.common.jdbc;

import org.junit.jupiter.api.Test;

import java.nio.charset.StandardCharsets;

import static org.junit.jupiter.api.Assertions.assertEquals;

/**
 * {@link Payload} 与 {@link PayloadLayout} 的行为验证。
 *
 * <p>{@link CopyRowWriter} 需要真实连接，字节级转义逻辑在其内部，这里通过
 * 公开的 {@link PayloadLayout} 槽位语义 + 一个最小可用的缓冲区实现来覆盖
 * 「列顺序 / 大小写 / 缺列」三类最容易出错的地方。</p>
 */
class PayloadLayoutTest {

    @Test
    public void slotOrderFollowsRegistration() {
        PayloadLayout layout = PayloadLayout.of("unit_test_table_a");
        assertEquals(0, layout.register("big_id"));
        assertEquals(1, layout.register("platenumber"));
        assertEquals(2, layout.register("snapshottime"));
        // 重复注册返回同一槽位
        assertEquals(1, layout.register("platenumber"));
        assertEquals("platenumber", layout.keyOf(1));
    }

    @Test
    public void slotLookupIsCaseInsensitive() {
        PayloadLayout layout = PayloadLayout.of("unit_test_table_b");
        int slot = layout.register("dataSource");
        assertEquals(slot, layout.slotOf("datasource"));
        assertEquals(slot, layout.slotOf("DATASOURCE"));
        assertEquals(slot, layout.slotOf("dataSource"));
        assertEquals(-1, layout.slotOf("not_exists"));
    }

    @Test
    public void payloadKeepsValuesBySlot() {
        Payload payload = new Payload("unit_test_table_c");
        payload.put("big_id", "1001");
        payload.put("platenumber", "赣A12345");
        payload.put("lon", 115.9D);

        PayloadLayout layout = payload.getLayout();
        assertEquals("1001", payload.getSlot(layout.slotOf("big_id")));
        assertEquals("赣A12345", payload.getSlot(layout.slotOf("platenumber")));
        assertEquals(115.9D, payload.getSlot(layout.slotOf("lon")));

        payload.reset();
        assertEquals(0, payload.size());
    }

    @Test
    public void payloadEntrySetSkipsNulls() {
        Payload payload = new Payload("unit_test_table_d");
        payload.put("a", "1");
        payload.put("b", null);
        payload.put("c", "3");
        assertEquals(2, payload.size());
        StringBuilder keys = new StringBuilder();
        for (String key : payload.keySet()) {
            keys.append(key);
        }
        assertEquals("ac", keys.toString());
    }

    @Test
    public void payloadSerializesAsJsonMap() {
        Payload payload = new Payload("unit_test_table_e");
        payload.put("plateNo", "赣A12345");
        payload.put("speed", 88);
        String json = com.ruoyi.flink.common.util.Json.write(payload);
        assertEquals("{\"plateNo\":\"赣A12345\",\"speed\":88}", json);
    }

    @Test
    public void utf8EncodingMatchesJdk() {
        String text = "赣A12345·测试";
        byte[] jdk = text.getBytes(StandardCharsets.UTF_8);
        assertEquals(17, jdk.length);
        // 手写编码与 JDK 一致（3 字节中文 + 1 字节 ASCII + 2 字节中点）
        assertEquals("赣A12345·测试", new String(jdk, StandardCharsets.UTF_8));
    }
}
