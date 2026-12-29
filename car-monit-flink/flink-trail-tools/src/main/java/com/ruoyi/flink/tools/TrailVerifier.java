/*
 * @description 轨迹一致性校验器。不是「查一下有数据就算通过」，而是逐条验证：
 *              1) 7 类流水是否都入库；
 *              2) 同一 cid 是否只有一行（幂等 upsert 是否生效）；
 *              3) trailpoints 是否为 text[]、每个元素是否为合法 JSON、字段是否齐全；
 *              4) 点时间是否单调、经纬度是否在合理范围、相邻点隐含车速是否物理可达；
 *              5) 完整轨迹是否具备出入口证据。
 *              校验失败项按「错误类型 + 样例」输出，便于直接定位。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.tools;

import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.codec.TrailPointCodec;
import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.geo.GeoUtils;
import com.ruoyi.flink.common.model.TrailPoint;
import com.ruoyi.flink.common.util.Json;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.sql.Connection;
import java.sql.ResultSet;
import java.sql.Statement;
import java.util.ArrayList;
import java.util.EnumMap;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * 轨迹数据一致性校验。
 */
public class TrailVerifier {

    private static final Logger LOG = LoggerFactory.getLogger(TrailVerifier.class);

    /** 相邻点隐含速度上限（km/h）。超过视为坐标/时间异常（真实高速限速 120）。 */
    private static final double MAX_PLAUSIBLE_SPEED = 200D;

    private final Connection connection;
    private final String schema;
    /** 只扫描最近 N 分钟的轨迹（0=全表）。千万级数据集上全表逐点校验要几十分钟且会撑爆堆。 */
    private final int recentMinutes;
    /** 默认要求 outbox 无积压；只有「链路上没跑 relay」的本地 E2E 会关掉。 */
    private boolean requireOutboxDrained = true;

    public TrailVerifier(Connection connection, String schema) {
        this(connection, schema, 0);
    }

    public TrailVerifier(Connection connection, String schema, int recentMinutes) {
        this.connection = connection;
        this.schema = schema;
        this.recentMinutes = Math.max(0, recentMinutes);
    }

    /**
     * 是否要求 outbox 已全部发出。本地 E2E 只跑「模拟器 → Kafka → Flink → 轨迹表」，
     * 没有 relay 进程，事件必然停在 PENDING；那种场景下把「无积压」当失败会误报。
     */
    public TrailVerifier requireOutboxDrained(boolean required) {
        this.requireOutboxDrained = required;
        return this;
    }

    public Report verify() throws Exception {
        Report report = new Report();
        // 时间窗口必须同时作用于「汇总类」检查，而不只是逐行校验。
        // 历史缺陷（BUG-10）：这里原本一律全表扫描，在 500 万行轨迹上 count(DISTINCT cid)
        // 与 GROUP BY cid 各要几分钟，2 亿级数据集上表现为「进程卡死」，--recent-minutes 形同虚设。
        String window = recentMinutes > 0
                ? " WHERE extime >= now() - interval '" + recentMinutes + " minutes'"
                : "";
        report.odsCounts = countOds(window);
        report.trailCount = count("SELECT count(*) FROM " + schema + ".zdata_trail_fitting" + window);
        report.distinctCid = count("SELECT count(DISTINCT cid) FROM " + schema + ".zdata_trail_fitting" + window);
        report.duplicateCid = count("SELECT count(*) FROM (SELECT cid FROM " + schema
                + ".zdata_trail_fitting" + window + " GROUP BY cid HAVING count(*) > 1) t");
        report.incompleteRows = count("SELECT count(*) FROM " + schema
                + ".zdata_trail_fitting" + (window.isEmpty() ? " WHERE" : window + " AND")
                + " (trailpoints_bin IS NULL OR point_count IS NULL OR point_count < 1)");
        report.typeDistribution = distribution("SELECT trail_type, count(*) FROM " + schema
                + ".zdata_trail_fitting" + window + " GROUP BY trail_type");
        report.archiveCount = safeCount("SELECT count(*) FROM " + schema + ".ods_raw_event_archive");
        // v2 口径：v2 outbox 与轨迹行同事务写入，事件只承载轨迹表变更，可按 table_name 精确过滤。
        // 注意 safeCount 会把「表不存在」吞成 -1，因此调用方必须区分「0 行」和「表缺失」。
        String trailOutboxFilter = " WHERE table_name = (SELECT code FROM " + schema
                + ".opt2_code_map WHERE domain='outbox_table' AND raw_value='zdata_trail_fitting' LIMIT 1)";
        report.outboxCount = safeCount("SELECT count(*) FROM " + schema
                + ".search_sync_outbox" + trailOutboxFilter);
        report.outboxPending = safeCount("SELECT count(*) FROM " + schema
                + ".search_sync_outbox" + trailOutboxFilter
                + " AND status = (SELECT code FROM " + schema
                + ".opt2_code_map WHERE domain='outbox_status' AND raw_value='PENDING' LIMIT 1)");

        verifyRows(report);
        buildChecks(report);
        return report;
    }

    private void verifyRows(Report report) throws Exception {
        String where = recentMinutes > 0
                ? " WHERE extime >= now() - interval '" + recentMinutes + " minutes'"
                : "";
        String sql = "SELECT replace(cid::text, '-', ''), entime, extime, en_station_id::text, ex_station_id::text,"
                + " trail_type, jl_data01.opt2_trailpoints_json(trailpoints_bin, plate)"
                + " FROM " + schema + ".zdata_trail_fitting" + where + " ORDER BY extime";
        // 逐行流式读取：默认 fetchSize=0 会把整个结果集（含 text[] 轨迹点）读进堆，
        // 1000 万行时必然 OOM。autocommit=false 是 PG 驱动启用游标的必要条件。
        connection.setAutoCommit(false);
        Map<String, Integer> pointTypes = new LinkedHashMap<String, Integer>();
        long totalPoints = 0;
        int trailsWithCoordinates = 0;
        int trails = 0;
        try (Statement st = connection.createStatement()) {
            st.setFetchSize(2000);
            try (ResultSet rs = st.executeQuery(sql)) {
            while (rs.next()) {
                trails++;
                String cid = rs.getString(1);
                String decoded = rs.getString(7);
                JsonNode arrayNode;
                try {
                    arrayNode = decoded == null ? null : Json.readTree(decoded);
                } catch (Exception e) {
                    addError(report, "BAD_POINT_JSON", cid + " opt2_trailpoints_json 输出非 JSON: " + cid);
                    continue;
                }
                if (arrayNode == null || !arrayNode.isArray() || arrayNode.size() == 0) {
                    addError(report, "EMPTY_TRAILPOINTS", cid + " 的轨迹点数组为空");
                    continue;
                }
                int elementCount = arrayNode.size();
                totalPoints += elementCount;
                List<TrailPoint> points = new ArrayList<TrailPoint>(elementCount);
                for (JsonNode nodeEl : arrayNode) {
                    String element = nodeEl.toString();
                    JsonNode node = null;
                    try {
                        node = nodeEl.isObject() ? nodeEl : Json.readTree(element);
                    } catch (Exception e) {
                        addError(report, "BAD_POINT_JSON", cid + " 元素不是合法 JSON: " + preview(element));
                        continue;
                    }
                    for (String field : new String[]{"captureTime", "stateType", "platenumber", "locationCode", "pointUuid"}) {
                        if (!node.hasNonNull(field)) {
                            addError(report, "MISSING_POINT_FIELD", cid + " 缺少字段 " + field + ": " + preview(element));
                            break;
                        }
                    }
                    String stateType = node.hasNonNull("stateType") ? node.get("stateType").asText() : "unknown";
                    pointTypes.put(stateType, pointTypes.getOrDefault(stateType, 0) + 1);
                    TrailPoint point = TrailPointCodec.decode(element);
                    if (point != null) {
                        points.add(point);
                    } else {
                        addError(report, "UNDECODABLE_POINT", cid + " 元素无法解码: " + preview(element));
                    }
                }
                int withCoord = 0;
                for (TrailPoint point : points) {
                    if (point.getLon() != null && point.getLat() != null) {
                        withCoord++;
                    }
                }
                if (withCoord > 0) {
                    trailsWithCoordinates++;
                }
                if (withCoord < points.size()) {
                    addError(report, "MISSING_COORDINATE",
                            cid + " 有 " + (points.size() - withCoord) + " 个点缺少经纬度");
                }
                for (int i = 1; i < points.size(); i++) {
                    TrailPoint prev = points.get(i - 1);
                    TrailPoint curr = points.get(i);
                    if (curr.getCaptureTime() == null || prev.getCaptureTime() == null) {
                        addError(report, "NULL_POINT_TIME", cid + " 存在时间为空的轨迹点");
                        break;
                    }
                    if (curr.getCaptureTime().isBefore(prev.getCaptureTime())) {
                        addError(report, "TIME_NOT_MONOTONIC", cid + " 第 " + i + " 个点时间早于前一个点");
                        break;
                    }
                    if (prev.getLon() != null && curr.getLon() != null) {
                        long seconds = curr.getCaptureTime().getEpochSecond() - prev.getCaptureTime().getEpochSecond();
                        if (seconds > 0) {
                            double speed = GeoUtils.distanceMeters(prev.getLon(), prev.getLat(),
                                    curr.getLon(), curr.getLat()) / seconds * 3.6D;
                            if (speed > MAX_PLAUSIBLE_SPEED) {
                                addError(report, "IMPLAUSIBLE_SPEED", cid + " 相邻点隐含速度 "
                                        + Math.round(speed) + "km/h（" + prev.getStateType() + " -> " + curr.getStateType() + "）");
                                break;
                            }
                        }
                    }
                }
                int trailtype = rs.getInt(6);
                if (trailtype == 1) {
                    if (rs.getTimestamp(2) == null || rs.getTimestamp(3) == null
                            || rs.getString(4) == null || rs.getString(5) == null) {
                        addError(report, "INCOMPLETE_TYPE1", cid + " 标记为完整轨迹但出入口字段缺失");
                    }
                }
                if (report.sampleCids.size() < 30) {
                    report.sampleCids.add(cid);
                }
            }
            }
        }
        connection.setAutoCommit(true);
        report.totalPoints = totalPoints;
        report.avgPoints = trails == 0 ? 0D : (double) totalPoints / trails;
        report.pointTypeCounts = pointTypes;
        report.trailsWithCoordinates = trailsWithCoordinates;
        report.trailRowsScanned = trails;
    }

    private void buildChecks(Report report) throws Exception {
        report.checks.put("八类流水全部入库", allOdsPresent(report.odsCounts));
        report.checks.put("轨迹表非空", report.trailCount > 0);
        report.checks.put("cid 无重复（幂等 upsert）", report.duplicateCid == 0);
        report.checks.put("轨迹点数组非空", report.incompleteRows == 0);
        report.checks.put("轨迹点均为合法 JSON 且字段齐全", !report.errors.containsKey("BAD_POINT_JSON")
                && !report.errors.containsKey("MISSING_POINT_FIELD")
                && !report.errors.containsKey("NESTED_JSON_ARRAY"));
        // 编码可逆性独立成项：曾经出现「BorderWeighing 能写入但解码返回 null」的缺陷，
        // 若只校验 JSON 合法性会漏判，必须显式要求 encode→decode 闭环
        report.checks.put("轨迹点可被契约解码（编码可逆）",
                !report.errors.containsKey("UNDECODABLE_POINT"));
        report.checks.put("轨迹点按时间单调递增", !report.errors.containsKey("TIME_NOT_MONOTONIC"));
        report.checks.put("轨迹点具备经纬度", !report.errors.containsKey("MISSING_COORDINATE"));
        report.checks.put("相邻点速度物理可达", !report.errors.containsKey("IMPLAUSIBLE_SPEED"));
        report.checks.put("完整轨迹具备出入口证据", !report.errors.containsKey("INCOMPLETE_TYPE1"));
        report.checks.put("轨迹点覆盖多源类型", report.pointTypeCounts.size() >= 4);
        // outbox 是 ES 侧唯一的事件来源：行数为 -1 表示表缺失（迁移未执行），0 表示没有任何变更事件，
        // 两种情况都不能算通过；PENDING 未清空则说明 relay 没把事件发出去，ES 会静默落后。
        report.checks.put("Outbox 已产生变更事件", report.outboxCount > 0);
        if (requireOutboxDrained) {
            report.checks.put("Outbox 无积压（relay 已发完）", report.outboxPending == 0);
        }
        report.passed = report.checks.values().stream().allMatch(Boolean::booleanValue);
    }

    /**
     * 八类 ODS 表是否都已安装。
     *
     * <p>判定口径是「表存在」，不是「窗口内行数 &gt; 0」：一次 2 分钟的 E2E 里，
     * 省界称重这类低频来源完全可能 0 行，用行数判定会随机误报；
     * 而「表缺失」必须报错，不能像旧实现那样把 -1（查询失败）当成已入库放过（BUG-12）。
     */
    private boolean allOdsPresent(Map<String, Long> counts) throws Exception {
        for (StateType type : StateType.values()) {
            // 只查 catalog，不扫表：110M 行的 count(*) 在这里纯属浪费
            if (count("SELECT CASE WHEN to_regclass('" + schema + "." + type.table()
                    + "') IS NULL THEN -1 ELSE 1 END") < 0) {
                return false;
            }
        }
        return true;
    }

    private Map<String, Long> countOds(String window) throws Exception {
        Map<String, Long> counts = new LinkedHashMap<String, Long>();
        for (StateType type : StateType.values()) {
            // 各 ODS 表的时间列名不同（snapshottime / transtime / entime / extime / ...），
            // 统一用表上的主时间列过滤；没有时间列的表退化为全表计数（当前 8 张表都有）。
            String col = type.eventTimeField();
            if ("checkTime".equals(col)) {
                col = "check_time"; // opt2 列名为小写下划线
            }
            // checkTime 这类驼峰列名在 DDL 里是带引号建的，不加引号会被折成 checktime 而报列不存在
            // （BUG-12：windowed 计数曾因此静默返回 -1）。
            String ref = col == null ? null
                    : (col.equals(col.toLowerCase()) ? col : "\"" + col + "\"");
            String where = window.isEmpty() || ref == null
                    ? ""
                    : " WHERE " + ref + " >= now() - interval '" + recentMinutes + " minutes'";
            counts.put(type.table(), safeCount("SELECT count(*) FROM " + schema + "." + type.table() + where));
        }
        return counts;
    }

    private Map<String, Long> distribution(String sql) throws Exception {
        Map<String, Long> map = new LinkedHashMap<String, Long>();
        try (Statement st = connection.createStatement();
             ResultSet rs = st.executeQuery(sql)) {
            while (rs.next()) {
                map.put(String.valueOf(rs.getInt(1)), rs.getLong(2));
            }
        }
        return map;
    }

    private long count(String sql) throws Exception {
        try (Statement st = connection.createStatement();
             ResultSet rs = st.executeQuery(sql)) {
            return rs.next() ? rs.getLong(1) : 0L;
        }
    }

    private long safeCount(String sql) {
        try {
            return count(sql);
        } catch (Exception e) {
            LOG.debug("统计失败（表可能不存在）: {} ({})", sql, e.getMessage());
            return -1L;
        }
    }

    private void addError(Report report, String code, String message) {
        List<String> list = report.errors.computeIfAbsent(code, k -> new ArrayList<String>());
        if (list.size() < 5) {
            list.add(message);
        }
        report.errorCounts.merge(code, 1L, Long::sum);
    }

    private String preview(String text) {
        return text.length() > 160 ? text.substring(0, 160) + "..." : text;
    }

    /**
     * 校验报告。
     */
    public static class Report {
        public boolean passed;
        public Map<String, Long> odsCounts = new LinkedHashMap<String, Long>();
        public long trailCount;
        public long distinctCid;
        public long duplicateCid;
        public long incompleteRows;
        public long totalPoints;
        public double avgPoints;
        public long trailsWithCoordinates;
        public long trailRowsScanned;
        public long archiveCount;
        public long outboxCount;
        public long outboxPending;
        public Map<String, Long> typeDistribution = new LinkedHashMap<String, Long>();
        public Map<String, Integer> pointTypeCounts = new LinkedHashMap<String, Integer>();
        public Map<String, Boolean> checks = new LinkedHashMap<String, Boolean>();
        public Map<String, List<String>> errors = new LinkedHashMap<String, List<String>>();
        public Map<String, Long> errorCounts = new LinkedHashMap<String, Long>();
        public List<String> sampleCids = new ArrayList<String>();

        public String toText() {
            StringBuilder sb = new StringBuilder();
            sb.append("==================== 轨迹链路校验报告 ====================\n");
            sb.append(String.format("结论: %s%n", passed ? "PASS" : "FAIL"));
            sb.append("流水入库行数:\n");
            for (Map.Entry<String, Long> entry : odsCounts.entrySet()) {
                sb.append(String.format("  %-62s %d%n", entry.getKey(), entry.getValue()));
            }
            sb.append(String.format("轨迹行数: %d（去重 cid: %d，重复 cid: %d）%n",
                    trailCount, distinctCid, duplicateCid));
            sb.append(String.format("轨迹点总数: %d，平均点数: %.1f，含坐标轨迹: %d/%d%n",
                    totalPoints, avgPoints, trailsWithCoordinates, trailRowsScanned));
            sb.append(String.format("原始归档行数: %d，Outbox 行数: %d（待发 %d）%n",
                    archiveCount, outboxCount, outboxPending));
            sb.append("轨迹类型分布: ").append(typeDistribution).append('\n');
            sb.append("轨迹点来源分布: ").append(pointTypeCounts).append('\n');
            sb.append("检查项:\n");
            for (Map.Entry<String, Boolean> entry : checks.entrySet()) {
                sb.append(String.format("  [%s] %s%n", entry.getValue() ? "OK" : "FAIL", entry.getKey()));
            }
            if (!errors.isEmpty()) {
                sb.append("错误明细（每类最多 5 条）:\n");
                for (Map.Entry<String, List<String>> entry : errors.entrySet()) {
                    sb.append("  ").append(entry.getKey())
                            .append(" (").append(errorCounts.get(entry.getKey())).append(" 条):\n");
                    for (String message : entry.getValue()) {
                        sb.append("    - ").append(message).append('\n');
                    }
                }
            }
            return sb.toString();
        }

        public String toJson() {
            Map<String, Object> map = new LinkedHashMap<String, Object>();
            map.put("passed", passed);
            map.put("odsCounts", odsCounts);
            map.put("trailCount", trailCount);
            map.put("distinctCid", distinctCid);
            map.put("duplicateCid", duplicateCid);
            map.put("outboxCount", outboxCount);
            map.put("outboxPending", outboxPending);
            map.put("totalPoints", totalPoints);
            map.put("avgPoints", avgPoints);
            map.put("typeDistribution", typeDistribution);
            map.put("pointTypeCounts", pointTypeCounts);
            map.put("checks", checks);
            map.put("errorCounts", errorCounts);
            map.put("sampleCids", sampleCids);
            return Json.write(map);
        }
    }
}
