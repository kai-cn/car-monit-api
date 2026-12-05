/*
 * @description CdcMetrics 的纯函数单测：p99 计算、环形窗口与 Prometheus 文本格式。
 *              不连库、不起端口，保证在 CI 的 JDK 8 任务里也能跑。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.cdc;

import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class CdcMetricsTest {

    @Test
    void p99UsesNearestRank() {
        CdcMetrics metrics = new CdcMetrics("slot", "jdbc:postgresql://127.0.0.1:1/x", "u", "p");
        // 50 个样本：nearest-rank 的 p99 = ceil(49.5) = 第 50 个（最大值）；
        // 若实现写成 floor(49.5)-1 会得到第 49 个，这个用例能区分两种写法。
        for (int i = 1; i <= 50; i++) {
            metrics.recordPublished(i);
        }
        assertEquals(50L, metrics.lagP99());
    }

    @Test
    void p99IsMinusOneWhenNoSample() {
        CdcMetrics metrics = new CdcMetrics(null, "jdbc:postgresql://127.0.0.1:1/x", "u", "p");
        assertEquals(-1L, metrics.lagP99());
        assertTrue(metrics.text().contains("cdc_event_lag_ms_p99 -1"));
    }

    @Test
    void negativeLagIsNotSampled() {
        CdcMetrics metrics = new CdcMetrics(null, "jdbc:postgresql://127.0.0.1:1/x", "u", "p");
        metrics.recordPublished(-1L);
        assertEquals(-1L, metrics.lagP99());
    }

    @Test
    void ringBufferKeepsLatestWindow() {
        CdcMetrics metrics = new CdcMetrics(null, "jdbc:postgresql://127.0.0.1:1/x", "u", "p");
        // 3000 条 1ms 之后紧跟 1024 条 7ms：窗口应只剩这 1024 条，p99 必须是 7
        for (int i = 0; i < 3000; i++) {
            metrics.recordPublished(1L);
        }
        for (int i = 0; i < 1024; i++) {
            metrics.recordPublished(7L);
        }
        assertEquals(7L, metrics.lagP99());
    }

    @Test
    void textIsWellFormedPrometheus() {
        CdcMetrics metrics = new CdcMetrics("car_monit_search_sync_v2",
                "jdbc:postgresql://127.0.0.1:1/x", "u", "p");
        metrics.recordPublished(12L);
        metrics.recordFailed();
        metrics.recordDlq();
        String text = metrics.text();
        String[] lines = text.split("\n");
        String lastType = null;
        for (String line : lines) {
            if (line.startsWith("# TYPE ")) {
                lastType = line.split(" ")[2];
                continue;
            }
            if (line.startsWith("#") || line.trim().isEmpty()) {
                continue;
            }
            // 每个样本行必须是 "name[{label}] value"，且值可被 Double 解析
            assertTrue(line.matches("^[a-zA-Z_:][a-zA-Z0-9_:]*(\\{[^}]*\\})? -?[0-9]+(\\.[0-9]+)?$"),
                    "非法样本行: " + line);
            String name = line.split("[ {]")[0];
            assertTrue(lastType != null && name.equals(lastType), "样本 " + name + " 缺少对应的 TYPE 行");
            Double.parseDouble(line.substring(line.lastIndexOf(' ') + 1));
        }
        assertTrue(text.contains("cdc_published_total 1"));
        assertTrue(text.contains("cdc_failed_total 1"));
        assertTrue(text.contains("cdc_dlq_total 1"));
        // 采样线程未启动时槽指标应为 -1，而不是伪装成 0 积压
        assertTrue(text.contains("cdc_slot_unconfirmed_bytes{slot=\"car_monit_search_sync_v2\"} -1"));
    }

    @Test
    void noSlotSectionWhenSlotIsNull() {
        CdcMetrics metrics = new CdcMetrics(null, "jdbc:postgresql://127.0.0.1:1/x", "u", "p");
        assertFalse(metrics.text().contains("cdc_slot_unconfirmed_bytes"));
    }
}
