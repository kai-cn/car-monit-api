package com.ruoyi.base.flink;

import com.ruoyi.base.flink.aggregate.TrailAggregateProcessFunction;
import com.ruoyi.base.flink.config.TrailJobConfig;
import com.ruoyi.base.flink.dedup.DedupProcessFunction;
import com.ruoyi.base.flink.dictionary.DictionaryChangeParser;
import com.ruoyi.base.flink.dictionary.DictionarySnapshot;
import com.ruoyi.base.flink.dictionary.RedisDictionarySource;
import com.ruoyi.base.flink.model.DlqRecord;
import com.ruoyi.base.flink.model.StandardTrafficEvent;
import com.ruoyi.base.flink.model.TrailVersion;
import com.ruoyi.base.flink.parse.TrafficEventParseFunction;
import com.ruoyi.base.flink.sink.GaussDbTrailSink;
import com.ruoyi.base.flink.sink.KafkaDlqSink;
import com.ruoyi.base.flink.sink.KafkaTrailVersionSink;
import com.ruoyi.base.flink.sink.TrailLiveRedisSink;
import com.ruoyi.base.flink.util.FlinkOutputTags;
import lombok.extern.slf4j.Slf4j;
import org.apache.flink.api.common.eventtime.WatermarkStrategy;
import org.apache.flink.api.common.serialization.SimpleStringSchema;
import org.apache.flink.api.common.time.Time;
import org.apache.flink.api.common.typeinfo.TypeInformation;
import org.apache.flink.contrib.streaming.state.RocksDBStateBackend;
import org.apache.flink.streaming.api.CheckpointingMode;
import org.apache.flink.streaming.api.datastream.BroadcastStream;
import org.apache.flink.streaming.api.datastream.DataStream;
import org.apache.flink.streaming.api.datastream.SingleOutputStreamOperator;
import org.apache.flink.streaming.api.environment.CheckpointConfig;
import org.apache.flink.streaming.api.environment.StreamExecutionEnvironment;
import org.apache.flink.streaming.connectors.kafka.FlinkKafkaConsumer;

import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Properties;

/**
 * 车辆轨迹 Flink 实时作业。
 *
 * <pre>
 * Kafka (标准事件 / Debezium CDC / 旧信封)
 *   -> 解析 &amp; 校验            (parse DLQ)
 *   -> watermark
 *   -> keyBy(pointUuid) 去重   (duplicate-conflict DLQ)
 *   -> keyBy(plateKey) 轨迹聚合 + Redis 字典广播
 *        |-> Redis 实时轨迹副本（Lua CAS + 7 天 TTL）
 *        |-> GaussDB 轨迹版本 + latest 表
 *        |-> trail-version-events（可选）
 *        |-> invalid / overflow / late DLQ
 * </pre>
 *
 * <p>提交示例：</p>
 * <pre>
 * flink run -c com.ruoyi.base.flink.VehicleTrackFlinkJob \
 *   pro-business-api.jar --config /etc/car-monit/trail-job.properties
 * </pre>
 *
 * <p>实现约束：Flink 1.13.2 + Scala 2.11 + JDK 8。所有算子设置稳定 UID，
 * 生产升级通过 savepoint。</p>
 *
 * <p>一致性语义：checkpoint 的 EXACTLY_ONCE 只覆盖 Flink managed state 与 Kafka offset；
 * Redis/JDBC 是 at-least-once + 幂等（确定性 trajectoryId/versionUuid、Redis Lua CAS、
 * version_uuid/outbox event_id 唯一键），不能等同于所有外部系统严格一次写入。</p>
 */
@Slf4j
public class VehicleTrackFlinkJob {

    public static void main(String[] args) throws Exception {
        TrailJobConfig config = TrailJobConfig.load(args);
        run(config);
    }

    /** 构建并提交 DAG。 */
    public static void run(TrailJobConfig config) throws Exception {
        StreamExecutionEnvironment env = StreamExecutionEnvironment.getExecutionEnvironment();
        buildGraph(env, config);
        env.execute(config.getJobName());
    }

    /** 仅构建 DAG（不提交），便于本地测试与图结构校验。 */
    public static void buildGraph(StreamExecutionEnvironment env, TrailJobConfig config) throws Exception {
        log.info("[Flink Job] 构建 {}，checkpoint={}ms, parallelism={}",
                config.getJobName(), config.getCheckpointIntervalMs(), config.getParallelism());

        if (config.getParallelism() > 0) {
            env.setParallelism(config.getParallelism());
        }
        configureCheckpointing(env, config);
        configureRestart(env, config);

        // ==================== 1. Kafka 原始流 ====================
        FlinkKafkaConsumer<String> consumer = buildKafkaConsumer(
                config.getKafkaInputTopics(), config.getKafkaGroupId(), config);
        DataStream<String> raw = env.addSource(consumer)
                .name("kafka-raw-source")
                .uid("kafka-raw-source");

        SingleOutputStreamOperator<StandardTrafficEvent> parsed = raw
                .process(new TrafficEventParseFunction(config))
                .name("parse-standard-event")
                .uid("parse-standard-event")
                .returns(TypeInformation.of(StandardTrafficEvent.class));

        // ==================== 2. 事件时间 & 去重 ====================
        WatermarkStrategy<StandardTrafficEvent> watermarkStrategy = WatermarkStrategy
                .<StandardTrafficEvent>forBoundedOutOfOrderness(
                        Duration.ofMillis(config.getWatermarkOutOfOrdernessMs()))
                .withTimestampAssigner((event, timestamp) -> event.getCaptureTime())
                .withIdleness(Duration.ofMillis(config.getWatermarkIdlenessMs()));

        SingleOutputStreamOperator<StandardTrafficEvent> watermarked = parsed
                .assignTimestampsAndWatermarks(watermarkStrategy)
                .name("event-time-watermark")
                .uid("event-time-watermark");

        // 按 plateKey 去重：保持同一车牌流水顺序，避免 keyBy(pointUuid) 重分区
        // 导致重放时轨迹首点/版本 ID 不稳定。
        SingleOutputStreamOperator<StandardTrafficEvent> deduped = watermarked
                .keyBy(StandardTrafficEvent::getPlateKey)
                .process(new DedupProcessFunction(config.dedupStateTtlMs()))
                .name("event-dedup")
                .uid("event-dedup")
                .returns(TypeInformation.of(StandardTrafficEvent.class));

        // ==================== 3. 位置字典广播流 ====================
        DataStream<DictionarySnapshot> dictionaryStream = env
                .addSource(new RedisDictionarySource(config))
                .name("redis-dictionary-source")
                .uid("redis-dictionary-source")
                .setParallelism(1);

        if (config.getKafkaDictionaryTopic() != null
                && !config.getKafkaDictionaryTopic().trim().isEmpty()) {
            FlinkKafkaConsumer<String> dictConsumer = buildKafkaConsumer(
                    java.util.Collections.singletonList(config.getKafkaDictionaryTopic()),
                    config.getKafkaGroupId() + "-dictionary", config);
            DataStream<DictionarySnapshot> dictionaryChanges = env
                    .addSource(dictConsumer)
                    .name("kafka-dictionary-source")
                    .uid("kafka-dictionary-source")
                    .map(new DictionaryChangeParser())
                    .name("parse-dictionary-change")
                    .uid("parse-dictionary-change")
                    .returns(TypeInformation.of(DictionarySnapshot.class));
            dictionaryStream = dictionaryStream.union(dictionaryChanges);
        }

        // 两个广播状态都必须在这里注册，否则 processBroadcastElement 访问版本状态会抛
        // "The requested state does not exist"。
        BroadcastStream<DictionarySnapshot> broadcastDictionary = dictionaryStream
                .broadcast(TrailAggregateProcessFunction.dictionaryDescriptor(),
                        TrailAggregateProcessFunction.dictionaryVersionDescriptor());

        // ==================== 4. 轨迹聚合 ====================
        SingleOutputStreamOperator<TrailVersion> versions = deduped
                .keyBy(StandardTrafficEvent::getPlateKey)
                .connect(broadcastDictionary)
                .process(new TrailAggregateProcessFunction(config))
                .name("trail-aggregate")
                .uid("trail-aggregate")
                .returns(TypeInformation.of(TrailVersion.class));

        // ==================== 5. 结果输出 ====================
        versions.addSink(new TrailLiveRedisSink(config))
                .name("redis-live-trail-sink")
                .uid("redis-live-trail-sink");
        versions.addSink(new GaussDbTrailSink(config))
                .name("gaussdb-trail-sink")
                .uid("gaussdb-trail-sink");
        versions.addSink(new KafkaTrailVersionSink(config))
                .name("trail-version-kafka-sink")
                .uid("trail-version-kafka-sink");

        // ==================== 6. DLQ ====================
        List<DataStream<DlqRecord>> dlqStreams = new ArrayList<>();
        dlqStreams.add(parsed.getSideOutput(FlinkOutputTags.PARSE_ERROR));
        dlqStreams.add(deduped.getSideOutput(FlinkOutputTags.DEDUP_CONFLICT));
        dlqStreams.add(versions.getSideOutput(FlinkOutputTags.INVALID_EVENT));
        dlqStreams.add(versions.getSideOutput(FlinkOutputTags.PENDING_OVERFLOW));
        dlqStreams.add(versions.getSideOutput(FlinkOutputTags.LATE_EVENT));

        DataStream<DlqRecord> dlq = dlqStreams.get(0);
        for (int i = 1; i < dlqStreams.size(); i++) {
            dlq = dlq.union(dlqStreams.get(i));
        }
        dlq.addSink(new KafkaDlqSink(config))
                .name("dlq-kafka-sink")
                .uid("dlq-kafka-sink");
    }

    private static void configureCheckpointing(StreamExecutionEnvironment env, TrailJobConfig config)
            throws Exception {
        env.enableCheckpointing(config.getCheckpointIntervalMs(), CheckpointingMode.EXACTLY_ONCE);
        CheckpointConfig checkpointConfig = env.getCheckpointConfig();
        checkpointConfig.setCheckpointTimeout(config.getCheckpointTimeoutMs());
        checkpointConfig.setMinPauseBetweenCheckpoints(config.getCheckpointMinPauseMs());
        checkpointConfig.setMaxConcurrentCheckpoints(1);
        checkpointConfig.enableExternalizedCheckpoints(
                CheckpointConfig.ExternalizedCheckpointCleanup.RETAIN_ON_CANCELLATION);
        checkpointConfig.setTolerableCheckpointFailureNumber(3);

        if (config.getCheckpointStorage() != null && !config.getCheckpointStorage().trim().isEmpty()) {
            checkpointConfig.setCheckpointStorage(config.getCheckpointStorage());
        }
        if (config.isRocksdbEnabled()) {
            String checkpointPath = config.getCheckpointStorage();
            if (checkpointPath == null || checkpointPath.trim().isEmpty()) {
                checkpointPath = "file:///tmp/car-monit-flink-checkpoints";
            }
            env.setStateBackend(new RocksDBStateBackend(checkpointPath, true));
        }
    }

    private static void configureRestart(StreamExecutionEnvironment env, TrailJobConfig config) {
        env.setRestartStrategy(org.apache.flink.api.common.restartstrategy.RestartStrategies
                .fixedDelayRestart(config.getRestartMaxAttempts(),
                        Time.milliseconds(config.getRestartDelayMs())));
    }

    private static FlinkKafkaConsumer<String> buildKafkaConsumer(List<String> topics, String groupId,
                                                                 TrailJobConfig config) {
        Properties props = new Properties();
        props.setProperty("bootstrap.servers", config.getKafkaBootstrapServers());
        props.setProperty("group.id", groupId);
        props.setProperty("enable.auto.commit", "false");
        props.setProperty("auto.offset.reset", "latest");
        if (config.getKafkaSecurityProtocol() != null && !config.getKafkaSecurityProtocol().isEmpty()) {
            props.setProperty("security.protocol", config.getKafkaSecurityProtocol());
        }
        if (config.getKafkaSaslMechanism() != null && !config.getKafkaSaslMechanism().isEmpty()) {
            props.setProperty("sasl.mechanism", config.getKafkaSaslMechanism());
        }
        if (config.getKafkaSaslJaasConfig() != null && !config.getKafkaSaslJaasConfig().isEmpty()) {
            props.setProperty("sasl.jaas.config", config.getKafkaSaslJaasConfig());
        }

        FlinkKafkaConsumer<String> consumer = new FlinkKafkaConsumer<>(topics,
                new SimpleStringSchema(), props);
        String startFrom = config.getKafkaStartFrom() == null
                ? "committed" : config.getKafkaStartFrom().trim().toLowerCase();
        if ("earliest".equals(startFrom)) {
            consumer.setStartFromEarliest();
        } else if ("latest".equals(startFrom)) {
            consumer.setStartFromLatest();
        } else {
            consumer.setStartFromGroupOffsets();
        }
        // checkpoint 成功后才提交 offset，保证与 Flink 状态一致
        consumer.setCommitOffsetsOnCheckpoints(true);
        return consumer;
    }
}
