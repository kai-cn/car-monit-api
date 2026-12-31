/*
 * @description 时间语义工具。全链路统一使用 Asia/Shanghai 解释数据库中的无时区 timestamp，
 *              内部计算统一用 java.time.Instant，避免 Flink 作业运行在 UTC 容器时出现 8 小时偏移。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.time;

import java.sql.Timestamp;
import java.time.Instant;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.time.format.DateTimeParseException;

/**
 * 时间解析/格式化工具。
 */
public final class TimeSupport {

    /** 业务时区：所有无时区 timestamp 都按此时区解释。 */
    public static final ZoneId BUSINESS_ZONE = ZoneId.of("Asia/Shanghai");

    /** 轨迹点 JSON 中的时间格式，与现网样本 {@code 2025-10-01T10:05:45.000+08:00} 一致。 */
    private static final DateTimeFormatter POINT_TIME =
            DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSSXXX").withZone(BUSINESS_ZONE);

    private static final DateTimeFormatter DB_TIME =
            DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss").withZone(BUSINESS_ZONE);

    private static final DateTimeFormatter DB_TIME_LOCAL =
            DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss");
    private static final DateTimeFormatter DB_TIME_MILLIS_LOCAL =
            DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss.SSS");

    private static final DateTimeFormatter LOCAL_SPACE_FLEX = new java.time.format.DateTimeFormatterBuilder()
            .appendPattern("yyyy-MM-dd HH:mm:ss")
            .appendFraction(java.time.temporal.ChronoField.NANO_OF_SECOND, 0, 9, true)
            .toFormatter();
    private static final DateTimeFormatter LOCAL_T_FLEX = new java.time.format.DateTimeFormatterBuilder()
            .appendPattern("yyyy-MM-dd'T'HH:mm:ss")
            .appendFraction(java.time.temporal.ChronoField.NANO_OF_SECOND, 0, 9, true)
            .toFormatter();

    private TimeSupport() {
    }

    /**
     * 解析多种来源的时间字符串：ISO-8601（带/不带时区）、{@code yyyy-MM-dd HH:mm:ss}、
     * 以及纯 Unix 秒。无法解析返回 {@code null}，由调用方决定进 DLQ 还是标记质量位。
     */
    public static Instant parse(String raw) {
        if (raw == null) {
            return null;
        }
        String text = raw.trim();
        if (text.isEmpty()) {
            return null;
        }
        if (isFixedDigits(text, 10)) {
            return Instant.ofEpochSecond(Long.parseLong(text));
        }
        if (isFixedDigits(text, 13)) {
            return Instant.ofEpochMilli(Long.parseLong(text));
        }
        int len = text.length();
        if (len >= 19 && text.charAt(4) == '-' && text.charAt(7) == '-') {
            char sep = text.charAt(10);
            if (sep == ' ' || sep == 'T') {
                // 按字符位置直判是否带时区后缀（Z / +HH:MM / -HH:MM），避免每次靠 DateTimeParseException 回退。
                // 异常栈构造在百万级吞吐下占 CPU 极高，合法格式一律零异常走专属分支。
                boolean hasOffset = text.charAt(len - 1) == 'Z' || text.charAt(len - 1) == 'z'
                        || text.indexOf('+', 19) > 0 || text.indexOf('-', 19) > 0;
                try {
                    if (hasOffset) {
                        return java.time.OffsetDateTime.parse(text, DateTimeFormatter.ISO_OFFSET_DATE_TIME).toInstant();
                    }
                    LocalDateTime ldt = LocalDateTime.parse(text, sep == ' ' ? LOCAL_SPACE_FLEX : LOCAL_T_FLEX);
                    return ldt.atZone(BUSINESS_ZONE).toInstant();
                } catch (DateTimeParseException ignored) {
                    return null;
                }
            }
        }
        try {
            return Instant.parse(text);
        } catch (DateTimeParseException ignored) {
            return null;
        }
    }

    /** 固定长度纯数字判断：避免 String.matches 每次现场编译正则 Pattern。 */
    private static boolean isFixedDigits(String text, int len) {
        if (text.length() != len) {
            return false;
        }
        for (int i = 0; i < len; i++) {
            char c = text.charAt(i);
            if (c < '0' || c > '9') {
                return false;
            }
        }
        return true;
    }

    public static Instant fromEpochSecond(long seconds) {
        return Instant.ofEpochSecond(seconds);
    }

    /**
     * 格式化为轨迹点契约时间（带 +08:00 偏移）。
     *
     * <p>必须容忍 null：轨迹的入口/出口时间在「只有门架证据、没有入口流水」时本来就为空
     * （见 BUG-05）。旧实现直接 {@code POINT_TIME.format(null)}，抛
     * {@code NullPointerException: temporal}，而调用点 {@code RedisLiveTrailSink:86}
     * 在 try/catch 之外，一条无入口的轨迹就能把整个 Flink 作业打成 FAILED（实测 BUG-09）。</p>
     */
    public static String formatPointTime(Instant instant) {
        return instant == null ? null : POINT_TIME.format(instant);
    }

    /** 格式化为数据库 timestamp 字符串（无时区）。 */
    public static String formatDbTime(Instant instant) {
        return instant == null ? null : DB_TIME.format(instant);
    }

    public static Timestamp toTimestamp(Instant instant) {
        return instant == null ? null : Timestamp.from(instant);
    }

    public static Instant toInstant(Timestamp timestamp) {
        return timestamp == null ? null : timestamp.toInstant();
    }
}
