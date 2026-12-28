/*
 * @description TrailFittingJdbcSink 对真实 PostgreSQL opt2 表的写入冒烟：
 *              验证写入 zdata_trail_fitting（雪花 big_id / 收费站与车道数值 id / 车牌去后缀 /
 *              trailpoints_bin codec v2 / cid bytea）与 search_sync_outbox（smallint 码表），
 *              并验证按 cid 幂等重写与跨月删除事件。
 *              默认跳过，需显式传 -Dpg.live=true 且本地 5433 有 opt2 库（traffic）。
 * @author WorkBuddy AI
 * @date 2026-12-26
 * @usage
 *   mvn -pl flink-trail-job -am test -Dtest=TrailFittingJdbcSinkLiveIT -Dpg.live=true -Dsurefire.failIfNoSpecifiedTests=false
 */
package com.ruoyi.flink.job.sink;

import com.ruoyi.flink.common.codec.TrailPointBinaryCodec;
import com.ruoyi.flink.common.codec.TrailPointBinaryCodec.BinaryPoint;
import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.model.TrailFittingRow;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfSystemProperty;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.time.Instant;
import java.util.List;
import java.util.UUID;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

@EnabledIfSystemProperty(named = "pg.live", matches = "true")
class TrailFittingJdbcSinkLiveIT {

    private static final String URL = System.getProperty("pg.url", "jdbc:postgresql://127.0.0.1:5433/traffic");
    private static final String USER = System.getProperty("pg.user", "postgres");
    private static final String PASSWORD = System.getProperty("pg.password", "pg-test-2026");

    @Test
    void writesOpt2TrailAndOutboxIdempotently() throws Exception {
        String cid = UUID.randomUUID().toString().replace("-", "");
        String cidHex = cid;
        String plate = "赣K05828";
        Instant extime = Instant.parse("2026-12-26T02:30:00Z"); // 2026-12-26 10:30:00 +08:00（default 分区）
        Instant entime = Instant.parse("2026-12-26T02:20:00Z");

        TrailFittingRow row = new TrailFittingRow();
        row.setCid(cid);
        row.setExtime(extime);
        row.setEntime(entime);
        row.setEnaxlecount(6);
        row.setEnvehicleclass(1);
        row.setExvehicleclass(1);
        row.setEnvehicletype(12);
        row.setExvehicletype(12);
        row.setEnweight(18000);
        row.setExweight(18500);
        row.setTrailtype(1);
        row.setEntollstationid("G1517360580030"); // dim_toll.toll_id = 494
        row.setExtollstationid("G0045360150030"); // dim_toll.toll_id = 303
        row.setEntolllaneid("G15173605800301010030"); // lane = 30
        row.setExtolllaneid("G00453601500302010020"); // lane = 20
        row.setEnvehicleid(plate + "_黄");
        row.setExvehicleid(plate + "_黄");
        row.setTrailpoints(new String[]{
                "{\"captureTime\":\"2026-12-26T10:20:00.000+08:00\",\"stateType\":\"ZdTrails:FeeRecord\","
                        + "\"platenumber\":\"赣K05828\",\"locationId\":\"G151736058000810010\","
                        + "\"locationCode\":\"gantry:G151736058000810010\","
                        + "\"pointUuid\":\"a9735934-c7a2-4151-9fc8-d15fbe6a2c76\","
                        + "\"lon\":\"116.017576\",\"lat\":\"26.701669\",\"direction\":true,\"speed\":66}",
                "{\"captureTime\":\"2026-12-26T10:21:30.000+08:00\",\"stateType\":\"ZdTrails:GantryCapture\","
                        + "\"platenumber\":\"赣K05828\",\"locationId\":\"S006136001000420010\","
                        + "\"locationCode\":\"gantry:S006136001000420010\","
                        + "\"pointUuid\":\"ea025d4d-8ab5-46b2-bcc3-9f080699322b\"}"
        });

        PipelineOptions options = PipelineOptions.fromArgs(new String[]{
                "--jdbc.url=" + URL,
                "--jdbc.username=" + USER,
                "--jdbc.password=" + PASSWORD,
                "--jdbc.schema=jl_data01",
                "--jdbc.batch.size=1",
                "--sink.outbox.enabled=true",
                "--dictionary.db.enabled=false"
        });

        try (Connection conn = DriverManager.getConnection(URL, USER, PASSWORD)) {
            cleanup(conn, cidHex);
            TrailFittingJdbcSink sink = new TrailFittingJdbcSink(options);
            sink.initForTest(0);
            sink.write(row, null);
            sink.close();

            // 1) 主表行：opt2 列映射
            try (PreparedStatement ps = conn.prepareStatement(
                    "SELECT big_id, extime::text, entime::text, en_station_id, ex_station_id, en_lane_id, ex_lane_id,"
                            + " en_axle_count, en_vehicle_class, ex_vehicle_class, en_vehicle_type, ex_vehicle_type,"
                            + " en_weight, ex_weight, trail_type, point_count, plate, trailpoints_bin, encode(cid,'hex')"
                            + " FROM jl_data01.zdata_trail_fitting WHERE cid = decode(?, 'hex')")) {
                ps.setString(1, cidHex);
                try (ResultSet rs = ps.executeQuery()) {
                    assertTrue(rs.next(), "轨迹行应已写入");
                    long bigId = rs.getLong(1);
                    assertTrue(bigId > 0, "big_id 应为雪花正整数");
                    assertEquals("2026-12-26 10:30:00", rs.getString(2));
                    assertEquals("2026-12-26 10:20:00", rs.getString(3));
                    assertEquals(494, rs.getInt(4));
                    assertEquals(303, rs.getInt(5));
                    assertEquals(30, rs.getInt(6));
                    assertEquals(20, rs.getInt(7));
                    assertEquals(6, rs.getInt(8));
                    assertEquals(1, rs.getInt(9));
                    assertEquals(1, rs.getInt(10));
                    assertEquals(12, rs.getInt(11));
                    assertEquals(12, rs.getInt(12));
                    assertEquals(18000, rs.getInt(13));
                    assertEquals(18500, rs.getInt(14));
                    assertEquals(1, rs.getInt(15));
                    assertEquals(2, rs.getInt(16));
                    assertEquals(plate, rs.getString(17));
                    assertEquals(cidHex, rs.getString(19));
                    byte[] blob = rs.getBytes(18);
                    List<BinaryPoint> pts = TrailPointBinaryCodec.decodeAny(blob);
                    assertEquals(2, pts.size());
                    assertEquals(1039L, pts.get(0).getLocId());
                    assertEquals(116017576, pts.get(0).getLonI());
                    assertEquals(26701669, pts.get(0).getLatI());
                    assertEquals(0, pts.get(0).stateIndex());
                    assertEquals(66, pts.get(0).getSpeed());
                    assertEquals(1, pts.get(0).getDirection());
                    assertEquals(1128L, pts.get(1).getLocId());
                    assertEquals(115127250, pts.get(1).getLonI(), "缺经纬度时回退 dim_location 坐标");
                    assertEquals(27059546, pts.get(1).getLatI());
                    assertEquals(1, pts.get(1).stateIndex());
                    assertEquals(-1, pts.get(1).getSpeed());
                }
            }

            // 2) SQL 侧解码函数可读 Java 写入的 codec v2 字节流
            try (PreparedStatement ps = conn.prepareStatement(
                    "SELECT jsonb_array_length(jl_data01.opt2_trailpoints_json(trailpoints_bin, plate)::jsonb)"
                            + " FROM jl_data01.zdata_trail_fitting WHERE cid = decode(?, 'hex')")) {
                ps.setString(1, cidHex);
                try (ResultSet rs = ps.executeQuery()) {
                    assertTrue(rs.next());
                    assertEquals(2, rs.getInt(1));
                }
            }

            // 3) outbox：opt2 码表 + payload + event_id
            long outboxId;
            try (PreparedStatement ps = conn.prepareStatement(
                    "SELECT id, table_name, op, schema_version, status, event_id, payload"
                            + " FROM jl_data01.search_sync_outbox WHERE pk = ? ORDER BY id DESC LIMIT 1")) {
                ps.setString(1, cidHex);
                try (ResultSet rs = ps.executeQuery()) {
                    assertTrue(rs.next(), "outbox U 事件应已写入");
                    outboxId = rs.getLong(1);
                    assertEquals(2, rs.getInt(2));
                    assertEquals(2, rs.getInt(3));
                    assertEquals(2, rs.getInt(4));
                    assertEquals(0, rs.getInt(5));
                    assertNotNull(rs.getObject(6));
                    assertTrue(rs.getString(7).contains(plate));
                }
            }

            // 4) 重放同一事件集（点集完全一致）：判 REPLAY —— 不删不插、version_no 不递增、不产空版本
            row.setPreviousExtime(Instant.parse("2025-10-31T02:30:00Z"));
            TrailFittingJdbcSink sink2 = new TrailFittingJdbcSink(options);
            sink2.initForTest(0);
            sink2.write(row, null);
            sink2.close();

            try (PreparedStatement ps = conn.prepareStatement(
                    "SELECT count(*), max(version_no) FROM jl_data01.zdata_trail_fitting WHERE cid = decode(?, 'hex')")) {
                ps.setString(1, cidHex);
                try (ResultSet rs = ps.executeQuery()) {
                    rs.next();
                    assertEquals(1, rs.getInt(1), "同 cid 重写应幂等（旧行先删再插）");
                    assertEquals(1, rs.getInt(2), "重放不递增版本");
                }
            }
            try (PreparedStatement ps = conn.prepareStatement(
                    "SELECT count(*) FROM jl_data01.zdata_trail_fitting_patch WHERE cid = ?::uuid")) {
                ps.setString(1, cidHex);
                try (ResultSet rs = ps.executeQuery()) {
                    rs.next();
                    assertEquals(0, rs.getInt(1), "REPLAY 不产生 patch 版本");
                }
            }
            assertTrue(outboxId > 0);

            // 5) 补点（点集为超集）：version_no 1→2、写 patch 增量行（added=1/removed=0）、
            //    锚点表落行，当前态仍只有 1 行（旧行按锚点窗口删除后重插）
            String[] withLatePoint = new String[row.getTrailpoints().length + 1];
            System.arraycopy(row.getTrailpoints(), 0, withLatePoint, 0, row.getTrailpoints().length);
            withLatePoint[withLatePoint.length - 1] =
                    "{\"captureTime\":\"2026-12-26T10:25:00.000+08:00\",\"stateType\":\"ZdTrails:StationCapture\","
                            + "\"platenumber\":\"赣K05828\",\"locationId\":\"G1517360580030\","
                            + "\"locationCode\":\"station:G1517360580030\","
                            + "\"pointUuid\":\"1b2c3d4e-5f60-4712-8899-aabbccddeeff\",\"direction\":true}";
            row.setTrailpoints(withLatePoint);
            TrailFittingJdbcSink sink3 = new TrailFittingJdbcSink(options);
            sink3.initForTest(0);
            sink3.write(row, null);
            sink3.close();

            try (PreparedStatement ps = conn.prepareStatement(
                    "SELECT count(*), max(version_no), max(point_count) FROM jl_data01.zdata_trail_fitting"
                            + " WHERE cid = decode(?, 'hex')")) {
                ps.setString(1, cidHex);
                try (ResultSet rs = ps.executeQuery()) {
                    rs.next();
                    assertEquals(1, rs.getInt(1), "补点后当前态仍应只有 1 行");
                    assertEquals(2, rs.getInt(2), "补点应递增版本号");
                    assertEquals(3, rs.getInt(3));
                }
            }
            try (PreparedStatement ps = conn.prepareStatement(
                    "SELECT version_no, reason, removed_count, added_count,"
                            + " jsonb_array_length(jl_data01.opt2_trailpoints_json(added_points, NULL)::jsonb)"
                            + " FROM jl_data01.zdata_trail_fitting_patch WHERE cid = ?::uuid")) {
                ps.setString(1, cidHex);
                try (ResultSet rs = ps.executeQuery()) {
                    assertTrue(rs.next(), "补点应写 patch 增量行");
                    assertEquals(2, rs.getInt(1));
                    assertEquals("LATE_POINT", rs.getString(2));
                    assertEquals(0, rs.getInt(3));
                    assertEquals(1, rs.getInt(4));
                    assertEquals(1, rs.getInt(5), "patch 只存新增点");
                }
            }
            try (PreparedStatement ps = conn.prepareStatement(
                    "SELECT count(*) FROM jl_data01.zdata_trail_cid_anchor WHERE cid = ?::uuid")) {
                ps.setString(1, cidHex);
                try (ResultSet rs = ps.executeQuery()) {
                    rs.next();
                    assertEquals(1, rs.getInt(1), "锚点表应落一行");
                }
            }
        } finally {
            try (Connection conn = DriverManager.getConnection(URL, USER, PASSWORD)) {
                cleanup(conn, cidHex);
            }
        }
    }

    @Test
    void reencodesMigratedRowsByteIdentical() throws Exception {
        // 迁移脚本（Python）写入的真实行：Java decodeAny → encodeV2 必须逐字节还原
        int checked = 0;
        try (Connection conn = DriverManager.getConnection(URL, USER, PASSWORD);
             PreparedStatement ps = conn.prepareStatement(
                     "SELECT trailpoints_bin FROM jl_data01.zdata_trail_fitting"
                             + " WHERE trailpoints_bin IS NOT NULL AND point_count >= 5 ORDER BY extime LIMIT 5");
             ResultSet rs = ps.executeQuery()) {
            while (rs.next()) {
                byte[] blob = rs.getBytes(1);
                List<BinaryPoint> pts = TrailPointBinaryCodec.decodeAny(blob);
                byte[] reencoded = TrailPointBinaryCodec.encodeV2(pts);
                org.junit.jupiter.api.Assertions.assertArrayEquals(blob, reencoded,
                        "Java 重编码应与 Python 迁移写入的字节完全一致");
                checked++;
            }
        }
        assertTrue(checked > 0, "应至少校验到 1 条迁移行");
    }

    private static void cleanup(Connection conn, String cidHex) throws Exception {
        try (PreparedStatement ps = conn.prepareStatement(
                "DELETE FROM jl_data01.zdata_trail_fitting WHERE cid = decode(?, 'hex')")) {
            ps.setString(1, cidHex);
            ps.executeUpdate();
        }
        try (PreparedStatement ps = conn.prepareStatement(
                "DELETE FROM jl_data01.search_sync_outbox WHERE pk = ?")) {
            ps.setString(1, cidHex);
            ps.executeUpdate();
        }
        try (PreparedStatement ps = conn.prepareStatement(
                "DELETE FROM jl_data01.zdata_trail_fitting_patch WHERE cid = ?::uuid")) {
            ps.setString(1, cidHex);
            ps.executeUpdate();
        }
        try (PreparedStatement ps = conn.prepareStatement(
                "DELETE FROM jl_data01.zdata_trail_cid_anchor WHERE cid = ?::uuid")) {
            ps.setString(1, cidHex);
            ps.executeUpdate();
        }
    }
}
