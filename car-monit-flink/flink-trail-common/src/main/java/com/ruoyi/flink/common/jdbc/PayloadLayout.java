/*
 * @description 造数 payload 的列槽位布局。九张 ODS 表共有 467 列，若把列名硬编码成常量，
 *              任何 DDL 增列都会让槽位错位；而每行都做一次「列名 → 下标」的哈希查找又会
 *              在 2 亿行上放大成数亿次字符串比较。折中方案：按表维度维护一份
 *              「列名 → 槽位号」注册表，注册只发生一次（首次出现该列名时），
 *              热路径退化为 Object[] 下标访问。
 * @author deepseek-v4.1-flash
 * @date 2026-12-07
 */
package com.ruoyi.flink.common.jdbc;

import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

/**
 * 单表 payload 槽位注册表。
 *
 * <p>槽位按「首次写入顺序」分配，同一 JVM 内同一张表的分配结果稳定，
 * 因此生产者（{@code EventFactory}）与写入器（{@link TableSchema}）看到的下标一致。</p>
 */
public final class PayloadLayout {

    /**
     * 单表单行最大字段数。最宽的 {@code ods_lwzxsfsj_fee_records_01} 有 136 列，
     * 因此容量按最宽表取值并留出余量。payload 实例在造数热路径上复用，
     * 单实例占用 {@code 192 × 8B ≈ 1.5 KB}，不构成内存压力。
     */
    public static final int CAPACITY = 192;

    private static final ConcurrentHashMap<String, PayloadLayout> REGISTRY =
            new ConcurrentHashMap<String, PayloadLayout>();

    private final String table;
    private final String[] keys = new String[CAPACITY];
    /** 并发读、串行写：注册在 synchronized 块内完成，读取必须无锁且安全（造数多线程共享布局）。 */
    private final Map<String, Integer> slots = new java.util.concurrent.ConcurrentHashMap<String, Integer>(CAPACITY * 2);
    private int next;

    private PayloadLayout(String table) {
        this.table = table;
    }

    /** 取（或创建）某张表的布局。 */
    public static PayloadLayout of(String table) {
        PayloadLayout layout = REGISTRY.get(table);
        if (layout == null) {
            PayloadLayout created = new PayloadLayout(table);
            PayloadLayout existing = REGISTRY.putIfAbsent(table, created);
            layout = existing == null ? created : existing;
        }
        return layout;
    }

    /**
     * 列名 → 槽位；未注册返回 -1。
     *
     * <p>大小写不敏感：DDL 里 {@code dataSource}/{@code plateNo} 这类驼峰列名与模拟器
     * 侧写法必须能对上，否则该列会静默写成 NULL（旧实现靠 {@code equalsIgnoreCase}
     * 线性扫描兜底，新实现把这个语义下沉到注册表）。</p>
     */
    public int slotOf(String key) {
        // 快路径：绝大多数列名本身就是小写，直接命中，避免每次 toLowerCase 生成临时 String
        // （2 亿行 × 40 字段 = 80 亿次调用，实测这一条占造数 CPU 的 8%）。
        Integer slot = slots.get(key);
        if (slot != null) {
            return slot.intValue();
        }
        return slotOfSlow(key);
    }

    private synchronized int slotOfSlow(String key) {
        Integer slot = slots.get(key.toLowerCase(java.util.Locale.ROOT));
        return slot == null ? -1 : slot.intValue();
    }

    /** 注册（或复用）槽位。仅在首次写入某列时发生。 */
    public synchronized int register(String key) {
        String normalized = key.toLowerCase(java.util.Locale.ROOT);
        Integer slot = slots.get(normalized);
        if (slot != null) {
            return slot.intValue();
        }
        if (next >= CAPACITY) {
            throw new IllegalStateException("表 " + table + " 的 payload 字段数超过 " + CAPACITY
                    + "，请调大 PayloadLayout.CAPACITY");
        }
        int assigned = next++;
        keys[assigned] = key;
        slots.put(normalized, assigned);
        return assigned;
    }

    /** 槽位 → 列名。 */
    public String keyOf(int slot) {
        return slot >= 0 && slot < CAPACITY ? keys[slot] : null;
    }

    public String getTable() {
        return table;
    }
}
