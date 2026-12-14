/*
 * @description IotdaMessage 解析测试。重点覆盖「字段名不统一」与「body 结构有两种」这两类
 *              真实世界的脏数据，以及类型识别失败时必须返回 null 而不是猜一个。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.iotda;

import com.ruoyi.flink.common.enumtype.StateType;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Nested;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.junit.jupiter.params.provider.ValueSource;

import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;

class IotdaMessageTest {

    @Nested
    @DisplayName("非法输入")
    class InvalidInput {

        @ParameterizedTest
        @ValueSource(strings = {"", "   ", "not-json", "{", "[]", "null", "\"text\"", "123"})
        @DisplayName("非对象或非法 JSON 一律返回 null，交给调用方进 DLQ")
        void returnsNullForGarbage(String json) {
            assertThat(IotdaMessage.parse(json)).isNull();
        }

        @Test
        @DisplayName("null 输入返回 null")
        void returnsNullForNull() {
            assertThat(IotdaMessage.parse(null)).isNull();
        }

        @Test
        @DisplayName("有外壳但没有任何业务字段时返回 null")
        void returnsNullWhenNoPayload() {
            String json = "{\"resource\":\"device.message\",\"notify_data\":{\"body\":{}}}";
            assertThat(IotdaMessage.parse(json)).isNull();
        }
    }

    @Nested
    @DisplayName("两种 body 结构")
    class BodyShapes {

        @Test
        @DisplayName("属性上报：业务字段在 body.data.properties")
        void parsesPropertyReport() {
            String json = IotdaFixtures.propertyReport("GantryCapture",
                    IotdaFixtures.gantryCapture(), IotdaFixtures.EVENT_TIME);

            IotdaMessage msg = IotdaMessage.parse(json);

            assertThat(msg).isNotNull();
            assertThat(msg.serviceId()).isEqualTo("GantryCapture");
            assertThat(msg.deviceId()).isEqualTo(IotdaFixtures.DEVICE_ID);
            assertThat(msg.productId()).isEqualTo(IotdaFixtures.PRODUCT_ID);
            assertThat(msg.payload()).containsEntry("gantrycode", "G000135001000100010");
            // properties 里的业务字段必须原样保留，不能被 service_id/data 污染
            assertThat(msg.payload()).doesNotContainKeys("service_id", "data", "topic");
        }

        @Test
        @DisplayName("消息上报：业务字段在 body.content")
        void parsesMessageReport() {
            String json = IotdaFixtures.messageReport(IotdaFixtures.gantryCapture(), "GantryCapture");

            IotdaMessage msg = IotdaMessage.parse(json);

            assertThat(msg).isNotNull();
            assertThat(msg.resource()).isEqualTo("device.message");
            assertThat(msg.event()).isEqualTo("report");
            assertThat(msg.payload()).containsEntry("datauuid", "uuid-gantry-0001");
            assertThat(msg.payload()).doesNotContainKeys("topic", "content");
        }

        @Test
        @DisplayName("真实转发报文：业务字段在 body.content.content，必须拆两层")
        void parsesRealForwardedShape() {
            String json = IotdaFixtures.realForwardedMessageReport(
                    IotdaFixtures.gantryCapture(), "GantryCapture");

            IotdaMessage msg = IotdaMessage.parse(json);

            assertThat(msg).isNotNull();
            // 拆对了才有业务字段；拆错的话这里是 [name, id, content]
            assertThat(msg.payload()).containsEntry("gantrycode", "G000135001000100010");
            assertThat(msg.payload()).containsEntry("platenumber", "赣B21E85");
            assertThat(msg.payload()).doesNotContainKeys("name", "id");
            // 类型提示在业务层
            assertThat(msg.payload()).containsKey("service_id");
            assertThat(msg.resolveStateType()).isEqualTo(StateType.GANTRY_CAPTURE);
            assertThat(msg.deviceId()).isEqualTo(IotdaFixtures.DEVICE_ID);
        }

        @Test
        @DisplayName("真实报文的 event_time_ms / request_id 等额外字段不影响解析")
        void toleratesExtraTopLevelFields() {
            String json = IotdaFixtures.realForwardedMessageReport(
                    IotdaFixtures.feeRecord(), "FeeRecord");

            IotdaMessage msg = IotdaMessage.parse(json);

            assertThat(msg.resolveStateType()).isEqualTo(StateType.FEE_RECORD);
            assertThat(msg.resolveEventTime()).isEqualTo(IotdaFixtures.EVENT_INSTANT);
            assertThat(msg.payload()).containsEntry("vehicleplate", "赣B21E85_0");
        }

        @Test
        @DisplayName("业务字段里恰好叫 content 的对象不会被误当信封拆掉")
        void doesNotUnwrapBusinessContent() {
            Map<String, Object> business = IotdaFixtures.gantryCapture();
            Map<String, Object> nested = new LinkedHashMap<String, Object>();
            nested.put("nested", "value");
            business.put("content", nested);

            // 用 messageReportWithTopic 构造：body.content = business，外层没有 name/id
            String json = IotdaFixtures.messageReportWithTopic(business,
                    "$oc/devices/x/user/traffic/GantryCapture", IotdaFixtures.EVENT_TIME);

            IotdaMessage msg = IotdaMessage.parse(json);

            // 没被拆，业务字段完整保留
            assertThat(msg.payload()).containsEntry("gantrycode", "G000135001000100010");
            assertThat(msg.payload()).containsKey("content");
            assertThat(msg.resolveStateType()).isEqualTo(StateType.GANTRY_CAPTURE);
        }

        @Test
        @DisplayName("兜底：body 本身就是业务字段时也能解析")
        void parsesFlatBody() {
            String json = "{\"notify_data\":{\"body\":{"
                    + "\"device_id\":\"" + IotdaFixtures.DEVICE_ID + "\","
                    + "\"datauuid\":\"flat-0001\","
                    + "\"service_id\":\"GantryCapture\"}}}";

            IotdaMessage msg = IotdaMessage.parse(json);

            assertThat(msg).isNotNull();
            assertThat(msg.deviceId()).isEqualTo(IotdaFixtures.DEVICE_ID);
            assertThat(msg.payload()).containsEntry("datauuid", "flat-0001");
            // topic / service_id / data 是外壳字段，兜底时必须剔除，否则会污染业务 payload；
            // device_id 保留——部分 ODS 表本身就把它当业务字段用。
            assertThat(msg.payload()).doesNotContainKeys("service_id", "topic", "data");
            assertThat(msg.resolveStateType()).isEqualTo(StateType.GANTRY_CAPTURE);
        }
    }

    @Nested
    @DisplayName("事件类型识别")
    class StateTypeResolution {

        @ParameterizedTest(name = "{0} → {1}")
        @CsvSource({
                "GantryCapture,      GANTRY_CAPTURE",
                "ProvCapture,        PROV_CAPTURE",
                "BorderWeighingCapture, BORDER_WEIGHING",
                "StationCapture,     STATION_CAPTURE",
                "ServiceAreaCapture, SERVICE_AREA_CAPTURE",
                "FeeRecord,          FEE_RECORD",
                "FeeStationEnter,    FEE_STATION_ENTER",
                "FeeStationExit,     FEE_STATION_EXIT"
        })
        @DisplayName("service_id 用业务 code 能识别 8 类事件")
        void resolvesByServiceId(String serviceId, StateType expected) {
            String json = IotdaFixtures.propertyReport(serviceId,
                    IotdaFixtures.gantryCapture(), IotdaFixtures.EVENT_TIME);
            assertThat(IotdaMessage.parse(json).resolveStateType()).isEqualTo(expected);
        }

        @ParameterizedTest(name = "{0} → {1}")
        @CsvSource({
                "ZdTrails:GantryCapture,      GANTRY_CAPTURE",
                "ZdTrails:ProvCapture,        PROV_CAPTURE",
                "ZdTrails:BorderWeighing,     BORDER_WEIGHING",
                "ZdTrails:StationCapture,     STATION_CAPTURE",
                "ZdTrails:ServiceAreaCapture, SERVICE_AREA_CAPTURE",
                "ZdTrails:FeeRecord,          FEE_RECORD",
                "ZdTrails:FeeStationEnter,    FEE_STATION_ENTER",
                "ZdTrails:FeeStationExit,     FEE_STATION_EXIT"
        })
        @DisplayName("datasource 用 ZdTrails: 存储态写法也能识别")
        void resolvesByStoredPrefix(String datasource, StateType expected) {
            Map<String, Object> payload = new LinkedHashMap<String, Object>();
            payload.put("datasource", datasource);
            payload.put("datauuid", "x-1");
            // topic 故意不带类型名，逼它走 payload 提示
            String json = IotdaFixtures.messageReportWithTopic(payload,
                    "$oc/devices/" + IotdaFixtures.DEVICE_ID + "/sys/messages/up",
                    IotdaFixtures.EVENT_TIME);
            assertThat(IotdaMessage.parse(json).resolveStateType()).isEqualTo(expected);
        }

        @Test
        @DisplayName("省界称重的 dataSource（大写 S）必须能识别")
        void resolvesCamelCaseDataSource() {
            Map<String, Object> payload = IotdaFixtures.borderWeighing();
            String json = IotdaFixtures.messageReportWithTopic(payload,
                    "$oc/devices/" + IotdaFixtures.DEVICE_ID + "/sys/messages/up",
                    IotdaFixtures.EVENT_TIME);

            IotdaMessage msg = IotdaMessage.parse(json);

            assertThat(msg.serviceId()).isEqualTo("ZdTrails:BorderWeighing");
            assertThat(msg.resolveStateType()).isEqualTo(StateType.BORDER_WEIGHING);
        }

        @Test
        @DisplayName("没有 datasource 时靠 topic 里的类型名兜底（服务区抓拍）")
        void resolvesFromTopic() {
            String json = IotdaFixtures.messageReport(
                    IotdaFixtures.serviceAreaCapture(), "ServiceAreaCapture");

            IotdaMessage msg = IotdaMessage.parse(json);

            assertThat(msg.payload()).doesNotContainKey("datasource");
            assertThat(msg.resolveStateType()).isEqualTo(StateType.SERVICE_AREA_CAPTURE);
        }

        @Test
        @DisplayName("topic 与 payload 都不带类型时返回 null，不猜")
        void returnsNullWhenUnidentifiable() {
            Map<String, Object> payload = IotdaFixtures.serviceAreaCapture();
            String json = IotdaFixtures.messageReportWithTopic(payload,
                    "$oc/devices/" + IotdaFixtures.DEVICE_ID + "/sys/messages/up",
                    IotdaFixtures.EVENT_TIME);

            IotdaMessage msg = IotdaMessage.parse(json);

            assertThat(msg).isNotNull();
            assertThat(msg.resolveStateType()).isNull();
        }
    }

    @Nested
    @DisplayName("事件时间")
    class EventTime {

        @Test
        @DisplayName("IoTDA 紧凑格式 20261214T020000Z 解析为 UTC 时刻")
        void parsesCompactFormat() {
            String json = IotdaFixtures.messageReport(IotdaFixtures.gantryCapture(), "GantryCapture");

            Instant t = IotdaMessage.parse(json).resolveEventTime();

            assertThat(t).isEqualTo(IotdaFixtures.EVENT_INSTANT);
        }

        @Test
        @DisplayName("规则模板改成 ISO8601 时也要能解析")
        void parsesIso8601() {
            String json = IotdaFixtures.messageReportWithTopic(
                    IotdaFixtures.gantryCapture(),
                    "$oc/devices/x/user/traffic/GantryCapture",
                    "2026-12-14T02:00:00Z");

            assertThat(IotdaMessage.parse(json).resolveEventTime())
                    .isEqualTo(IotdaFixtures.EVENT_INSTANT);
        }

        @Test
        @DisplayName("带 +08:00 偏移的 ISO8601 同样等价")
        void parsesOffsetFormat() {
            String json = IotdaFixtures.messageReportWithTopic(
                    IotdaFixtures.gantryCapture(),
                    "$oc/devices/x/user/traffic/GantryCapture",
                    "2026-12-14T10:00:00+08:00");

            assertThat(IotdaMessage.parse(json).resolveEventTime())
                    .isEqualTo(IotdaFixtures.EVENT_INSTANT);
        }

        @Test
        @DisplayName("缺失时返回 null，由映射器退化到业务时间字段")
        void returnsNullWhenMissing() {
            String json = IotdaFixtures.messageReportWithTopic(
                    IotdaFixtures.gantryCapture(),
                    "$oc/devices/x/user/traffic/GantryCapture", null);

            assertThat(IotdaMessage.parse(json).resolveEventTime()).isNull();
        }

        @Test
        @DisplayName("格式不认识时返回 null 而不是抛异常")
        void returnsNullForUnparseable() {
            String json = IotdaFixtures.messageReportWithTopic(
                    IotdaFixtures.gantryCapture(),
                    "$oc/devices/x/user/traffic/GantryCapture", "14/12/2026 10:00");

            assertThat(IotdaMessage.parse(json).resolveEventTime()).isNull();
        }
    }
}
