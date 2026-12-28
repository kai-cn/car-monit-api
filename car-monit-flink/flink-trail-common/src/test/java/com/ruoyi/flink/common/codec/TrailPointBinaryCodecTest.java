/*
 * @description opt2 轨迹点二进制编解码测试：v2 字节流与 Python 侧
 *              migrate_opt2.encode_trailpoints_v2 逐字节一致；v1 兼容解码；
 *              TrailPoint(JSON) → v2 的位置解析/坐标回退/状态扩展位映射正确。
 * @author WorkBuddy AI
 * @date 2026-12-26
 */
package com.ruoyi.flink.common.codec;

import com.ruoyi.flink.common.codec.TrailPointBinaryCodec.BinaryPoint;
import com.ruoyi.flink.common.codec.TrailPointBinaryCodec.ResolvedLocation;
import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.model.TrailPoint;
import org.junit.jupiter.api.Test;

import java.time.Instant;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class TrailPointBinaryCodecTest {

    /** Python: migrate_opt2.encode_trailpoints_v2(3 个含负增量/限速/坐标缺失/扩展 state 的点) */
    private static final String VECTOR_HEX =
            "0203d0e2a5d8b366000102030405060708090a0b0c0d0e0fee03968dca6e92c3be1b3c05904e10"
            + "1112131415161718191a1b1c1d1e1fc305feb6e601979734fe03bfb802ffffffffffffffffffffffffffffffff"
            + "f20a93c4b070f9ab8a1bff34";

    /** Python: TrailPoint JSON 2 点（ServiceAreaCapture + 坐标缺失回退 + FeeRecord）编码结果 */
    private static final String VECTOR2_HEX =
            "0202d0e2a5d8b3660cd1353dc8894cad89e7b7df599ce7aaf20a968dca6e92c3be1bff15a8c002"
            + "ea025d4d8ab546b2bcc39f080699322bc305feb6e6019797345800";

    private static byte[] hex(String s) {
        byte[] out = new byte[s.length() / 2];
        for (int i = 0; i < out.length; i++) {
            out[i] = (byte) Integer.parseInt(s.substring(i * 2, i * 2 + 2), 16);
        }
        return out;
    }

    private static String toHex(byte[] bytes) {
        StringBuilder sb = new StringBuilder(bytes.length * 2);
        for (byte b : bytes) {
            sb.append(String.format("%02x", b & 0xFF));
        }
        return sb.toString();
    }

    private static List<BinaryPoint> vectorPoints() {
        List<BinaryPoint> pts = new ArrayList<BinaryPoint>();
        pts.add(new BinaryPoint(1759284345000L, hex("000102030405060708090a0b0c0d0e0f"), 494L,
                115950411, 28823753, 60, 1, 1, 0));
        byte[] u2 = new byte[16];
        for (int i = 0; i < 16; i++) {
            u2[i] = (byte) (16 + i);
        }
        pts.add(new BinaryPoint(1759284350000L, u2, 707L, 117838090, 28396285, 300, 3, 0, 0));
        byte[] u3 = new byte[16];
        Arrays.fill(u3, (byte) 0xFF);
        pts.add(new BinaryPoint(1759284330000L, u3, 1394L, 0, 0, -1, 0, 1, 3));
        return pts;
    }

    @Test
    void v2EncodeMatchesPythonByteForByte() {
        byte[] blob = TrailPointBinaryCodec.encodeV2(vectorPoints());
        assertThat(toHex(blob)).isEqualTo(VECTOR_HEX);
    }

    @Test
    void v2DecodeRoundTrip() {
        byte[] blob = hex(VECTOR_HEX);
        List<BinaryPoint> pts = TrailPointBinaryCodec.decodeV2(blob);
        assertThat(pts).hasSize(3);
        BinaryPoint p0 = pts.get(0);
        assertThat(p0.getTMs()).isEqualTo(1759284345000L);
        assertThat(p0.getUuid16()).isEqualTo(hex("000102030405060708090a0b0c0d0e0f"));
        assertThat(p0.getLocId()).isEqualTo(494L);
        assertThat(p0.getLonI()).isEqualTo(115950411);
        assertThat(p0.getLatI()).isEqualTo(28823753);
        assertThat(p0.getSpeed()).isEqualTo(60);
        assertThat(p0.getState()).isEqualTo(1);
        assertThat(p0.getDirection()).isEqualTo(1);
        assertThat(p0.getFlags()).isEqualTo(0);
        assertThat(p0.stateIndex()).isEqualTo(1);

        BinaryPoint p1 = pts.get(1);
        assertThat(p1.getTMs()).isEqualTo(1759284350000L);
        assertThat(p1.getSpeed()).isEqualTo(254); // 300 限幅到 254
        assertThat(p1.stateIndex()).isEqualTo(3);

        BinaryPoint p2 = pts.get(2);
        assertThat(p2.getTMs()).isEqualTo(1759284330000L);
        assertThat(p2.getLonI()).isEqualTo(0);
        assertThat(p2.getLatI()).isEqualTo(0);
        assertThat(p2.getSpeed()).isEqualTo(-1);
        assertThat(p2.getFlags()).isEqualTo(3);
        assertThat(p2.coordinateMissing()).isTrue();
        assertThat(p2.stateIndex()).isEqualTo(4); // state=0 + flags bit0=1 → 扩展索引 4

        assertThat(toHex(TrailPointBinaryCodec.encodeV2(pts))).isEqualTo(VECTOR_HEX);
    }

    @Test
    void v1EncodeDecodeRoundTrip() {
        List<BinaryPoint> pts = new ArrayList<BinaryPoint>();
        pts.add(new BinaryPoint(1759284345000L, hex("0cd1353dc8894cad89e7b7df599ce7aa"), 494L,
                115950411, 28823753, 60, 1, 0, 3));
        byte[] blob = TrailPointBinaryCodec.encodeV1(pts);
        assertThat(blob.length).isEqualTo(2 + 41);
        assertThat(blob[0] & 0xFF).isEqualTo(1);
        List<BinaryPoint> decoded = TrailPointBinaryCodec.decodeAny(blob);
        assertThat(decoded).hasSize(1);
        assertThat(decoded.get(0).getTMs()).isEqualTo(1759284345000L);
        assertThat(decoded.get(0).getUuid16()).isEqualTo(pts.get(0).getUuid16());
        assertThat(decoded.get(0).getLocId()).isEqualTo(494L);
        assertThat(decoded.get(0).getSpeed()).isEqualTo(60);
    }

    @Test
    void trailPointsJsonToV2MatchesPythonVector() {
        final Map<String, ResolvedLocation> byCode = new HashMap<String, ResolvedLocation>();
        byCode.put("gantry:1394", new ResolvedLocation(1394L, 115950411, 28823753));
        byCode.put("gantry:707", new ResolvedLocation(707L, 117838090, 28396285));

        TrailPoint a = new TrailPoint();
        a.setPointUuid("0cd1353d-c889-4cad-89e7-b7df599ce7aa");
        a.setStateType(StateType.SERVICE_AREA_CAPTURE); // idx=5 → state=1, flags bit0=1
        a.setCaptureTime(Instant.parse("2025-10-01T02:05:45Z"));
        a.setLocationCode("gantry:1394");
        a.setLon(115.950411D);
        a.setLat(28.823753D);
        a.setDirection(Boolean.TRUE);

        TrailPoint b = new TrailPoint();
        b.setPointUuid("ea025d4d-8ab5-46b2-bcc3-9f080699322b");
        b.setStateType(StateType.FEE_RECORD); // idx=0
        b.setCaptureTime(Instant.parse("2025-10-01T02:06:05.500Z"));
        b.setLocationCode("gantry:707");
        // lon/lat 缺失 → 用 dim_location 回退坐标
        b.setSpeed(88);
        b.setDirection(Boolean.FALSE);

        TrailPoint unmatched = new TrailPoint();
        unmatched.setPointUuid("11111111111111111111111111111111");
        unmatched.setStateType(StateType.GANTRY_CAPTURE);
        unmatched.setCaptureTime(Instant.parse("2025-10-01T02:06:10Z"));
        unmatched.setLocationCode("gantry:missing");

        byte[] blob = TrailPointBinaryCodec.encodeTrailPointsV2(Arrays.asList(a, b, unmatched),
                new TrailPointBinaryCodec.LocationResolver() {
                    @Override
                    public ResolvedLocation resolve(TrailPoint point) {
                        return byCode.get(point.getLocationCode());
                    }
                });
        assertThat(toHex(blob)).isEqualTo(VECTOR2_HEX);
        List<BinaryPoint> decoded = TrailPointBinaryCodec.decodeAny(blob);
        assertThat(decoded).hasSize(2);
        assertThat(decoded.get(0).stateIndex()).isEqualTo(5);
        assertThat(decoded.get(0).getSpeed()).isEqualTo(-1);
        assertThat(decoded.get(1).getSpeed()).isEqualTo(88);
        assertThat(decoded.get(1).getLonI()).isEqualTo(117838090);
        assertThat(decoded.get(1).getLatI()).isEqualTo(28396285);
    }

    @Test
    void nonUuidBusinessKeyFoldsDeterministicallyWithoutDroppingPoints() {
        byte[] hex = TrailPointBinaryCodec.pointUuid16("a9735934-c7a2-4151-9fc8-d15fbe6a2c76");
        assertThat(hex).isEqualTo(new byte[]{
                (byte) 0xa9, (byte) 0x73, 0x59, 0x34, (byte) 0xc7, (byte) 0xa2, 0x41, 0x51,
                (byte) 0x9f, (byte) 0xc8, (byte) 0xd1, 0x5f, (byte) 0xbe, 0x6a, (byte) 0x2c, 0x76});
        byte[] folded1 = TrailPointBinaryCodec.pointUuid16("1029052209");
        byte[] folded2 = TrailPointBinaryCodec.pointUuid16("1029052209");
        byte[] other = TrailPointBinaryCodec.pointUuid16("E12345");
        assertThat(folded1).hasSize(16).isEqualTo(folded2).isNotEqualTo(other);
        assertThat(TrailPointBinaryCodec.parseUuid16("1029052209")).isNull(); // 严格 hex 解析保持原语义

        TrailPoint p = new TrailPoint();
        p.setPointUuid("1029052209");
        p.setStateType(StateType.FEE_RECORD);
        p.setCaptureTime(Instant.parse("2025-10-01T03:00:00Z"));
        p.setLocationCode("gantry:G151736058000810010");
        byte[] blob = TrailPointBinaryCodec.encodeTrailPointsV2(
                java.util.Collections.singletonList(p),
                point -> new ResolvedLocation(1394, 115950411, 28823753));
        assertThat(TrailPointBinaryCodec.decodeV2(blob)).hasSize(1);
        assertThat(TrailPointBinaryCodec.decodeV2(blob).get(0).getUuid16()).isEqualTo(folded1);
    }

    @Test
    void rejectsBadInput() {
        assertThatThrownBy(() -> TrailPointBinaryCodec.decodeAny(new byte[]{9, 0}))
                .isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> TrailPointBinaryCodec.decodeV2(new byte[]{2, 1, 0}))
                .isInstanceOf(IllegalArgumentException.class);
        List<BinaryPoint> tooMany = new ArrayList<BinaryPoint>();
        for (int i = 0; i < 256; i++) {
            tooMany.add(new BinaryPoint(0L, new byte[16], 1L, 0, 0, -1, 0, 0, 0));
        }
        assertThatThrownBy(() -> TrailPointBinaryCodec.encodeV2(tooMany))
                .isInstanceOf(IllegalArgumentException.class);
    }

    @Test
    void fastScaleCoordAndParseUuidMatchReference() {
        java.util.Random rnd = new java.util.Random(20261228);
        for (int i = 0; i < 200000; i++) {
            // 真实经纬度范围 + 6 位小数及半值边界
            double lon = 110.0 + rnd.nextDouble() * 20.0;
            double lat = 24.0 + rnd.nextDouble() * 18.0;
            if (i % 10 == 0) {
                lon = Math.round(lon * 1e6 + 0.5) / 1e6 + 0.0000005;
                lat = -(Math.round(lat * 1e6 + 0.5) / 1e6 + 0.0000005);
            }
            assertThat(TrailPointBinaryCodec.scaleCoord(lon))
                    .as("lon=%s", lon).isEqualTo(TrailPointBinaryCodec.scaleCoordReference(lon));
            assertThat(TrailPointBinaryCodec.scaleCoord(lat))
                    .as("lat=%s", lat).isEqualTo(TrailPointBinaryCodec.scaleCoordReference(lat));
        }
        // 36 字符标准 UUID 快路径 vs replace("-") 慢路径
        for (int i = 0; i < 10000; i++) {
            java.util.UUID u = new java.util.UUID(rnd.nextLong(), rnd.nextLong());
            String raw = u.toString();
            assertThat(TrailPointBinaryCodec.parseUuid16(raw))
                    .isEqualTo(TrailPointBinaryCodec.parseUuid16(raw.replace("-", "").trim()));
        }
    }
}
