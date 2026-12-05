/*
 * @description Outbox 幂等键：cid + 业务时间 + 操作 + payload 摘要。
 *              不能用「cid:点数」之类的弱键——轨迹改写可能不改点数，会命中
 *              ON CONFLICT DO NOTHING 被静默吞掉（v0.3 评审 B2）。
 *              同一行同一操作重复写入时键相同（天然幂等），内容变了键就变（不会误吞）。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.common.cdc;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;

/**
 * 幂等键生成器（无状态）。
 */
public final class OutboxEventId {

    private OutboxEventId() {
    }

    /**
     * @param cid     轨迹主键
     * @param millis  业务时间 epoch millis
     * @param op      I/U/D
     * @param payload 事件负载（DELETE 传 null）
     * @return 长度受控（cid ≤64 时 <96）的幂等键
     */
    public static String of(String cid, long millis, String op, String payload) {
        String seed = cid + "|" + millis + "|" + op + "|" + (payload == null ? "" : payload);
        try {
            byte[] hash = MessageDigest.getInstance("SHA-256").digest(seed.getBytes(StandardCharsets.UTF_8));
            StringBuilder suffix = new StringBuilder(8);
            for (int i = 0; i < 4; i++) {
                suffix.append(String.format("%02x", hash[i]));
            }
            return cid + ":" + millis + ":" + op + ":" + suffix;
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException("SHA-256 不可用", e);
        }
    }
}
