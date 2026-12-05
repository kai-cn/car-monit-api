/*
 * @description EsBulkSink 真机集成测试（需要真 ES + Kafka，默认跳过）。
 *              跑法：
 *                ES_URL=http://127.0.0.1:9200 KAFKA_BOOTSTRAP=127.0.0.1:9092 \
 *                JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64 \
 *                mvn -o -pl flink-trail-search-sync test -Dtest=EsBulkSinkIT
 *              覆盖单测覆盖不到的部分：external_gte 的真实收敛行为、跨月删除、strict mapping → DLQ。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.sync;

import com.ruoyi.flink.common.cdc.ChangeEvent;
import com.ruoyi.flink.common.search.EsHttpClient;
import com.ruoyi.flink.common.search.SearchDocumentMapper;
import com.ruoyi.flink.common.search.SearchTables;
import com.ruoyi.flink.common.search.TableSpec;
import com.ruoyi.flink.common.util.Json;
import org.apache.flink.api.common.typeinfo.TypeInformation;
import org.apache.flink.streaming.api.environment.StreamExecutionEnvironment;
import org.apache.kafka.clients.consumer.ConsumerConfig;
import org.apache.kafka.clients.consumer.ConsumerRecords;
import org.apache.kafka.clients.consumer.KafkaConsumer;
import org.apache.kafka.common.serialization.StringDeserializer;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;

import java.time.Duration;
import java.time.LocalDateTime;
import java.time.YearMonth;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Properties;
import java.util.UUID;

import static org.assertj.core.api.Assertions.assertThat;

@EnabledIfEnvironmentVariable(named = "ES_URL", matches = ".+")
class EsBulkSinkIT {

    private static final String ES = System.getenv("ES_URL");
    private static final String KAFKA = System.getenv().getOrDefault("KAFKA_BOOTSTRAP", "127.0.0.1:9092");
    /** 每次运行独立 topic，避免上一轮残留消息让断言数量对不上。 */
    private static final String DLQ = "search-sync-v2-dlq-it-" + System.currentTimeMillis();
    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");
    private static final TableSpec SNAPSHOT = SearchTables.byLogical("snapshot");
    private static final LocalDateTime TIME = LocalDateTime.of(2026, 12, 5, 10, 0);

    private final EsHttpClient es = new EsHttpClient(ES, "", "");
    private final List<String> createdIds = new ArrayList<String>();

    @AfterEach
    void cleanUp() throws Exception {
        for (String id : createdIds) {
            for (String index : monthIndices()) {
                es.delete("/" + index + "/_doc/" + id);
            }
        }
        createdIds.clear();
    }

    @Test
    void shouldIndexAndLetExternalVersionConverge() throws Exception {
        String pk = "IT-" + UUID.randomUUID();
        createdIds.add("snapshot:" + pk);

        runSink(Collections.singletonList(event(pk, 100L, "粤B10001", "INSERT")));
        assertThat(versionOf(currentIndex(), pk)).isEqualTo(100L);
        assertThat(plateOf(currentIndex(), pk)).isEqualTo("粤B10001");

        // 重放同版本：external_gte 相等版本允许重写，结果仍是同一份文档
        runSink(Collections.singletonList(event(pk, 100L, "粤B10001", "INSERT")));
        assertThat(versionOf(currentIndex(), pk)).isEqualTo(100L);

        // 乱序旧版本：必须被 409 拒绝，文档保持新值
        runSink(Collections.singletonList(event(pk, 99L, "粤B99999", "INSERT")));
        assertThat(versionOf(currentIndex(), pk)).isEqualTo(100L);
        assertThat(plateOf(currentIndex(), pk)).isEqualTo("粤B10001");

        // 更大版本：正常覆盖
        runSink(Collections.singletonList(event(pk, 101L, "粤B10002", "INSERT")));
        assertThat(versionOf(currentIndex(), pk)).isEqualTo(101L);
        assertThat(plateOf(currentIndex(), pk)).isEqualTo("粤B10002");
    }

    @Test
    void shouldDeleteFromEveryMonthIndex() throws Exception {
        String pk = "IT-" + UUID.randomUUID();
        String id = "snapshot:" + pk;
        createdIds.add(id);

        runSink(Collections.singletonList(event(pk, 200L, "粤B20001", "INSERT")));
        assertThat(versionOf(currentIndex(), pk)).isEqualTo(200L);

        // 手工在上一月索引写同一 _id，模拟「旧月份还有一条」
        String previous = SNAPSHOT.indexFor(YearMonth.now(ZONE).minusMonths(1).toString().replace("-", ""));
        es.putJson("/" + previous + "/_doc/" + id + "?refresh=true", Json.write(doc(pk, "粤B20001")));
        assertThat(versionOf(previous, pk)).isNotNull();

        runSink(Collections.singletonList(event(pk, 201L, null, "DELETE")));

        assertThat(versionOf(currentIndex(), pk)).isNull();
        assertThat(versionOf(previous, pk)).isNull();
    }

    @Test
    void shouldDeleteFromUnaliasedMonthIndex() throws Exception {
        String pk = "IT-" + UUID.randomUUID();
        String id = "snapshot:" + pk;
        createdIds.add(id);

        // 关键回归：bulk/backfill 自动创建的历史月索引通常没挂 -read 别名。
        // 若实现用 /_alias/{prefix}-* 枚举，会漏掉它，删除后旧文档永久残留（v0.3 评审 B3）。
        String unaliased = SNAPSHOT.indexFor("202601");
        es.putJson("/" + unaliased, "{}");
        es.putJson("/" + unaliased + "/_doc/" + id + "?refresh=true", Json.write(doc(pk, "粤B50001")));
        assertThat(versionOf(unaliased, pk)).isNotNull();

        runSink(Collections.singletonList(event(pk, 500L, null, "DELETE")));

        assertThat(versionOf(unaliased, pk)).isNull();
        es.delete("/" + unaliased);
    }

    @Test
    void shouldRouteStrictMappingFailureToDlq() throws Exception {
        String pk = "IT-" + UUID.randomUUID();
        createdIds.add("snapshot:" + pk);

        ChangeEvent event = event(pk, 300L, "粤B30001", "INSERT");
        event.getPayload().put("bogus_field_not_in_template", "x");

        runSink(Collections.singletonList(event));

        assertThat(versionOf(currentIndex(), pk)).isNull();
        List<String> messages = drainDlq(1, pk);
        assertThat(messages).hasSize(1);
        assertThat(messages.get(0)).contains("errorType").contains("bogus_field_not_in_template");
    }

    @Test
    void shouldRouteEmptyPayloadToDlqWithoutTouchingEs() throws Exception {
        String pk = "IT-" + UUID.randomUUID();
        createdIds.add("snapshot:" + pk);

        ChangeEvent event = event(pk, 400L, "粤B40001", "INSERT");
        event.setPayload(new LinkedHashMap<String, Object>());

        runSink(Collections.singletonList(event));

        List<String> messages = drainDlq(1, pk);
        assertThat(messages).hasSize(1);
        assertThat(messages.get(0)).contains("missing_payload");
    }

    // ---------------------------------------------------------------- helpers

    private static void runSink(List<ChangeEvent> events) throws Exception {
        StreamExecutionEnvironment env = StreamExecutionEnvironment.createLocalEnvironment(1);
        env.setParallelism(1);
        env.enableCheckpointing(300L);
        env.fromCollection(events, TypeInformation.of(ChangeEvent.class))
                .addSink(new EsBulkSink(ES, "", "", KAFKA, DLQ, 500, 1000L))
                .name("es-bulk-sink-it");
        env.execute("es-bulk-sink-it");
    }

    private static ChangeEvent event(String pk, long seq, String plate, String operation) {
        ChangeEvent event = new ChangeEvent();
        event.setEventId("it:" + pk + ":" + seq);
        event.setSource("cdc");
        event.setTable("snapshot");
        event.setOperation(operation);
        event.setPrimaryKey(pk);
        event.setEventTimeMillis(TIME.atZone(ZONE).toInstant().toEpochMilli());
        event.setEventTime(TIME.atZone(ZONE).toInstant().toString());
        event.setCommitTime(TIME.atZone(ZONE).toInstant().toString());
        event.setSourceSeq(seq);
        if (!"DELETE".equals(operation)) {
            event.setPayload(doc(pk, plate));
        }
        return event;
    }

    private static Map<String, Object> doc(String pk, String plate) {
        Map<String, Object> row = new LinkedHashMap<String, Object>();
        row.put("big_id", pk);
        row.put("snapshottime", TIME);
        row.put("platenumber", plate);
        row.put("platecolorcode", 1);
        Map<String, Object> doc = SearchDocumentMapper.toDocument(SNAPSHOT, row);
        assertThat(doc).isNotNull();
        return doc;
    }

    private static String currentIndex() {
        return SearchDocumentMapper.indexName(SNAPSHOT, TIME.atZone(ZONE).toInstant().toEpochMilli());
    }

    private static List<String> monthIndices() {
        return Arrays.asList(currentIndex(),
                SNAPSHOT.indexFor(YearMonth.now(ZONE).minusMonths(1).toString().replace("-", "")));
    }

    private Long versionOf(String index, String pk) throws Exception {
        EsHttpClient.Response response = es.get("/" + index + "/_doc/snapshot:" + pk);
        if (response.status() == 404) {
            return null;
        }
        assertThat(response.ok()).as("读取文档失败: %s", response.errorSummary()).isTrue();
        return Json.readTree(response.body()).path("_version").asLong();
    }

    private String plateOf(String index, String pk) throws Exception {
        EsHttpClient.Response response = es.get("/" + index + "/_doc/snapshot:" + pk);
        assertThat(response.ok()).isTrue();
        return Json.readTree(response.body()).path("_source").path("platenumber").asText();
    }

    /** 同一 topic 里可能有别的用例的消息，按主键过滤，避免顺序依赖。 */
    private static List<String> drainDlq(int expected, String pk) {
        Properties props = new Properties();
        props.put(ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG, KAFKA);
        props.put(ConsumerConfig.GROUP_ID_CONFIG, "dlq-it-" + UUID.randomUUID());
        props.put(ConsumerConfig.KEY_DESERIALIZER_CLASS_CONFIG, StringDeserializer.class.getName());
        props.put(ConsumerConfig.VALUE_DESERIALIZER_CLASS_CONFIG, StringDeserializer.class.getName());
        props.put(ConsumerConfig.AUTO_OFFSET_RESET_CONFIG, "earliest");
        List<String> messages = new ArrayList<String>();
        try (KafkaConsumer<String, String> consumer = new KafkaConsumer<String, String>(props)) {
            consumer.subscribe(Collections.singletonList(DLQ));
            long deadline = System.currentTimeMillis() + 20000L;
            while (messages.size() < expected && System.currentTimeMillis() < deadline) {
                ConsumerRecords<String, String> records = consumer.poll(Duration.ofMillis(500));
                for (org.apache.kafka.clients.consumer.ConsumerRecord<String, String> record : records) {
                    if (record.value() != null && record.value().contains(pk)) {
                        messages.add(record.value());
                    }
                }
            }
        }
        return messages;
    }
}
