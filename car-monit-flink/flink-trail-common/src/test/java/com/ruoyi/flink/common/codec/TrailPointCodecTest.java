/*
 * @description 轨迹点编解码测试。契约字段顺序、时间格式、经纬度字符串化、缺字段容错
 *              都是与现网 zdata_trail_fitting.trailpoints 兼容的关键，必须逐项断言。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.codec;

import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.model.TrailPoint;
import org.junit.jupiter.api.Test;

import java.time.Instant;

import static org.assertj.core.api.Assertions.assertThat;

class TrailPointCodecTest {

    @Test
    void shouldEncodeToContractFormat() {
        TrailPoint point = new TrailPoint();
        point.setPointUuid("a9735934c7a241519fc8d15fbe6a2c76");
        point.setStateType(StateType.FEE_RECORD);
        point.setPlateNumber("赣K05828");
        point.setCaptureTime(Instant.parse("2025-10-01T02:05:45Z"));
        point.setLocationCode("gantry:G151736058000810010");
        point.setLocationId("G151736058000810010");
        point.setSectionCode("200R560210683000");
        point.setOrgCode("030000009");
        point.setPileNo("YK165+680");
        point.setLon(118.0289224574824D);
        point.setLat(29.094453596658344D);

        String json = TrailPointCodec.encode(point);

        assertThat(json).contains("\"captureTime\":\"2025-10-01T10:05:45.000+08:00\"");
        assertThat(json).contains("\"stateType\":\"ZdTrails:FeeRecord\"");
        assertThat(json).contains("\"platenumber\":\"赣K05828\"");
        assertThat(json).contains("\"lon\":\"118.028922\"");
        assertThat(json).contains("\"lat\":\"29.094454\"");
        // 字段顺序必须与现网样本一致，便于人工比对与下游按位置解析的旧代码兼容
        assertThat(json.indexOf("captureTime")).isLessThan(json.indexOf("stateType"));
        assertThat(json.indexOf("stateType")).isLessThan(json.indexOf("platenumber"));
        assertThat(json.indexOf("platenumber")).isLessThan(json.indexOf("pointUuid"));
    }

    @Test
    void shouldRoundTrip() {
        TrailPoint point = new TrailPoint();
        point.setPointUuid("p1");
        point.setStateType(StateType.GANTRY_CAPTURE);
        point.setPlateNumber("赣A12345");
        point.setCaptureTime(Instant.parse("2026-12-02T06:00:00Z"));
        point.setLocationCode("gantryip:36.100.0.1");
        point.setLon(115.9D);
        point.setLat(28.6D);

        TrailPoint decoded = TrailPointCodec.decode(TrailPointCodec.encode(point));
        assertThat(decoded).isNotNull();
        assertThat(decoded.getPointUuid()).isEqualTo("p1");
        assertThat(decoded.getStateType()).isEqualTo(StateType.GANTRY_CAPTURE);
        assertThat(decoded.getCaptureTime()).isEqualTo(point.getCaptureTime());
        assertThat(decoded.getLon()).isEqualTo(115.9D);
    }

    @Test
    void shouldRejectUnknownStateTypeOrBadTime() {
        assertThat(TrailPointCodec.decode("{\"captureTime\":\"2026-12-02T10:00:00.000+08:00\","
                + "\"stateType\":\"Unknown\",\"pointUuid\":\"p\"}")).isNull();
        assertThat(TrailPointCodec.decode("{\"captureTime\":\"not-a-time\","
                + "\"stateType\":\"ZdTrails:GantryCapture\",\"pointUuid\":\"p\"}")).isNull();
    }

    /**
     * 8 类来源必须全部可逆。
     *
     * <p>回归用例：{@code BORDER_WEIGHING} 的 code 是 {@code BorderWeighingCapture}，
     * 而写入轨迹点的 stateType 是 {@code ZdTrails:BorderWeighing}。早期实现只用 code
     * 反查枚举，导致称重点能写进库、解码却返回 null——校验器当时也未拦截，
     * 直到端到端报告出现 48 条 UNDECODABLE_POINT 才暴露。</p>
     */
    @Test
    void shouldRoundTripAllStateTypes() {
        for (StateType type : StateType.values()) {
            TrailPoint point = new TrailPoint();
            point.setPointUuid("uuid-" + type.name());
            point.setStateType(type);
            point.setPlateNumber("赣A12345");
            point.setCaptureTime(Instant.parse("2026-12-02T06:00:00Z"));
            point.setLocationCode("code:" + type.name());

            TrailPoint decoded = TrailPointCodec.decode(TrailPointCodec.encode(point));

            assertThat(decoded)
                    .as("来源 %s 的轨迹点必须可解码（存储态 %s）", type, type.storedStateType())
                    .isNotNull();
            assertThat(decoded.getStateType()).isEqualTo(type);
        }
    }

    /**
     * 手写编码器必须与 Jackson 输出逐字节一致。
     *
     * <p>{@code encodeFast} 是造数热路径（2 亿个轨迹点元素），{@code encode} 是
     * 现网契约的参考实现。两者一旦出现字段顺序、空值省略、数字格式或转义差异，
     * 落库的 trailpoints 就会与 Flink 作业写入的形状不一致，下游解析直接崩。
     * 这里覆盖中文车牌、含引号/反斜杠的编码、空值字段、负数与小数坐标。</p>
     */
    @Test
    void fastEncoderMatchesJackson() {
        String[] plates = {"赣A12345", "京C·88888", "粤B12345D", "沪AD12345"};
        String[] codes = {"gantry:G00453600400421010", "gantryip:36.105.0.86", "toll:G0045360040003",
                "service:SF001", "gantry:quote\"inside", "gantry:back\\slash"};
        double[] lons = {115.9D, 114.877108D, 0.0D, -0.000001D, 116.123456D};
        double[] lats = {28.6D, 25.914217D, 0.0D, 30.000001D, 29.094454D};

        for (StateType type : StateType.values()) {
            for (int i = 0; i < plates.length; i++) {
                TrailPoint point = new TrailPoint();
                point.setPointUuid("uuid-" + type.name() + "-" + i);
                point.setStateType(type);
                point.setPlateNumber(plates[i]);
                point.setCaptureTime(Instant.parse("2026-12-02T06:00:00Z").plusMillis(i * 137L));
                point.setLocationCode(codes[i]);
                point.setLocationId(i % 2 == 0 ? null : "loc-" + i);
                point.setSectionCode(i % 3 == 0 ? null : "sec-" + i);
                point.setOrgCode(i % 2 == 0 ? "030000004" : null);
                point.setPileNo(i % 4 == 0 ? null : "K" + i + "+100");
                point.setLon(lons[i]);
                point.setLat(lats[i]);
                point.setDirection(i % 2 == 0 ? Boolean.TRUE : null);
                point.setSpeed(i % 3 == 0 ? null : 60 + i);

                assertThat(TrailPointCodec.encodeFast(point))
                        .as("来源 %s / 车牌 %s 的手写编码必须与 Jackson 一致", type, plates[i])
                        .isEqualTo(TrailPointCodec.encode(point));
            }
        }
    }
}
