package com.ruoyi.flink.archive;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import com.ruoyi.contract.hash.PayloadHasher;
import com.ruoyi.contract.json.JsonParser;
import com.ruoyi.contract.validate.SourceRegistry;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.time.Clock;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneOffset;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;

/** 事件 → Bronze 行：字段映射、三条 dedupe_key 规则、墓碑、拒绝码。 */
class BronzeRowFactoryTest {

    private static final Clock CLOCK = Clock.fixed(
            Instant.parse("2026-12-11T04:00:00Z"), ZoneOffset.UTC);

    private static SourceRegistry registry;

    @BeforeAll
    static void loadRegistry() throws Exception {
        Path path = Paths.get("..", "..", "docs", "unified-platform", "appendix",
                "D-来源注册表.json");
        registry = SourceRegistryLoader.load(path);
        assertThat(registry.size()).isEqualTo(12);
    }

    private static BronzeRowFactory factory(boolean strictHash) {
        return new BronzeRowFactory(registry, new PiiProtector(null, 0, null, null),
                new Ulid(), ArchiveModule.SOURCE_KAFKA, strictHash, 300, CLOCK);
    }

    private static String event(String extra) {
        String base = "{"
                + "\"schemaVersion\":1,"
                + "\"eventId\":\"IOTDA:GantryCapture:SAMPLE-0001\","
                + "\"sourceSystem\":\"HUAWEI_IOTDA\","
                + "\"sourceEventType\":\"GantryCapture\","
                + "\"sourceKey\":\"SAMPLE-0001\","
                + "\"sourceVersion\":null,"
                + "\"versionQuality\":\"SOURCE_VERSION_UNKNOWN\","
                + "\"operation\":\"INSERT\","
                + "\"eventTime\":\"2026-12-11T02:20:30.000Z\","
                + "\"ingestTime\":\"2026-12-11T02:20:31.120Z\","
                + "\"sourceTimeZone\":\"Asia/Shanghai\","
                + "\"plateGroupKey\":\"赣B21E85\","
                + "\"payload\":{\"big_id\":\"SAMPLE-0001\",\"platenumber\":\"赣B21E85\"}"
                + (extra == null ? "" : "," + extra)
                + "}";
        String hash = PayloadHasher.payloadHash(JsonParser.parse(base));
        return base.substring(0, base.length() - 1) + ",\"payloadHash\":\"" + hash + "\"}";
    }

    @Test
    void mapsGoldenEvent() {
        BronzeRow row = factory(true).build(event(null), "traffic.raw.v1", 3, 42L);

        assertThat(row.ingestId).hasSize(26);
        assertThat(row.eventId).isEqualTo("IOTDA:GantryCapture:SAMPLE-0001");
        assertThat(row.sourceKey).isEqualTo("SAMPLE-0001");
        assertThat(row.versionQuality).isEqualTo("SOURCE_VERSION_UNKNOWN");
        assertThat(row.operation).isEqualTo("INSERT");
        assertThat(row.sourceSystem).isEqualTo("HUAWEI_IOTDA");
        assertThat(row.sourceEventType).isEqualTo("GantryCapture");
        assertThat(row.eventTime).isEqualTo(java.time.LocalDateTime.of(2026, 12, 11, 2, 20, 30));
        assertThat(row.businessDate).isEqualTo(LocalDate.of(2026, 12, 11));
        assertThat(row.kafkaTopic).isEqualTo("traffic.raw.v1");
        assertThat(row.kafkaPartition).isEqualTo(3);
        assertThat(row.kafkaOffset).isEqualTo(42L);
        assertThat(row.rawRef).isEqualTo("bronze://traffic.raw.v1/3/42");
        assertThat(row.schemaVersion).isEqualTo(1);
        assertThat(row.tombstone).isFalse();
        assertThat(row.isDuplicate).isFalse();
        assertThat(row.archiveSource).isEqualTo("KAFKA");
        assertThat(row.payloadHash).startsWith("sha256:");
        assertThat(row.payloadCipher).isNotEmpty();
    }

    @Test
    void dedupeKeyRule1UsesSourceVersion() {
        assertThat(BronzeRowFactory.buildDedupeKey("E1", "v9", "UPDATE", "sha256:x",
                "t", 0, 1L)).isEqualTo("E1|v9|UPDATE");
    }

    @Test
    void dedupeKeyRule2UsesKafkaOffset() {
        assertThat(BronzeRowFactory.buildDedupeKey("E1", null, "INSERT", "sha256:x",
                "traffic.raw.v1", 7, 100L))
                .isEqualTo("E1|offset:traffic.raw.v1:7:100");
    }

    @Test
    void dedupeKeyRule3FallsBackToHash() {
        assertThat(BronzeRowFactory.buildDedupeKey("E1", null, "INSERT", "sha256:x",
                null, 0, 0L)).isEqualTo("E1|INSERT|sha256:x");
    }

    @Test
    void deleteMarksTombstoneAndEmptyPayload() {
        // 当前 12 个来源都不支持 DELETE（修订流是独立主题，尚未注册）；
        // 用测试注册表验证墓碑语义本身，避免把"来源能力"和"行构造"混为一谈。
        SourceRegistry revisionRegistry = new SourceRegistry(java.util.Map.of(
                "TEST.Revision", new com.ruoyi.contract.validate.SourceSpec(
                        "TEST", "Revision", java.util.List.of("id"), true,
                        java.util.List.of("INSERT", "DELETE"), "Asia/Shanghai", null)));
        BronzeRowFactory revisionFactory = new BronzeRowFactory(
                revisionRegistry, new PiiProtector(null, 0, null, null),
                new Ulid(), ArchiveModule.SOURCE_REPAIR, true, 300, CLOCK);

        String json = "{"
                + "\"schemaVersion\":1,\"eventId\":\"TEST:Revision:1\","
                + "\"sourceSystem\":\"TEST\",\"sourceEventType\":\"Revision\","
                + "\"sourceKey\":\"1\",\"sourceVersion\":null,"
                + "\"versionQuality\":\"SOURCE_VERSION_UNKNOWN\","
                + "\"operation\":\"DELETE\","
                + "\"eventTime\":\"2026-12-11T02:20:30.000Z\","
                + "\"ingestTime\":\"2026-12-11T02:20:31.000Z\","
                + "\"payload\":{}}";
        String hash = PayloadHasher.payloadHash(JsonParser.parse(json));
        json = json.substring(0, json.length() - 1) + ",\"payloadHash\":\"" + hash + "\"}";

        BronzeRow row = revisionFactory.build(json, "traffic.revision.v1", 0, 1L);
        assertThat(row.tombstone).isTrue();
        assertThat(row.operation).isEqualTo("DELETE");
        assertThat(row.archiveSource).isEqualTo("REPAIR");
        assertThat(row.payloadCipher).isNotEmpty();
    }

    @Test
    void deleteRejectedWhenSourceDoesNotSupportIt() {
        assertThatThrownBy(() -> factory(true).build(event("\"operation\":\"DELETE\""),
                "traffic.raw.v1", 0, 1L))
                .isInstanceOf(ArchiveRejectedException.class)
                .satisfies(e -> assertThat(((ArchiveRejectedException) e).code())
                        .isEqualTo("E007"));
    }

    @Test
    void rejectsUnregisteredSource() {
        assertThatThrownBy(() -> factory(true).build(
                event("\"sourceSystem\":\"GHOST\",\"sourceEventType\":\"Nope\""),
                "traffic.raw.v1", 0, 1L))
                .isInstanceOf(ArchiveRejectedException.class)
                .satisfies(e -> assertThat(((ArchiveRejectedException) e).code())
                        .isEqualTo("S003"));
    }

    @Test
    void rejectsMissingRequiredField() {
        String json = event(null).replace("\"sourceKey\":\"SAMPLE-0001\",", "");
        assertThatThrownBy(() -> factory(true).build(json, "traffic.raw.v1", 0, 1L))
                .isInstanceOf(ArchiveRejectedException.class)
                .satisfies(e -> assertThat(((ArchiveRejectedException) e).code())
                        .isEqualTo("S004"));
    }

    @Test
    void rejectsHashMismatchInStrictMode() {
        String json = event(null).replaceAll("\"payloadHash\":\"sha256:[0-9a-f]+\"",
                "\"payloadHash\":\"sha256:deadbeef\"");
        assertThatThrownBy(() -> factory(true).build(json, "traffic.raw.v1", 0, 1L))
                .isInstanceOf(ArchiveRejectedException.class)
                .satisfies(e -> assertThat(((ArchiveRejectedException) e).code())
                        .isEqualTo("H002"));
    }

    @Test
    void rejectsFutureEventTime() {
        // eventTime 与 ingestTime 都推到 2030，先避开 T004（两者偏差 >5min），
        // 才能验证 DQ-004（eventTime 超前平台时钟）
        String json = event("\"eventTime\":\"2030-01-01T00:00:00.000Z\","
                + "\"ingestTime\":\"2030-01-01T00:00:01.000Z\"");
        assertThatThrownBy(() -> factory(true).build(json, "traffic.raw.v1", 0, 1L))
                .isInstanceOf(ArchiveRejectedException.class)
                .satisfies(e -> assertThat(((ArchiveRejectedException) e).code())
                        .isEqualTo("DQ-004"));
    }

    @Test
    void businessDateUsesSourceTimezone() {
        // UTC 2026-12-10 17:00 = 北京时间 12-11 01:00，业务日应是 11 号
        assertThat(BronzeRowFactory.businessDate(
                java.time.LocalDateTime.of(2026, 12, 10, 17, 0),
                java.time.ZoneId.of("Asia/Shanghai")))
                .isEqualTo(LocalDate.of(2026, 12, 11));
    }

    @Test
    void parsesOffsetAndLocalTimestamps() {
        java.time.ZoneId shanghai = java.time.ZoneId.of("Asia/Shanghai");
        assertThat(BronzeRowFactory.parseTimestamp("2026-12-11T10:20:30+08:00", shanghai))
                .isEqualTo(java.time.LocalDateTime.of(2026, 12, 11, 2, 20, 30));
        assertThat(BronzeRowFactory.parseTimestamp("2026-12-11 10:20:30", shanghai))
                .isEqualTo(java.time.LocalDateTime.of(2026, 12, 11, 2, 20, 30));
    }
}
