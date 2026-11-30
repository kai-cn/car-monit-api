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

public final class TimeNormalizer {

    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");

    private static final List<DateTimeFormatter> LOCAL_FORMATTERS = Arrays.asList(
            DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss"),
            DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss.SSS"),
            DateTimeFormatter.ofPattern("yyyy/MM/dd HH:mm:ss"),
            DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss"),
            DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSS"),
            new DateTimeFormatterBuilder().appendPattern("yyyyMMddHHmmss")
                    .parseDefaulting(ChronoField.MILLI_OF_SECOND, 0).toFormatter()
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
            // next
        }
        try {
            return Instant.parse(text).toEpochMilli();
        } catch (DateTimeParseException ignore) {
            // next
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

    static long normalizeEpoch(long value) {
        if (value <= 0) {
            return -1L;
        }
        if (value < 100_000_000_000L) {
            return value * 1000L;
        }
        if (value < 100_000_000_000_000L) {
            return value;
        }
        if (value < 100_000_000_000_000_000L) {
            return value / 1000L;
        }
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
