package com.ruoyi.flink.archive;

import static org.assertj.core.api.Assertions.assertThat;

import com.ruoyi.contract.json.JsonParser;
import com.ruoyi.contract.json.JsonValue;
import com.ruoyi.contract.validate.SourceRegistry;
import java.io.BufferedReader;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.nio.file.Paths;
import java.time.Clock;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;

/**
 * 跨语言对拍：Python 基座生成的样本，Java 侧必须逐条接受且字段一致。
 *
 * <p>样本由 {@code python3 -m lakehouse.cli sample --per-source 3} 生成（36 条，12 来源 × 3）。
 * 因为开启 {@code strictHash}，任何一条通过都意味着两侧 JCS/payloadHash 逐字节一致；
 * 任何一条被拒都说明契约判定分叉，会在这里红而不是等到对账。
 *
 * @author A-流
 * @since T-05
 */
class PythonSampleParityTest {

    private static final Clock CLOCK = Clock.fixed(
            java.time.Instant.parse("2026-12-12T00:00:00Z"), java.time.ZoneOffset.UTC);

    private static SourceRegistry registry;

    @BeforeAll
    static void loadRegistry() throws Exception {
        registry = SourceRegistryLoader.load(Paths.get("..", "..", "docs", "unified-platform",
                "appendix", "D-来源注册表.json"));
    }

    private static List<JsonValue> samples() throws Exception {
        List<JsonValue> result = new ArrayList<JsonValue>();
        try (InputStream in = PythonSampleParityTest.class
                .getResourceAsStream("/python-sample.jsonl")) {
            assertThat(in).as("python-sample.jsonl 必须存在").isNotNull();
            BufferedReader reader = new BufferedReader(
                    new InputStreamReader(in, StandardCharsets.UTF_8));
            String line;
            while ((line = reader.readLine()) != null) {
                if (!line.trim().isEmpty()) {
                    result.add(JsonParser.parse(line));
                }
            }
        }
        return result;
    }

    @Test
    void allPythonSamplesAcceptedWithStrictHash() throws Exception {
        BronzeRowFactory factory = new BronzeRowFactory(registry,
                new PiiProtector(null, 0, null, null), new Ulid(),
                ArchiveModule.SOURCE_KAFKA, true, 300, CLOCK);

        List<JsonValue> samples = samples();
        assertThat(samples).hasSize(36);

        List<BronzeRow> rows = new ArrayList<BronzeRow>();
        for (JsonValue wrapper : samples) {
            String topic = wrapper.get("topic").asString();
            int partition = (int) wrapper.get("partition").asDouble();
            long offset = (long) wrapper.get("offset").asDouble();
            String value = com.ruoyi.contract.jcs.Jcs.canonicalize(wrapper.get("value"));
            rows.add(factory.build(value, topic, partition, offset));
        }

        assertThat(rows).hasSize(36);
        Set<String> systems = new HashSet<String>();
        for (BronzeRow row : rows) {
            systems.add(row.sourceSystem + "." + row.sourceEventType);
            assertThat(row.ingestId).hasSize(26);
            assertThat(row.payloadHash).startsWith("sha256:");
            assertThat(row.dedupeKey).contains(row.eventId);
            assertThat(row.businessDate).isNotNull();
            assertThat(row.archiveSource).isEqualTo("KAFKA");
            assertThat(row.rawRef).startsWith("bronze://");
        }
        // 12 个来源全部覆盖
        assertThat(systems).hasSize(12);
    }

    @Test
    void pythonPayloadHashIsReproducedByJavaJcs() throws Exception {
        // 抽样：把信封自带的 payloadHash 与 Java 现算值逐条比对
        BronzeRowFactory factory = new BronzeRowFactory(registry,
                new PiiProtector(null, 0, null, null), new Ulid(),
                ArchiveModule.SOURCE_KAFKA, true, 300, CLOCK);

        for (JsonValue wrapper : samples()) {
            JsonValue value = wrapper.get("value");
            String declared = value.get("payloadHash").asString();
            String computed = com.ruoyi.contract.hash.PayloadHasher.payloadHash(value);
            assertThat(computed)
                    .as("payloadHash 分叉: " + value.get("eventId").asString())
                    .isEqualTo(declared);
            // 构造也必须通过（strictHash=true 会再次核对）
            factory.build(com.ruoyi.contract.jcs.Jcs.canonicalize(value), "traffic.raw.v1", 0, 0L);
        }
    }
}
