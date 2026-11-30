package com.ruoyi.base.flink.normalize;

import java.time.Instant;
import java.time.LocalDateTime;
import java.time.OffsetDateTime;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.time.format.DateTimeFormatterBuilder;
import java.time.format.DateTimeParseException;
import java.time.temporal.ChronoField;
import java.util.Arrays;
import java.util.List;

/**
 * 业务时间解析：兼容 epoch 秒/毫秒、Unix 数字字符串、ISO 带偏移、无时区时间串。
 *
 * <p>无时区时间一律按 Asia/Shanghai 解释；解析失败返回 -1，由调用方写 DLQ，
 * 不允许用处理时间冒充业务时间参与轨迹排序。</p>
 */
public final class TimeNormalizer {

    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");

    private static final List<DateTimeFormatter> LOCAL_FORMATTERS = Arrays.asList(
            DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss"),
            DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss.SSS"),
            DateTimeFormatter.ofPattern("yyyy/MM/dd HH:mm:ss"),
            DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss"),
            DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSS"),
            new DateTimeFormatterBuilder()
                    .appendPattern("yyyyMMddHHmmss")
                    .parseDefaulting(ChronoField.MILLI_OF_SECOND, 0)
                    .toFormatter()
    );

    private TimeNormalizer() {
    }

    public static long parse(Object value) {
        if (value == null) {
            return -1L;
        }
        if (value instanceof Number) {
            return normalizeEpoch(((Number) value).longValue());
        }
        String text = String.valueOf(value).trim();
        if (text.isEmpty()) {
            return -1L;
        }
        if (isNumeric(text)) {
            try {
                return normalizeEpoch(Long.parseLong(text));
            } catch (NumberFormatException e) {
                return -1L;
            }
        }
        try {
            return OffsetDateTime.parse(text).toInstant().toEpochMilli();
        } catch (DateTimeParseException ignore) {
            // 继续尝试无时区格式
        }
        try {
            return Instant.parse(text).toEpochMilli();
        } catch (DateTimeParseException ignore) {
            // 继续尝试无时区格式
        }
        for (DateTimeFormatter formatter : LOCAL_FORMATTERS) {
            try {
                return LocalDateTime.parse(text, formatter).atZone(ZONE).toInstant().toEpochMilli();
            } catch (DateTimeParseException ignore) {
                // next
            }
        }
        return -1L;
    }

    /**
     * epoch 归一化：小于 1e12 视为秒，大于等于视为毫秒。
     * 17 位以上按微秒/纳秒兜底，避免 IoTDA 不同厂商精度差异。
     */
    static long normalizeEpoch(long value) {
        if (value <= 0) {
            return -1L;
        }
        if (value < 100_000_000_000L) {
            // 秒（1e11 以下）
            return value * 1000L;
        }
        if (value < 100_000_000_000_000L) {
            // 毫秒
            return value;
        }
        if (value < 100_000_000_000_000_000L) {
            // 微秒
            return value / 1000L;
        }
        // 纳秒
        return value / 1_000_000L;
    }

    private static boolean isNumeric(String text) {
        for (int i = 0; i < text.length(); i++) {
            if (!Character.isDigit(text.charAt(i))) {
                return false;
            }
        }
        return true;
    }
}
