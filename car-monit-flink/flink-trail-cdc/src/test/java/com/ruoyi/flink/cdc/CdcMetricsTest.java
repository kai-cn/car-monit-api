/*
 * @description CdcMetrics 的纯函数单测：p99 计算与 Prometheus 文本输出。
 *              不连库、不起端口，保证在 CI 的 JDK 8 任务里也能跑。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.cdc;

import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

class CdcMetricsTest {

    @Test
    void p99UsesNearestRankNotMax() {
        CdcMetrics metrics = new CdcMetrics("slot", "jdbc:postgresql://127.0.0.1:1/x", "u", "p");
        for (int i = 1; i <= 100; i++) {
            metrics.recordPublished(i);
        }
        // 100 个样本的 p99 = 第 99 个（1..100 升序），不是 100
        assertEquals(99L, metrics.lagP99());
    }

    @Test
    void p99IsMinusOneWhenNoSample() {
        CdcMetrics metrics = new CdcMetrics(null, "jdbc:postgresql://127.0.0.1:1/x", "u", "p");
        assertEquals(-1L, metrics.lagP99());
        assertEquals(-1L, metrics.text().contains("cdc_event_lag_ms_p99 -1") ? -1L : 0L);
    }

    @Test
    void windowKeepsOnlyLatestSamples() {
        CdcMetrics metrics = new CdcMetrics(null, "jdbc:postgresql://127.0.0.1:1/x", "u", "p");
        // 先灌 2000 个 1ms，再灌 100 个 500ms：窗口 1024，p99 应落在 500ms 区间
        for (int i = 0; i < 2000; i++) {
            metrics.recordPublished(1L);
        }
        for (int i = 0; i < 100; i++) {
            metrics.recordPublished(500L);
        }
        assertEquals(500L, metrics.lagP99());
    }

    @Test
    void textContainsCountersAndSlotMetrics() {
        CdcMetrics metrics = new CdcMetrics("car_monit_search_sync_v2",
                "jdbc:postgresql://127.0.0.1:1/x", "u", "p");
        metrics.recordPublished(12L);
        metrics.recordFailed();
        metrics.recordDlq();
        String text = metrics.text();
        assertTrue(text.contains("cdc_published_total 1"));
        assertTrue(text.contains("cdc_failed_total 1"));
        assertTrue(text.contains("cdc_dlq_total 1"));
        assertTrue(text.contains("cdc_slot_unconfirmed_bytes{slot=\"car_monit_search_sync_v2\"}"));
        // 采样线程未启动时槽指标应为 -1，而不是伪装成 0 积压
        assertTrue(text.contains("cdc_slot_unconfirmed_bytes{slot=\"car_monit_search_sync_v2\"} -1"));
    }

    @Test
    void noSlotSectionWhenSlotIsNull() {
        CdcMetrics metrics = new CdcMetrics(null, "jdbc:postgresql://127.0.0.1:1/x", "u", "p");
        assertTrue(!metrics.text().contains("cdc_slot_unconfirmed_bytes"));
    }
}
