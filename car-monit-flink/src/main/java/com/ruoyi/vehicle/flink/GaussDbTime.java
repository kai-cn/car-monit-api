package com.ruoyi.vehicle.flink;

import java.sql.PreparedStatement;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Instant;
import java.time.LocalDateTime;
import java.time.OffsetDateTime;
import java.time.ZoneId;
import java.util.Calendar;
import java.util.TimeZone;

/** Converts source event times to the business-local timestamp convention used by openGauss. */
public final class GaussDbTime {
    public static final ZoneId BUSINESS_ZONE = ZoneId.of("Asia/Shanghai");
    private GaussDbTime() { }

    public static Timestamp timestamp(String value) {
        if (value == null || value.trim().isEmpty()) return null;
        try { return Timestamp.from(Instant.parse(value)); } catch (Exception ignored) { }
        try { return Timestamp.from(OffsetDateTime.parse(value).toInstant()); } catch (Exception ignored) { }
        try {
            return Timestamp.from(LocalDateTime.parse(value.replace(' ', 'T')).atZone(BUSINESS_ZONE).toInstant());
        } catch (Exception ignored) { }
        throw new IllegalArgumentException("Unsupported timestamp value: " + value);
    }

    public static Timestamp timestamp(long epochMillis) {
        return Timestamp.from(Instant.ofEpochMilli(epochMillis));
    }

    public static Calendar businessCalendar() {
        return Calendar.getInstance(TimeZone.getTimeZone(BUSINESS_ZONE));
    }

    public static void setTimestamp(PreparedStatement statement, int index, Timestamp value) throws SQLException {
        if (value == null) statement.setTimestamp(index, null, businessCalendar());
        else statement.setTimestamp(index, value, businessCalendar());
    }
}
