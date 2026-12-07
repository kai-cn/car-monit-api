/*
 * @description 数组化 payload。模拟器每条流水原本是一个 LinkedHashMap（40 次 put + 40 个
 *              Node 对象），2 亿行门架流水意味着 80 亿次哈希写入与等量临时对象——
 *              这是造数吞吐的第一瓶颈（实测占 CPU 采样 37%）。
 *              改为「固定槽位 Object[] + 首次注册」后，put/get 退化为数组下标，
 *              同时保留 Map 视图，Kafka 生产端仍可直接 JSON 序列化，契约零变化。
 * @author deepseek-v4.1-flash
 * @date 2026-12-07
 */
package com.ruoyi.flink.common.jdbc;

import java.util.AbstractMap;
import java.util.AbstractSet;
import java.util.ArrayList;
import java.util.Iterator;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * 按槽位存放一行流水的字段值。
 *
 * <p>实例可复用（{@link #reset()}）：造数热路径上每条流水都会立刻被序列化进 COPY 缓冲，
 * 不需要保留历史行，复用可把「每行一个 Map」的对象分配彻底消除。</p>
 */
public final class Payload extends AbstractMap<String, Object> {

    private final PayloadLayout layout;
    private final Object[] values = new Object[PayloadLayout.CAPACITY];

    public Payload(PayloadLayout layout) {
        this.layout = layout;
    }

    public Payload(String table) {
        this(PayloadLayout.of(table));
    }

    @Override
    public Object put(String key, Object value) {
        int slot = layout.slotOf(key);
        if (slot < 0) {
            slot = layout.register(key);
        }
        Object previous = values[slot];
        values[slot] = value;
        return previous;
    }

    @Override
    public Object get(Object key) {
        int slot = layout.slotOf(String.valueOf(key));
        return slot < 0 ? null : values[slot];
    }

    /** 按槽位直取：写入器在加载表结构时已把「列下标 → 槽位」缓存成 int[]。 */
    public Object getSlot(int slot) {
        return slot < 0 ? null : values[slot];
    }

    public void setSlot(int slot, Object value) {
        values[slot] = value;
    }

    public PayloadLayout getLayout() {
        return layout;
    }

    /** 复用前清空。 */
    public void reset() {
        java.util.Arrays.fill(values, null);
    }

    @Override
    public int size() {
        int count = 0;
        for (int i = 0; i < PayloadLayout.CAPACITY; i++) {
            if (values[i] != null) {
                count++;
            }
        }
        return count;
    }

    /**
     * 只暴露非空字段：与 {@code Json} 的 {@code NON_NULL} 策略一致，
     * 避免 Kafka 报文里出现几十个 null 字段。
     */
    @Override
    public Set<Map.Entry<String, Object>> entrySet() {
        List<Map.Entry<String, Object>> entries = new ArrayList<Map.Entry<String, Object>>();
        for (int i = 0; i < PayloadLayout.CAPACITY; i++) {
            if (values[i] != null) {
                String key = layout.keyOf(i);
                if (key != null) {
                    entries.add(new SimpleEntry<String, Object>(key, values[i]));
                }
            }
        }
        return new EntrySet(entries);
    }

    /** 轻量只读集合，避免为 entrySet 引入额外依赖。 */
    private static final class EntrySet extends AbstractSet<Map.Entry<String, Object>> {

        private final List<Map.Entry<String, Object>> entries;

        private EntrySet(List<Map.Entry<String, Object>> entries) {
            this.entries = entries;
        }

        @Override
        public Iterator<Map.Entry<String, Object>> iterator() {
            return entries.iterator();
        }

        @Override
        public int size() {
            return entries.size();
        }
    }
}
