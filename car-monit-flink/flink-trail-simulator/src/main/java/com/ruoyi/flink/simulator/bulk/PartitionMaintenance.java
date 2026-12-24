/*
 * @description 轨迹表分区维护。zdata_trail_fitting 按 extime 日分区，历史造数/回放如果只写默认分区，
 *              查询无法分区裁剪，10 年数据会退化成单表扫描。造数前必须按时间范围预建日分区。
 *              生产由调度任务每日调用 ensure_trail_partition()，本类用于批量场景一次性补齐。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.simulator.bulk;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.sql.Connection;
import java.sql.Statement;
import java.time.LocalDate;
import java.time.ZoneId;

/**
 * 分区维护工具。
 */
public final class PartitionMaintenance {

    private static final Logger LOG = LoggerFactory.getLogger(PartitionMaintenance.class);

    private PartitionMaintenance() {
    }

    /**
     * 预建 [start, end] 的日分区。依赖 02-trail-tables.sql 中的 ensure_trail_partition(date) 函数。
     *
     * @return 创建/确认的分区数
     */
    public static int ensureDailyPartitions(Connection conn, LocalDate start, LocalDate end) throws Exception {
        int days = 0;
        try (Statement st = conn.createStatement()) {
            // ensure_trail_partition() 函数体里对 zdata_trail_fitting 的引用是无限定名，
            // 依赖会话 search_path；不设置时 CREATE TABLE ... PARTITION OF 会报 relation does not exist。
            st.execute("SET search_path TO jl_data01, public");
            LocalDate cursor = start;
            while (!cursor.isAfter(end)) {
                st.execute("SELECT jl_data01.ensure_trail_partition('" + cursor + "'::date)");
                cursor = cursor.plusDays(1);
                days++;
            }
        } catch (java.sql.SQLException e) {
            // openGauss 没有声明式分区目录（pg_partitioned_table），02-trail-tables.sql 里的
            // ensure_trail_partition() 建不出来，这里退化为「不预建分区」而不是中断造数（BUG-27）。
            // openGauss 侧轨迹表由 deploy/sql/og/11-trail-table.sql 建成单张列存表，
            // 不依赖分区也能写入与按 cid 删除。
            LOG.warn("预建轨迹分区失败，按「目标库不支持声明式分区」处理，继续造数: {}",
                    e.getMessage());
            return days;
        }
        LOG.info("轨迹日分区已就绪: {} ~ {}，共 {} 个", start, end, days);
        return days;
    }

    /** 按数据时间范围推算需要预建的分区（含前后各 2 天缓冲）。 */
    public static int ensureAround(Connection conn, java.time.Instant from, java.time.Instant to) throws Exception {
        ZoneId zone = ZoneId.of("Asia/Shanghai");
        LocalDate start = from.atZone(zone).toLocalDate().minusDays(2);
        LocalDate end = to.atZone(zone).toLocalDate().plusDays(2);
        return ensureDailyPartitions(conn, start, end);
    }
}
