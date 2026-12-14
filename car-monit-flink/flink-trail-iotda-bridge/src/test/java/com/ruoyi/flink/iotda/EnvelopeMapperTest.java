/*
 * @description 契约映射测试。以 contracts/unified-platform 下的 schema 与 golden 样本为
 *              「事实来源」，而不是以 EnvelopeMapper 的实现为事实来源——否则测试只会证明
 *              「代码和它自己一致」。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.iotda;

import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.time.TimeSupport;
import com.ruoyi.flink.common.util.Json;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Nested;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.Arguments;
import org.junit.jupiter.params.provider.MethodSource;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.time.Instant;
import java.util.Arrays;
import java.util.LinkedHashSet;
import java.util.Map;
import java.util.Set;
import java.util.regex.Pattern;
import java.util.stream.Stream;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.junit.jupiter.api.Assumptions.assumeTrue;

class EnvelopeMapperTest {

    /** 桥接接收时刻，比事件时间晚 5 秒——正常链路的样子。 */
    private static final Instant INGEST = IotdaFixtures.EVENT_INSTANT.plusSeconds(5);

    /** 契约 raw-envelope.v1 的 9 项必填（见 schema 的 required 数组）。 */
    private static final Set<String> REQUIRED = new LinkedHashSet<String>(Arrays.asList(
            "schemaVersion", "eventId", "sourceSystem", "sourceEventType", "sourceKey",
            "operation", "eventTime", "ingestTime", "payload"));

    /** {@code Dictionary.resolve} 支持的前缀白名单。 */
    private static final Pattern LOCATION_CODE =
            Pattern.compile("^(gantry|gantryip|toll|tollip|service|serviceip|border):\\S+$");

    /** 契约 schema 里 eventId 的 pattern。 */
    private static final Pattern EVENT_ID = Pattern.compile(
            "^(IOTDA|[A-Z][A-Z0-9_]*):[A-Za-z][A-Za-z0-9_]*:\\S+$");

    private final EnvelopeMapper mapper = new EnvelopeMapper();

    // ------------------------------------------------------------------
    // 8 类事件的正向映射
    // ------------------------------------------------------------------

    static Stream<Arguments> allTypes() {
        return Stream.of(
                Arguments.of("门架抓拍", IotdaFixtures.messageReport(
                                IotdaFixtures.gantryCapture(), "GantryCapture"),
                        StateType.GANTRY_CAPTURE, "uuid-gantry-0001",
                        "gantry:G000135001000100010", Boolean.FALSE),
                Arguments.of("省界抓拍", IotdaFixtures.messageReport(
                                IotdaFixtures.provCapture(), "ProvCapture"),
                        StateType.PROV_CAPTURE, "uuid-prov-0001",
                        "gantry:G000135001000100010", Boolean.TRUE),
                Arguments.of("省界称重", IotdaFixtures.messageReport(
                                IotdaFixtures.borderWeighing(), "BorderWeighingCapture"),
                        StateType.BORDER_WEIGHING, "uuid-border-0001",
                        // 省界称重没有门架编码，只能退化到 IP 索引
                        "gantryip:10.2.2.2", null),
                Arguments.of("收费站抓拍", IotdaFixtures.messageReport(
                                IotdaFixtures.stationCapture(), "StationCapture"),
                        StateType.STATION_CAPTURE, "uuid-station-0001",
                        "toll:S0001350010010", Boolean.TRUE),
                Arguments.of("服务区抓拍", IotdaFixtures.messageReport(
                                IotdaFixtures.serviceAreaCapture(), "ServiceAreaCapture"),
                        StateType.SERVICE_AREA_CAPTURE, "uuid-sa-0001",
                        // 服务区抓拍没有服务区编码，只能退化到 IP 索引
                        "serviceip:10.3.3.3", null),
                Arguments.of("计费交易", IotdaFixtures.messageReport(
                                IotdaFixtures.feeRecord(), "FeeRecord"),
                        StateType.FEE_RECORD, "9006",
                        "gantry:G000135001000100010", null),
                Arguments.of("入口流水", IotdaFixtures.messageReport(
                                IotdaFixtures.feeStationEnter(), "FeeStationEnter"),
                        StateType.FEE_STATION_ENTER, "E9007",
                        "toll:S0001350010010", null),
                Arguments.of("出口流水", IotdaFixtures.messageReport(
                                IotdaFixtures.feeStationExit(), "FeeStationExit"),
                        StateType.FEE_STATION_EXIT, "X9008",
                        // 必须取出口站，不能取入口站
                        "toll:S0001350020020", null));
    }

    @ParameterizedTest(name = "{0}")
    @MethodSource("allTypes")
    @DisplayName("8 类事件都能产出符合契约的信封")
    void mapsAllTypes(String label, String json, StateType type, String sourceKey,
                      String locationCode, Boolean direction) throws Exception {
        Map<String, Object> env = map(json);

        assertThat(env.get("stateType")).isEqualTo(type.code());
        assertThat(env.get("sourceEventType")).isEqualTo(type.code());
        assertThat(env.get("sourceKey")).isEqualTo(sourceKey);
        assertThat(env.get("locationCode")).isEqualTo(locationCode);
        assertThat(env.get("direction")).isEqualTo(direction);

        // 只有会产生轨迹点的类型才写 pointUuid
        assertThat(env.get("pointUuid")).isEqualTo(
                type.isCapturePoint() ? sourceKey : null);

        // eventId 必须满足 schema 的 pattern
        assertThat((String) env.get("eventId")).matches(EVENT_ID);
        assertThat((String) env.get("eventId"))
                .isEqualTo("IOTDA:" + type.code() + ":" + sourceKey);

        // locationCode 前缀必须在字典白名单内，否则下游解析不出经纬度
        if (locationCode != null) {
            assertThat(locationCode).matches(LOCATION_CODE);
        }
    }

    @ParameterizedTest(name = "{0}")
    @MethodSource("allTypes")
    @DisplayName("必填 9 项齐全且非空")
    void allRequiredFieldsPresent(String label, String json, StateType type, String sourceKey,
                                  String locationCode, Boolean direction) throws Exception {
        Map<String, Object> env = map(json);

        for (String field : REQUIRED) {
            assertThat(env)
                    .as("契约必填字段 %s", field)
                    .containsKey(field);
            assertThat(env.get(field))
                    .as("契约必填字段 %s 不能为 null", field)
                    .isNotNull();
        }
        assertThat(env.get("schemaVersion")).isEqualTo(1);
        assertThat(env.get("sourceSystem")).isEqualTo("HUAWEI_IOTDA");
        assertThat(env.get("sourceTopic")).isEqualTo("traffic.raw.v1");
        assertThat(env.get("operation")).isEqualTo("INSERT");
        // 无版本号时必须声明 SOURCE_VERSION_UNKNOWN，见 schema 的 allOf 第二条
        assertThat(env.get("sourceVersion")).isNull();
        assertThat(env.get("versionQuality")).isEqualTo("SOURCE_VERSION_UNKNOWN");
    }

    @ParameterizedTest(name = "{0}")
    @MethodSource("allTypes")
    @DisplayName("时间字段是合法的带偏移 ISO8601，且 ingestTime 不早于 eventTime")
    void timeFieldsAreConsistent(String label, String json, StateType type, String sourceKey,
                                 String locationCode, Boolean direction) throws Exception {
        Map<String, Object> env = map(json);

        String eventTime = (String) env.get("eventTime");
        String ingestTime = (String) env.get("ingestTime");

        assertThat(eventTime).isNotNull();
        assertThat(ingestTime).isNotNull();
        // 契约时间格式形如 2026-12-14T10:00:00.000+08:00
        assertThat(eventTime).matches("^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}\\.\\d{3}[+-]\\d{2}:\\d{2}$");

        Instant event = TimeSupport.parse(eventTime);
        Instant ingest = TimeSupport.parse(ingestTime);
        assertThat(event).isNotNull();
        assertThat(ingest).isNotNull();
        // 契约 T004
        assertThat(ingest).isAfterOrEqualTo(event);
    }

    // ------------------------------------------------------------------
    // 真实链路报文（业务字段在 body.content.content）
    // ------------------------------------------------------------------

    static Stream<Arguments> realMessages() {
        return Stream.of(
                Arguments.of("门架抓拍", IotdaFixtures.realForwardedMessageReport(
                                IotdaFixtures.gantryCapture(), "GantryCapture"),
                        StateType.GANTRY_CAPTURE, "uuid-gantry-0001",
                        "gantry:G000135001000100010"),
                Arguments.of("省界抓拍", IotdaFixtures.realForwardedMessageReport(
                                IotdaFixtures.provCapture(), "ProvCapture"),
                        StateType.PROV_CAPTURE, "uuid-prov-0001",
                        "gantry:G000135001000100010"),
                Arguments.of("省界称重", IotdaFixtures.realForwardedMessageReport(
                                IotdaFixtures.borderWeighing(), "BorderWeighingCapture"),
                        StateType.BORDER_WEIGHING, "uuid-border-0001",
                        "gantryip:10.2.2.2"),
                Arguments.of("收费站抓拍", IotdaFixtures.realForwardedMessageReport(
                                IotdaFixtures.stationCapture(), "StationCapture"),
                        StateType.STATION_CAPTURE, "uuid-station-0001",
                        "toll:S0001350010010"),
                Arguments.of("服务区抓拍", IotdaFixtures.realForwardedMessageReport(
                                IotdaFixtures.serviceAreaCapture(), "ServiceAreaCapture"),
                        StateType.SERVICE_AREA_CAPTURE, "uuid-sa-0001",
                        "serviceip:10.3.3.3"),
                Arguments.of("计费交易", IotdaFixtures.realForwardedMessageReport(
                                IotdaFixtures.feeRecord(), "FeeRecord"),
                        StateType.FEE_RECORD, "9006",
                        "gantry:G000135001000100010"),
                Arguments.of("入口流水", IotdaFixtures.realForwardedMessageReport(
                                IotdaFixtures.feeStationEnter(), "FeeStationEnter"),
                        StateType.FEE_STATION_ENTER, "E9007",
                        "toll:S0001350010010"),
                Arguments.of("出口流水", IotdaFixtures.realForwardedMessageReport(
                                IotdaFixtures.feeStationExit(), "FeeStationExit"),
                        StateType.FEE_STATION_EXIT, "X9008",
                        "toll:S0001350020020"));
    }

    @ParameterizedTest(name = "{0}")
    @MethodSource("realMessages")
    @DisplayName("真实两层转发报文下 8 类事件仍能正确映射")
    void mapsRealForwardedShape(String label, String json, StateType type, String sourceKey,
                                String locationCode) throws Exception {
        Map<String, Object> env = map(json);

        assertThat(env.get("stateType")).isEqualTo(type.code());
        assertThat(env.get("sourceKey")).isEqualTo(sourceKey);
        assertThat(env.get("locationCode")).isEqualTo(locationCode);
        for (String field : REQUIRED) {
            assertThat(env.get(field)).as("必填字段 %s", field).isNotNull();
        }
        // 业务 payload 必须是内层业务字段，不能是 IoTDA 的消息信封 {name,id,content}
        @SuppressWarnings("unchecked")
        Map<String, Object> payload = (Map<String, Object>) env.get("payload");
        assertThat(payload).containsKey("service_id");
        assertThat(payload.keySet()).containsAnyOf(
                "gantrycode", "gantryid", "tollcode", "datauuid", "id", "big_id");
    }

    // ------------------------------------------------------------------
    // T004：设备时钟超前
    // ------------------------------------------------------------------

    @Test
    @DisplayName("设备时钟超前时，ingestTime 被抬到 eventTime（契约 T004）")
    void clampsIngestTimeWhenDeviceClockAhead() throws Exception {
        // 设备报了个 1 小时后的事件时间
        String json = IotdaFixtures.messageReportWithTopic(
                IotdaFixtures.gantryCapture(),
                "$oc/devices/x/user/traffic/GantryCapture",
                "20261214T030000Z");

        Map<String, Object> env = mapper.map(IotdaMessage.parse(json), INGEST);

        assertThat(TimeSupport.parse((String) env.get("ingestTime")))
                .isEqualTo(TimeSupport.parse((String) env.get("eventTime")));
    }

    @Test
    @DisplayName("ingestTime 为 null 时退化为 eventTime，不产出 null 的必填字段")
    void fallsBackWhenIngestTimeNull() throws Exception {
        String json = IotdaFixtures.messageReport(
                IotdaFixtures.gantryCapture(), "GantryCapture");

        Map<String, Object> env = mapper.map(IotdaMessage.parse(json), null);

        assertThat(env.get("ingestTime")).isNotNull();
        assertThat(TimeSupport.parse((String) env.get("ingestTime")))
                .isEqualTo(IotdaFixtures.EVENT_INSTANT);
    }

    @Test
    @DisplayName("外壳缺 event_time 时退化到 payload 里的业务时间字段")
    void fallsBackToBusinessTimeField() throws Exception {
        String json = IotdaFixtures.messageReportWithTopic(
                IotdaFixtures.gantryCapture(),
                "$oc/devices/x/user/traffic/GantryCapture", null);

        Map<String, Object> env = mapper.map(IotdaMessage.parse(json), INGEST);

        // snapshottime = 2026-12-14 10:00:00（+08:00）
        assertThat(TimeSupport.parse((String) env.get("eventTime")))
                .isEqualTo(IotdaFixtures.EVENT_INSTANT);
    }

    // ------------------------------------------------------------------
    // 车牌
    // ------------------------------------------------------------------

    @Nested
    @DisplayName("车牌规范化")
    class Plate {

        @Test
        @DisplayName("计费流水的 赣B21E85_0 拆出颜色码，分组键不含颜色")
        void stripsColorSuffix() throws Exception {
            Map<String, Object> env = map(IotdaFixtures.messageReport(
                    IotdaFixtures.feeRecord(), "FeeRecord"));

            assertThat(env.get("plateRaw")).isEqualTo("赣B21E85_0");
            assertThat(env.get("plateGroupKey")).isEqualTo("赣B21E85");
            assertThat(env.get("plateColorCode")).isEqualTo("0");
        }

        @Test
        @DisplayName("无牌车不产生分组键，由 KafkaSink 退化到 sourceKey 分区")
        void invalidPlateHasNoGroupKey() throws Exception {
            Map<String, Object> payload = IotdaFixtures.gantryCapture();
            payload.put("platenumber", "无牌");

            Map<String, Object> env = map(IotdaFixtures.messageReport(payload, "GantryCapture"));

            assertThat(env.get("plateRaw")).isEqualTo("无牌");
            assertThat(env.get("plateGroupKey")).isNull();
            assertThat(env.get("plateColorCode")).isNull();
        }
    }

    // ------------------------------------------------------------------
    // 负向：必须抛 MappingException，不得静默丢弃
    // ------------------------------------------------------------------

    @Nested
    @DisplayName("不可映射的消息")
    class Negative {

        @Test
        @DisplayName("识别不出事件类型 → UNKNOWN_EVENT_TYPE")
        void unknownEventType() {
            Map<String, Object> payload = IotdaFixtures.gantryCapture();
            payload.remove("datasource");
            String json = IotdaFixtures.messageReportWithTopic(payload,
                    "$oc/devices/x/sys/messages/up", IotdaFixtures.EVENT_TIME);

            assertThatThrownBy(() -> mapper.map(IotdaMessage.parse(json), INGEST))
                    .isInstanceOf(EnvelopeMapper.MappingException.class)
                    .satisfies(e -> assertThat(
                            ((EnvelopeMapper.MappingException) e).reasonCode())
                            .isEqualTo("UNKNOWN_EVENT_TYPE"));
        }

        @Test
        @DisplayName("缺主键 → MISSING_SOURCE_KEY")
        void missingSourceKey() {
            Map<String, Object> payload = IotdaFixtures.gantryCapture();
            payload.remove("datauuid");
            String json = IotdaFixtures.messageReport(payload, "GantryCapture");

            assertThatThrownBy(() -> mapper.map(IotdaMessage.parse(json), INGEST))
                    .isInstanceOf(EnvelopeMapper.MappingException.class)
                    .satisfies(e -> assertThat(
                            ((EnvelopeMapper.MappingException) e).reasonCode())
                            .isEqualTo("MISSING_SOURCE_KEY"));
        }

        @Test
        @DisplayName("主键是空字符串也视为缺失")
        void blankSourceKey() {
            Map<String, Object> payload = IotdaFixtures.gantryCapture();
            payload.put("datauuid", "   ");
            String json = IotdaFixtures.messageReport(payload, "GantryCapture");

            assertThatThrownBy(() -> mapper.map(IotdaMessage.parse(json), INGEST))
                    .isInstanceOf(EnvelopeMapper.MappingException.class);
        }

        @Test
        @DisplayName("外壳与业务字段都没有时间 → MISSING_EVENT_TIME")
        void missingEventTime() {
            Map<String, Object> payload = IotdaFixtures.gantryCapture();
            payload.remove("snapshottime");
            String json = IotdaFixtures.messageReportWithTopic(payload,
                    "$oc/devices/x/user/traffic/GantryCapture", null);

            assertThatThrownBy(() -> mapper.map(IotdaMessage.parse(json), INGEST))
                    .isInstanceOf(EnvelopeMapper.MappingException.class)
                    .satisfies(e -> assertThat(
                            ((EnvelopeMapper.MappingException) e).reasonCode())
                            .isEqualTo("MISSING_EVENT_TIME"));
        }
    }

    // ------------------------------------------------------------------
    // 与契约文件对齐
    // ------------------------------------------------------------------

    @Test
    @DisplayName("schema 文件的 required 数组与测试里的硬编码清单一致")
    void schemaRequiredMatchesHardcodedList() throws IOException {
        Path schema = findContractSchema();
        assumeTrue(schema != null, "未找到 contracts 目录，跳过（模块独立构建时属正常）");

        JsonNode root = Json.readTree(new String(Files.readAllBytes(schema),
                StandardCharsets.UTF_8));
        Set<String> fromFile = new LinkedHashSet<String>();
        for (JsonNode n : root.path("required")) {
            fromFile.add(n.asText());
        }

        assertThat(fromFile)
                .as("契约必填字段变了，桥接与测试都要跟着改")
                .isEqualTo(REQUIRED);
    }

    @Test
    @DisplayName("产出的信封在 JSON 序列化后必填字段依然存在（NON_NULL 不会吃掉它们）")
    void requiredFieldsSurviveSerialization() throws Exception {
        Map<String, Object> env = map(IotdaFixtures.messageReport(
                IotdaFixtures.gantryCapture(), "GantryCapture"));

        // Json.mapper() 配了 NON_NULL，null 字段会被丢掉——必填字段不能依赖这一点
        String json = Json.write(env);
        JsonNode back = Json.readTree(json);

        for (String field : REQUIRED) {
            assertThat(back.has(field))
                    .as("序列化后 %s 丢失", field)
                    .isTrue();
        }
        assertThat(back.path("payload").isObject()).isTrue();
    }

    // ------------------------------------------------------------------
    // 辅助
    // ------------------------------------------------------------------

    private Map<String, Object> map(String json) throws Exception {
        IotdaMessage msg = IotdaMessage.parse(json);
        assertThat(msg).as("样本应能被解析").isNotNull();
        return mapper.map(msg, INGEST);
    }

    /** 从当前目录逐级上溯找契约 schema，兼容「仓库根」与「模块目录」两种构建位置。 */
    private static Path findContractSchema() {
        Path dir = Paths.get(System.getProperty("user.dir")).toAbsolutePath();
        for (int i = 0; i < 6 && dir != null; i++) {
            Path candidate = dir.resolve(
                    "contracts/unified-platform/json-schema/raw-envelope.v1.schema.json");
            if (Files.isRegularFile(candidate)) {
                return candidate;
            }
            dir = dir.getParent();
        }
        return null;
    }
}
