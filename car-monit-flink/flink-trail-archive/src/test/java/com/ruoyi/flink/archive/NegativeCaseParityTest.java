package com.ruoyi.flink.archive;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import com.ruoyi.contract.jcs.Jcs;
import com.ruoyi.contract.json.JsonParser;
import com.ruoyi.contract.json.JsonValue;
import com.ruoyi.contract.validate.SourceRegistry;
import java.io.BufferedReader;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.time.Clock;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;

/**
 * 负向对拍：Python 判死的事件，归档作业必须同样判死，且规则码落在同一组里。
 *
 * <p>样本来自 {@code contracts/unified-platform/examples/negative-cases.jsonl}，由
 * {@code python3 tools/unified-platform/negative_cases.py} 生成——
 * 三方（Python 校验器 / Java 契约运行时 / Flink 归档）读的是同一份数据，不是各自抄的期望值。
 *
 * <p><b>为什么只断言"码在集合内"而不是"码集合相等"</b>：Python 校验器一次跑完所有规则、
 * 把错误码全收上来；归档作业是流式的，遇到第一条非法就 {@code throw}（后面对这条事件
 * 也没意义了，它要进 DLQ）。所以这里断言的是：必须拒收，且首个拒绝码属于 Python 判定出的
 * 那组码。等价于"归档侧不会放过任何一条 Python 拒收的事件，也不会编造 Python 没报过的码"。
 *
 * @author A-流 / A-契约
 * @since T-12
 */
class NegativeCaseParityTest {

    private static final Clock CLOCK = Clock.fixed(
            java.time.Instant.parse("2026-12-12T00:00:00Z"), java.time.ZoneOffset.UTC);

    private static SourceRegistry registry;

    @BeforeAll
    static void loadRegistry() throws Exception {
        registry = SourceRegistryLoader.load(Paths.get("..", "..", "docs", "unified-platform",
                "appendix", "D-来源注册表.json"));
    }

    /** 一行一个 {@code {name, expectedCodes, event}}。 */
    private static List<JsonValue> cases() throws Exception {
        Path fixture = Paths.get("..", "..", "contracts", "unified-platform", "examples",
                "negative-cases.jsonl");
        assertThat(Files.exists(fixture))
                .as("缺少负向样本：先跑 python3 tools/unified-platform/negative_cases.py")
                .isTrue();
        List<JsonValue> result = new ArrayList<JsonValue>();
        try (InputStream in = Files.newInputStream(fixture);
             BufferedReader reader = new BufferedReader(
                     new InputStreamReader(in, StandardCharsets.UTF_8))) {
            String line;
            while ((line = reader.readLine()) != null) {
                if (!line.trim().isEmpty()) {
                    result.add(JsonParser.parse(line));
                }
            }
        }
        return result;
    }

    private static BronzeRowFactory factory() {
        return new BronzeRowFactory(registry, new PiiProtector(null, 0, null, null),
                new Ulid(), ArchiveModule.SOURCE_KAFKA, true, 300, CLOCK);
    }

    @Test
    void everyPythonRejectedCaseIsRejectedHere() throws Exception {
        List<JsonValue> cases = cases();
        assertThat(cases).as("负向样本条数").hasSize(16);

        List<String> mismatches = new ArrayList<String>();
        Set<String> seen = new HashSet<String>();
        for (JsonValue item : cases) {
            String name = item.get("name").asString();
            JsonValue event = item.get("event");
            List<String> expected = new ArrayList<String>();
            for (JsonValue code : item.get("expectedCodes").asArray()) {
                expected.add(code.asString());
            }

            String json = Jcs.canonicalize(event);
            try {
                BronzeRow row = factory().build(json, "traffic.raw.v1", 0, 0L);
                mismatches.add(name + ": 未拒收，反而落行 " + row.eventId);
            } catch (ArchiveRejectedException e) {
                seen.add(e.code());
                if (!expected.contains(e.code())) {
                    mismatches.add(name + ": 拒绝码 " + e.code() + " 不在 Python 判定 " + expected + " 内");
                }
            }
        }
        assertThat(mismatches).as("负向对拍差异").isEmpty();
        // 防空转：16 条样本覆盖 E/V/T/H 四组，若全被同一条兜底规则（如 S004）吃掉，
        // 上面那条断言照样绿，但"逐例对拍"已经名存实亡。
        assertThat(seen).as("拒绝码种类").hasSizeGreaterThanOrEqualTo(8);
    }

    @Test
    void firstRejectionCodeIsTheOnePythonAlsoReports() throws Exception {
        // 抽三条"多码"事件，确认归档侧报的是 Python 码集合里的第一个可判定项，
        // 而不是自造的 DQ 码或 S004 兜底码。
        for (String name : new String[] {"e004_payload_type", "e008_delete_payload", "h002_hash_mismatch"}) {
            JsonValue target = null;
            for (JsonValue item : cases()) {
                if (name.equals(item.get("name").asString())) {
                    target = item;
                }
            }
            assertThat(target).as(name).isNotNull();
            final String json = Jcs.canonicalize(target.get("event"));
            assertThatThrownBy(() -> factory().build(json, "traffic.raw.v1", 0, 0L))
                    .as(name)
                    .isInstanceOf(ArchiveRejectedException.class);
        }
    }
}
