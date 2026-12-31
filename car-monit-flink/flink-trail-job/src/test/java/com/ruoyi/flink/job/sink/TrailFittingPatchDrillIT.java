/*
 * @description 68 号 §6 P1-6：patch / anchor 万级演练（真实库 + 真实 Sink）。
 *
 *              场景：
 *                1) 1 万条轨迹首版写入（version_no=1，无 patch，anchor 1 万行）；
 *                2) 同 1 万条补「更早的迟到点」→ version_no=2，每条 1 行 patch(added_count=1)，
 *                   且 cid 不变（验证「首次发布后冻结 cid」的首点迟到语义，P0-3）；
 *                3) 原样重放 → 不新增版本、不新增 patch 行；
 *                4) 其中 1000 条跨月修订（extime 12 月 → 次年 1 月）→ version_no=3，
 *                   patch 再 +1000，outbox 产出 1000 条 D 事件；
 *                5) DROP patch 当月分区 → 该月 patch 行清零，当前表与锚点表不受影响；
 *                   随后重建分区，保证演练可重复。
 *
 *              默认跳过，需 -Dpg.live=true；行数可用 -Ddrill.rows 调整。
 */
package com.ruoyi.flink.job.sink;

import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.model.TrailFittingRow;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfSystemProperty;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.Statement;
import java.time.Instant;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

@EnabledIfSystemProperty(named = "pg.live", matches = "true")
class TrailFittingPatchDrillIT {

    private static final String URL = System.getProperty("pg.url", "jdbc:postgresql://127.0.0.1:5433/traffic");
    private static final String USER = System.getProperty("pg.user", "postgres");
    private static final String PASSWORD = System.getProperty("pg.password", "pg-test-2026");
    private static final String PLATE = "赣Z9DR01";

    @Test
    void tenThousandLatePointsCrossMonthRevisionAndPatchPartitionDrop() throws Exception {
        int n = Integer.parseInt(System.getProperty("drill.rows", "10000"));
        int moved = Math.max(1, n / 10);
        Instant base = Instant.parse("2026-12-20T02:00:00Z"); // 2026-12-20 10:00 +08
        Instant movedTime = Instant.parse("2027-01-05T02:00:00Z");

        PipelineOptions options = PipelineOptions.fromArgs(new String[]{
                "--jdbc.url=" + URL,
                "--jdbc.username=" + USER,
                "--jdbc.password=" + PASSWORD,
                "--jdbc.schema=jl_data01",
                "--jdbc.batch.size=500",
                "--sink.outbox.enabled=true",
                "--sink.trail.v3.enabled=false",
                "--dictionary.db.enabled=false",
                "--trail.lookup.entime.window.days=" + System.getProperty("drill.lookup.win.days", "0")
        });

        try (Connection conn = DriverManager.getConnection(URL, USER, PASSWORD)) {
            cleanup(conn);
            TrailFittingJdbcSink sink = new TrailFittingJdbcSink(options);
            sink.initForTest(0);
            try {
                // 1) 首版：1 万条
                for (int i = 0; i < n; i++) {
                    sink.write(row(i, base, false, false), null);
                }
                sink.flush(false);
                assertEquals(n, count(conn, "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE plate = '" + PLATE + "'"), "首版行数");
                assertEquals(n, count(conn, "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE plate = '" + PLATE + "' AND version_no = 1"), "首版 version_no=1");
                assertEquals(0, count(conn, "SELECT count(*) FROM jl_data01.zdata_trail_fitting_patch p JOIN jl_data01.zdata_trail_fitting t ON t.cid = p.cid WHERE t.plate = '" + PLATE + "'"), "首版不应有 patch");
                assertEquals(n, count(conn, "SELECT count(*) FROM jl_data01.zdata_trail_cid_anchor a JOIN jl_data01.zdata_trail_fitting t ON t.cid = a.cid WHERE t.plate = '" + PLATE + "'"), "锚点行数");

                // 2) 补更早的迟到点：version 1→2，cid 不变（冻结），每条 1 行 patch
                for (int i = 0; i < n; i++) {
                    sink.write(row(i, base, true, false), null);
                }
                sink.flush(false);
                assertEquals(n, count(conn, "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE plate = '" + PLATE + "' AND version_no = 2"), "补点后 version_no=2");
                assertEquals(n, count(conn, "SELECT count(*) FROM jl_data01.zdata_trail_fitting_patch p JOIN jl_data01.zdata_trail_fitting t ON t.cid = p.cid WHERE t.plate = '" + PLATE + "' AND p.version_no = 2 AND p.added_count = 1 AND p.reason = 'LATE_POINT'"), "补点 patch 行");

                // 3) 原样重放：不产新版本/新 patch
                long patchBefore = count(conn, "SELECT count(*) FROM jl_data01.zdata_trail_fitting_patch p JOIN jl_data01.zdata_trail_fitting t ON t.cid = p.cid WHERE t.plate = '" + PLATE + "'");
                for (int i = 0; i < n; i++) {
                    sink.write(row(i, base, true, false), null);
                }
                sink.flush(false);
                long patchAfter = count(conn, "SELECT count(*) FROM jl_data01.zdata_trail_fitting_patch p JOIN jl_data01.zdata_trail_fitting t ON t.cid = p.cid WHERE t.plate = '" + PLATE + "'");
                assertEquals(patchBefore, patchAfter, "重放不应新增 patch 行");
                assertEquals(n, count(conn, "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE plate = '" + PLATE + "' AND version_no = 2"), "重放后版本仍为 2");

                // 4) 跨月修订：前 moved 条 extime 改到次年 1 月
                for (int i = 0; i < moved; i++) {
                    sink.write(row(i, movedTime, true, true), null);
                }
                sink.flush(false);
                assertEquals(moved, count(conn, "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE plate = '" + PLATE + "' AND version_no = 3"), "跨月修订 version_no=3");
                assertEquals(n, count(conn, "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE plate = '" + PLATE + "'"), "跨月修订后总行数不变（旧行已删）");
                assertEquals(moved, count(conn, "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE plate = '" + PLATE + "' AND extime >= '2027-01-01'"), "跨月行落在新分区");
                assertEquals(0, count(conn, "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE plate = '" + PLATE + "' AND extime < '2027-01-01' AND version_no = 3"), "旧月不应残留 version 3 行");
                long dEvents = count(conn, "SELECT count(*) FROM jl_data01.search_sync_outbox o JOIN jl_data01.zdata_trail_fitting t ON o.pk = replace(t.cid::text,'-','') WHERE t.plate = '" + PLATE + "' AND o.op = 3");
                assertTrue(dEvents >= moved, "跨月修订应产出删除(outbox op=3)事件，实际 " + dEvents);

                // 5) DROP patch 当月分区：patch 行清零，当前表/锚点表不受影响
                String monthPart = "zdata_trail_fitting_patch_p" + java.time.YearMonth.now()
                        .format(java.time.format.DateTimeFormatter.ofPattern("yyyyMM"));
                boolean hasPart = count(conn, "SELECT count(*) FROM pg_class c JOIN pg_namespace ns ON ns.oid = c.relnamespace"
                        + " WHERE ns.nspname = 'jl_data01' AND c.relname = '" + monthPart + "'") > 0;
                assertTrue(hasPart, "patch 当月分区应存在: " + monthPart);
                long patchAllBefore = count(conn, "SELECT count(*) FROM jl_data01.zdata_trail_fitting_patch");
                try (Statement st = conn.createStatement()) {
                    st.execute("DROP TABLE jl_data01." + monthPart);
                }
                long patchAllAfter = count(conn, "SELECT count(*) FROM jl_data01.zdata_trail_fitting_patch");
                assertTrue(patchAllAfter < patchAllBefore, "DROP 分区后 patch 行应减少");
                assertEquals(n, count(conn, "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE plate = '" + PLATE + "'"), "DROP patch 分区不影响当前表");
                assertEquals(n, count(conn, "SELECT count(*) FROM jl_data01.zdata_trail_cid_anchor a JOIN jl_data01.zdata_trail_fitting t ON t.cid = a.cid WHERE t.plate = '" + PLATE + "'"), "DROP patch 分区不影响锚点表");
                // 重建当月分区，保持演练可重复
                try (Statement st = conn.createStatement()) {
                    java.time.LocalDate first = java.time.LocalDate.now().withDayOfMonth(1);
                    st.execute("CREATE TABLE jl_data01." + monthPart
                            + " PARTITION OF jl_data01.zdata_trail_fitting_patch FOR VALUES FROM ('"
                            + first + "') TO ('" + first.plusMonths(1) + "')");
                }
            } finally {
                sink.close();
                // -Ddrill.cleanup=false 时保留数据与 outbox 行，供 outbox→ES 端到端消费校验（P1-7）
                if (!"false".equalsIgnoreCase(System.getProperty("drill.cleanup", "true"))) {
                    cleanup(conn);
                }
            }
        }
    }

    private static TrailFittingRow row(int i, Instant time, boolean withLatePoint, boolean moved) {
        String cid = com.ruoyi.flink.common.util.Hashing.md5Hex("drill|" + i);
        TrailFittingRow row = new TrailFittingRow();
        row.setCid(cid);
        row.setExtime(time);
        row.setEntime(time.minusSeconds(600));
        row.setEnaxlecount(2);
        row.setEnvehicleclass(1);
        row.setExvehicleclass(1);
        row.setEnvehicletype(1);
        row.setExvehicletype(1);
        row.setEnweight(1500);
        row.setExweight(1500);
        row.setTrailtype(1);
        row.setEntollstationid("G1517360580030");
        row.setExtollstationid("G0045360150030");
        row.setEntolllaneid("G15173605800301010030");
        row.setExtolllaneid("G00453601500302010020");
        row.setEnvehicleid(PLATE + "_蓝");
        row.setExvehicleid(PLATE + "_蓝");
        if (moved) {
            row.setPreviousExtime(Instant.parse("2026-12-20T02:00:00Z"));
        }
        String enterUuid = java.util.UUID.nameUUIDFromBytes(("enter|" + i + "|" + time).getBytes()).toString();
        String exitUuid = java.util.UUID.nameUUIDFromBytes(("exit|" + i + "|" + time).getBytes()).toString();
        String lateUuid = java.util.UUID.nameUUIDFromBytes(("late|" + i + "|" + time).getBytes()).toString();
        String enter = "{\"captureTime\":\"" + time.minusSeconds(600) + "\",\"stateType\":\"ZdTrails:FeeStationEnter\","
                + "\"platenumber\":\"" + PLATE + "\",\"locationId\":\"G1517360580030\","
                + "\"locationCode\":\"station:G1517360580030\","
                + "\"pointUuid\":\"" + enterUuid + "\",\"direction\":true}";
        String exit = "{\"captureTime\":\"" + time + "\",\"stateType\":\"ZdTrails:FeeStationExit\","
                + "\"platenumber\":\"" + PLATE + "\",\"locationId\":\"G0045360150030\","
                + "\"locationCode\":\"station:G0045360150030\","
                + "\"pointUuid\":\"" + exitUuid + "\"}";
        if (!withLatePoint) {
            row.setTrailpoints(new String[]{enter, exit});
            return row;
        }
        // 迟到点：时间早于入口点（首点迟到），点标识按自然键固定
        String late = "{\"captureTime\":\"" + time.minusSeconds(900) + "\",\"stateType\":\"ZdTrails:FeeRecord\","
                + "\"platenumber\":\"" + PLATE + "\",\"locationId\":\"G151736058000810010\","
                + "\"locationCode\":\"gantry:G151736058000810010\","
                + "\"pointUuid\":\"" + lateUuid + "\",\"speed\":60}";
        row.setTrailpoints(new String[]{late, enter, exit});
        return row;
    }

    private static long count(Connection conn, String sql) throws Exception {
        try (Statement st = conn.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            return rs.next() ? rs.getLong(1) : 0L;
        }
    }

    private static void cleanup(Connection conn) throws Exception {
        try (PreparedStatement ps = conn.prepareStatement(
                "DELETE FROM jl_data01.search_sync_outbox WHERE pk IN (SELECT replace(cid::text,'-','') FROM jl_data01.zdata_trail_fitting WHERE plate = ?)")) {
            ps.setString(1, PLATE);
            ps.executeUpdate();
        }
        for (String sql : new String[]{
                "DELETE FROM jl_data01.zdata_trail_fitting_patch WHERE cid IN (SELECT cid FROM jl_data01.zdata_trail_fitting WHERE plate = ?)",
                "DELETE FROM jl_data01.zdata_trail_cid_anchor WHERE cid IN (SELECT cid FROM jl_data01.zdata_trail_fitting WHERE plate = ?)",
                "DELETE FROM jl_data01.zdata_trail_fitting WHERE plate = ?"}) {
            try (PreparedStatement ps = conn.prepareStatement(sql)) {
                ps.setString(1, PLATE);
                ps.executeUpdate();
            }
        }
    }
}
