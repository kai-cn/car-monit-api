/*
 * @description 轨迹表分区维护。zdata_trail_fitting 按 extime 月分区（原日分区改造于 2026-12-26），
 *              历史造数/回放如果只写默认分区，查询无法分区裁剪，10 年数据会退化成单表扫描。
 *              造数前必须按时间范围预建月分区；生产调度仍可调用 ensure_trail_partition(date)，
 *              该函数已路由到 ensure_trail_partition_month(date)。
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
     * 预建 [start, end] 覆盖到的全部月分区。依赖 02-trail-tables.sql 中的
     * ensure_trail_partition_month(date) 函数（幂等）。
     *
     * @return 创建/确认的月分区数
     */
    public static int ensureMonthlyPartitions(Connection conn, LocalDate start, LocalDate end) throws Exception {
        LocalDate cursor = dateTruncMonth(start);
        LocalDate last = dateTruncMonth(end);
        int months = 0;
        try (Statement st = conn.createStatement()) {
            st.execute("SET search_path TO jl_data01, public");
            while (!cursor.isAfter(last)) {
                st.execute("SELECT jl_data01.ensure_trail_partition_month('" + cursor + "'::date)");
                cursor = cursor.plusMonths(1);
                months++;
            }
        } catch (java.sql.SQLException e) {
            // openGauss 没有声明式分区目录（pg_partitioned_table），02-trail-tables.sql 里的
            // ensure_trail_partition_month() 建不出来，这里退化为「不预建分区」而不是中断造数（BUG-27）。
            // openGauss 侧轨迹表由 deploy/sql/og/11-trail-table.sql 建成单张列存表，
            // 不依赖分区也能写入与按 cid 删除。
            LOG.warn("预建轨迹分区失败，按「目标库不支持声明式分区」处理，继续造数: {}",
                    e.getMessage());
            return months;
        }
        LOG.info("轨迹月分区已就绪: {} ~ {}，共 {} 个", dateTruncMonth(start), last, months);
        return months;
    }

    /** 兼容旧调用名：语义已切换为按月分区。 */
    public static int ensureDailyPartitions(Connection conn, LocalDate start, LocalDate end) throws Exception {
        return ensureMonthlyPartitions(conn, start, end);
    }

    private static LocalDate dateTruncMonth(LocalDate d) {
        return d.withDayOfMonth(1);
    }

    /** 按数据时间范围推算需要预建的分区（含前后各 1 个月缓冲）。 */
    public static int ensureAround(Connection conn, java.time.Instant from, java.time.Instant to) throws Exception {
        ZoneId zone = ZoneId.of("Asia/Shanghai");
        LocalDate start = dateTruncMonth(from.atZone(zone).toLocalDate()).minusMonths(1);
        LocalDate end = dateTruncMonth(to.atZone(zone).toLocalDate()).plusMonths(1);
        return ensureMonthlyPartitions(conn, start, end);
    }
}
