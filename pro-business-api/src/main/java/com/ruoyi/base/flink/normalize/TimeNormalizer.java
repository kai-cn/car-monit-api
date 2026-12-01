package com.ruoyi.base.flink.normalize;

import java.time.Instant;
import java.time.LocalDateTime;
import java.time.OffsetDateTime;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.util.Date;

/** 多格式事件时间解析，统一为 epoch millis。 */
public final class TimeNormalizer {

    private static final ZoneId CST = ZoneId.of("Asia/Shanghai");
    private static final DateTimeFormatter[] LOCAL_FORMATS = new DateTimeFormatter[]{
            DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss"),
            DateTimeFormatter.ofPattern("yyyy/MM/dd HH:mm:ss"),
            DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss"),
            DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss.SSS"),
            DateTimeFormatter.ofPattern("yyyyMMddHHmmss")
    };

    private TimeNormalizer() {
    }

    public static long toEpochMillis(Object value) {
        if (value == null) {
            throw new IllegalArgumentException("事件时间为空");
        }
        if (value instanceof Number) {
            return normalizeEpoch(((Number) value).longValue());
        }
        if (value instanceof Date) {
            return ((Date) value).getTime();
        }
        if (value instanceof Instant) {
            return ((Instant) value).toEpochMilli();
        }
        String text = String.valueOf(value).trim();
        if (text.isEmpty()) {
            throw new IllegalArgumentException("事件时间为空");
        }
        if (text.matches("\\d{10,13}")) {
            return normalizeEpoch(Long.parseLong(text));
        }
        try {
            return OffsetDateTime.parse(text).toInstant().toEpochMilli();
        } catch (Exception ignored) {
            // 尝试本地时间格式
        }
        for (DateTimeFormatter formatter : LOCAL_FORMATS) {
            try {
                return LocalDateTime.parse(text, formatter).atZone(CST).toInstant().toEpochMilli();
            } catch (Exception ignored) {
                // 继续尝试
            }
        }
        throw new IllegalArgumentException("无法解析事件时间: " + text);
    }

    private static long normalizeEpoch(long value) {
        if (value <= 0) {
            throw new IllegalArgumentException("事件时间非法: " + value);
        }
        // 10 位为秒，13 位为毫秒
        return value < 100_000_000_000L ? value * 1000L : value;
    }
}
