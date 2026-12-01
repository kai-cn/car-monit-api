package com.ruoyi.base.flink.normalize;

import org.junit.jupiter.api.Test;

import java.time.LocalDateTime;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

class NormalizeTest {

    @Test
    void plateNormalization() {
        assertEquals("赣A12345", PlateNormalizer.normalize(" 赣A·12345 "));
        assertEquals("粤B88888", PlateNormalizer.normalize("粤b-88888"));
    }

    @Test
    void epochMillisAndSeconds() {
        assertEquals(1_700_000_000_000L, TimeNormalizer.toEpochMillis(1_700_000_000_000L));
        assertEquals(1_700_000_000_000L, TimeNormalizer.toEpochMillis("1700000000"));
        assertEquals(1_700_000_000_000L, TimeNormalizer.toEpochMillis("1700000000000"));
    }

    @Test
    void isoAndLocalTime() {
        assertEquals(1_700_000_000_000L,
                TimeNormalizer.toEpochMillis("2023-11-14T22:13:20Z"));
        String local = "2023-11-15 06:13:20";
        long expected = LocalDateTime.parse(local, DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss"))
                .atZone(ZoneId.of("Asia/Shanghai")).toInstant().toEpochMilli();
        assertEquals(expected, TimeNormalizer.toEpochMillis(local));
    }

    @Test
    void invalidTimeRejected() {
        assertThrows(IllegalArgumentException.class, () -> TimeNormalizer.toEpochMillis("not-a-time"));
        assertThrows(IllegalArgumentException.class, () -> TimeNormalizer.toEpochMillis(null));
    }
}
