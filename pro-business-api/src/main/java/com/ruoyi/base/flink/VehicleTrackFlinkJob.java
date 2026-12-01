package com.ruoyi.base.flink;

import com.ruoyi.base.flink.aggregate.TrailAggregateProcessFunction;
import com.ruoyi.base.flink.config.TrailJobConfig;
import com.ruoyi.base.flink.dedup.PlateDeduplicateFunction;
import com.ruoyi.base.flink.dictionary.DictionaryBroadcastSource;
import com.ruoyi.base.flink.dictionary.DictionaryKafkaParser;
import com.ruoyi.base.flink.model.DictionarySnapshot;
import com.ruoyi.base.flink.model.TrafficEvent;
import com.ruoyi.base.flink.model.TrailVersion;
import com.ruoyi.base.flink.parse.ParseFunction;
import com.ruoyi.base.flink.sink.GaussDbTrailSink;
import com.ruoyi.base.flink.sink.KafkaDlqSink;
import com.ruoyi.base.flink.sink.TrailKafkaSink;
import com.ruoyi.base.flink.sink.TrailLiveRedisSink;
import com.ruoyi.base.flink.util.SideOutputTags;
import lombok.extern.slf4j.Slf4j;
import org.apache.flink.api.common.eventtime.WatermarkStrategy;
import org.apache.flink.api.common.serialization.SimpleStringSchema;
import org.apache.flink.streaming.api.CheckpointingMode;
import org.apache.flink.streaming.api.datastream.BroadcastStream;
import org.apache.flink.streaming.api.datastream.DataStream;
import org.apache.flink.streaming.api.datastream.SingleOutputStreamOperator;
import org.apache.flink.streaming.api.environment.CheckpointConfig;
import org.apache.flink.streaming.api.environment.StreamExecutionEnvironment;
import org.apache.flink.streaming.connectors.kafka.FlinkKafkaConsumer;
import org.apache.flink.contrib.streaming.state.RocksDBStateBackend;

import java.time.Duration;
import java.util.Collections;
import java.util.Properties;

/**
 * 车辆轨迹实时处理 Job。
 *
 * <p>DAG：Kafka 原始流水 -> 多契约解析 -> 事件时间/水位线 -> 按车牌去重
 * -> 广播字典连接 -> 轨迹聚合 -> Redis / GaussDB / 下游 Kafka。</p>
 */
@Slf4j
public class VehicleTrackFlinkJob {

    private VehicleTrackFlinkJob() {
    }

    public static void main(String[] args) throws Exception {
        TrailJobConfig config = TrailJobConfig.load();
        config.validate();
        StreamExecutionEnvironment env = StreamExecutionEnvironment.getExecutionEnvironment();
        buildGraph(env, config);
        env.execute(config.getJobName());
    }

    public static void buildGraph(StreamExecutionEnvironment env, TrailJobConfig config) throws Exception {
        env.setParallelism(config.getParallelism());
        env.enableCheckpointing(config.getCheckpointIntervalMs(), CheckpointingMode.EXACTLY_ONCE);
        env.getCheckpointConfig().setCheckpointTimeout(config.getCheckpointTimeoutMs());
        env.getCheckpointConfig().setMinPauseBetweenCheckpoints(config.getCheckpointMinPauseMs());
        env.getCheckpointConfig().setMaxConcurrentCheckpoints(1);
        env.getCheckpointConfig().enableExternalizedCheckpoints(
                CheckpointConfig.ExternalizedCheckpointCleanup.RETAIN_ON_CANCELLATION);
        if (config.isRocksdbEnabled()) {
            env.setStateBackend(new RocksDBStateBackend(config.getCheckpointStorage(), true));
        }
        log.info("[Flink Job] 构建 {}，checkpoint={}ms, parallelism={}",
                config.getJobName(), config.getCheckpointIntervalMs(), config.getParallelism());

        SingleOutputStreamOperator<TrafficEvent> parsed = env
                .addSource(createKafkaConsumer(config))
                .name("kafka-raw-source").uid("kafka-raw-source")
                .process(new ParseFunction())
                .name("parse-standard-event").uid("parse-standard-event");

        parsed.getSideOutput(SideOutputTags.PARSE_ERROR)
                .addSink(new KafkaDlqSink(config, "parse"))
                .name("parse-dlq-sink").uid("parse-dlq-sink");

        DataStream<TrafficEvent> timed = parsed
                .assignTimestampsAndWatermarks(WatermarkStrategy.<TrafficEvent>forBoundedOutOfOrderness(
                                Duration.ofMillis(config.getWatermarkOutOfOrdernessMs()))
                        .withIdleness(Duration.ofMillis(config.getWatermarkIdlenessMs()))
                        .withTimestampAssigner((event, previous) -> event.getCaptureTime()))
                .name("event-time-watermark").uid("event-time-watermark");

        DataStream<TrafficEvent> deduplicated = timed
                .keyBy(TrafficEvent::getPlateKey)
                .process(new PlateDeduplicateFunction(config))
                .name("plate-dedup").uid("plate-dedup");

        BroadcastStream<DictionarySnapshot> dictionary = createDictionaryStream(env, config)
                .broadcast(TrailAggregateProcessFunction.dictStateDescriptor(),
                        TrailAggregateProcessFunction.dictVersionDescriptor());

        DataStream<TrailVersion> versions = deduplicated
                .keyBy(TrafficEvent::getPlateKey)
                .connect(dictionary)
                .process(new TrailAggregateProcessFunction(config))
                .name("trail-aggregate").uid("trail-aggregate");

        versions.addSink(new TrailLiveRedisSink(config))
                .name("redis-live-trail-sink").uid("redis-live-trail-sink");
        versions.addSink(new GaussDbTrailSink(config))
                .name("gaussdb-trail-sink").uid("gaussdb-trail-sink");
        if (config.getTrailVersionTopic() != null && !config.getTrailVersionTopic().trim().isEmpty()) {
            versions.addSink(new TrailKafkaSink(config, config.getTrailVersionTopic()))
                    .name("trail-version-kafka-sink").uid("trail-version-kafka-sink");
        }
    }

    private static FlinkKafkaConsumer<String> createKafkaConsumer(TrailJobConfig config) {
        Properties props = new Properties();
        props.setProperty("bootstrap.servers", config.getKafkaBootstrapServers());
        props.setProperty("group.id", config.getKafkaGroupId());
        props.setProperty("auto.offset.reset", config.getKafkaStartFrom());
        props.setProperty("enable.auto.commit", "false");
        FlinkKafkaConsumer<String> consumer = new FlinkKafkaConsumer<>(
                config.getKafkaInputTopics(), new SimpleStringSchema(), props);
        if ("earliest".equalsIgnoreCase(config.getKafkaStartFrom())) {
            consumer.setStartFromEarliest();
        } else {
            consumer.setStartFromLatest();
        }
        return consumer;
    }

    private static DataStream<DictionarySnapshot> createDictionaryStream(
            StreamExecutionEnvironment env, TrailJobConfig config) {
        DataStream<DictionarySnapshot> full = env
                .addSource(new DictionaryBroadcastSource(config.getRedisUri(), 30_000L))
                .name("redis-dictionary-source").uid("redis-dictionary-source");
        String topic = config.getKafkaDictionaryTopic();
        if (topic == null || topic.trim().isEmpty()) {
            return full;
        }
        Properties props = new Properties();
        props.setProperty("bootstrap.servers", config.getKafkaBootstrapServers());
        props.setProperty("group.id", config.getKafkaGroupId() + "-dict");
        props.setProperty("auto.offset.reset", "latest");
        props.setProperty("enable.auto.commit", "false");
        DataStream<DictionarySnapshot> incremental = env
                .addSource(new FlinkKafkaConsumer<>(Collections.singletonList(topic),
                        new SimpleStringSchema(), props))
                .name("kafka-dictionary-source").uid("kafka-dictionary-source")
                .map(DictionaryKafkaParser::parse)
                .name("dictionary-parse").uid("dictionary-parse");
        return full.union(incremental);
    }
}
