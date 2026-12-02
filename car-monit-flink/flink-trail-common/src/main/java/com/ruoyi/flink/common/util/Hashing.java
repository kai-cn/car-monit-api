/*
 * @description 稳定 ID 生成。轨迹 cid 必须可重放：Kafka 重放同一批流水时，若 cid 随机生成，
 *              GaussDB 中会出现同一行程的重复行。这里用「业务键 → 命名 UUID / MD5」保证幂等。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.util;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.UUID;

/**
 * 哈希与稳定 ID 工具。
 */
public final class Hashing {

    private Hashing() {
    }

    /** 32 位小写 MD5，用于 cid、去重指纹。 */
    public static String md5Hex(String input) {
        try {
            MessageDigest digest = MessageDigest.getInstance("MD5");
            byte[] bytes = digest.digest(input.getBytes(StandardCharsets.UTF_8));
            StringBuilder sb = new StringBuilder(bytes.length * 2);
            for (byte b : bytes) {
                sb.append(Character.forDigit((b >> 4) & 0xF, 16));
                sb.append(Character.forDigit(b & 0xF, 16));
            }
            return sb.toString();
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException("JDK 缺少 MD5 实现", e);
        }
    }

    /** 基于业务键生成稳定的 UUID（UUID v3 语义），保证重放一致。 */
    public static String stableUuid(String businessKey) {
        return UUID.nameUUIDFromBytes(businessKey.getBytes(StandardCharsets.UTF_8)).toString();
    }

    /** 轨迹唯一标识：车牌 + 首点 UUID，避免用时间做键导致补点后 cid 漂移。 */
    public static String trailCid(String plateKey, String firstPointUuid) {
        return md5Hex(plateKey + "|" + firstPointUuid);
    }
}
