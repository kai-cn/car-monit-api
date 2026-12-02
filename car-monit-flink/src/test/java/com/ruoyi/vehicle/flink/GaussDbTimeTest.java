package com.ruoyi.vehicle.flink;

import org.junit.jupiter.api.Test;
import java.time.Instant;
import static org.junit.jupiter.api.Assertions.*;

class GaussDbTimeTest {
    @Test
    void offsetAndLocalTimestampsResolveToTheSameBusinessInstant() {
        Instant expected = Instant.parse("2026-12-02T02:00:00Z");
        assertEquals(expected, GaussDbTime.timestamp("2026-12-02T10:00:00+08:00").toInstant());
        assertEquals(expected, GaussDbTime.timestamp("2026-12-02 10:00:00").toInstant());
        assertEquals(expected, GaussDbTime.timestamp("2026-12-02T02:00:00Z").toInstant());
    }

    @Test
    void jdbcCalendarAlwaysUsesAsiaShanghaiIndependentOfHostTimezone() {
        assertEquals("Asia/Shanghai", GaussDbTime.businessCalendar().getTimeZone().getID());
    }

    @Test
    void epochMillisecondsRemainAnAbsoluteInstant() {
        long epoch = 1796176800000L;
        assertEquals(Instant.ofEpochMilli(epoch), GaussDbTime.timestamp(epoch).toInstant());
    }
}
