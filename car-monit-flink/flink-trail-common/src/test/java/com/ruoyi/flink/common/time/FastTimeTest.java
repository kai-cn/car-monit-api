/*
 * @description 快速时间格式化与 DateTimeFormatter 的等价性验证。
 *              造数器把 formatDbTime 换成 FastTime 后，输出必须逐字节一致；
 *              一旦不等价，落库时间就会整体偏移（8 小时或 1 天），是最难排查的一类缺陷。
 * @author deepseek-v4.1-flash
 * @date 2026-12-07
 */
package com.ruoyi.flink.common.time;

import org.junit.jupiter.api.Test;

import java.time.Instant;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.util.Random;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;

/**
 * {@link FastTime} 单测。
 */
class FastTimeTest {

    private static final DateTimeFormatter DB =
            DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss").withZone(ZoneId.of("Asia/Shanghai"));
    private static final DateTimeFormatter POINT =
            DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSSXXX").withZone(ZoneId.of("Asia/Shanghai"));

    @Test
    public void dbTimeMatchesJdkFormatter() {
        Random random = new Random(20261207L);
        for (int i = 0; i < 20000; i++) {
            long epochSecond = 1_700_000_000L + (long) (random.nextDouble() * 100_000_000L);
            String expected = DB.format(Instant.ofEpochSecond(epochSecond));
            assertEquals(expected, FastTime.dbTime(epochSecond), "epochSecond=" + epochSecond);
            assertEquals(expected, FastTime.dbTime(Instant.ofEpochSecond(epochSecond)));
        }
    }

    @Test
    public void pointTimeMatchesJdkFormatter() {
        Random random = new Random(20261208L);
        for (int i = 0; i < 20000; i++) {
            long epochMilli = 1_700_000_000_000L + (long) (random.nextDouble() * 100_000_000_000L);
            String expected = POINT.format(Instant.ofEpochMilli(epochMilli));
            assertEquals(expected, FastTime.pointTime(Instant.ofEpochMilli(epochMilli)), "epochMilli=" + epochMilli);
        }
    }

    @Test
    public void handlesDayAndMonthBoundaries() {
        String[] samples = {
                "2026-01-01 00:00:00", "2026-02-28 23:59:59", "2024-02-29 12:00:00",
                "2026-12-31 23:59:59", "2026-06-30 00:00:01", "2026-07-01 00:00:00"};
        for (String sample : samples) {
            LocalDateTime local = LocalDateTime.parse(sample.replace(' ', 'T'));
            long epochSecond = local.atZone(ZoneId.of("Asia/Shanghai")).toEpochSecond();
            assertEquals(sample, FastTime.dbTime(epochSecond));
        }
    }

    @Test
    public void nullSafe() {
        assertNull(FastTime.dbTime((Instant) null));
        assertNull(FastTime.pointTime(null));
    }

    @Test
    public void millisecondPadding() {
        // 毫秒必须补零到 3 位，否则 10:05:45.007 会被写成 .7
        Instant instant = Instant.parse("2026-12-07T02:05:45.007Z");
        assertEquals("2026-12-07T10:05:45.007+08:00", FastTime.pointTime(instant));
        assertEquals("2026-12-07T10:05:45.070+08:00",
                FastTime.pointTime(Instant.parse("2026-12-07T02:05:45.070Z")));
    }

    @Test
    public void hourBatchMatchesJdkFormatter() {
        Random random = new Random(20261209L);
        for (int i = 0; i < 20000; i++) {
            long epochSecond = 1_700_000_000L + (long) (random.nextDouble() * 100_000_000L);
            String db = DB.format(Instant.ofEpochSecond(epochSecond));
            String expected = db.substring(0, 4) + db.substring(5, 7) + db.substring(8, 10)
                    + db.substring(11, 13);
            assertEquals(expected, FastTime.hourBatch(epochSecond), "epochSecond=" + epochSecond);
        }
    }
}
