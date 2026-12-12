package com.ruoyi.flink.archive;

import java.nio.file.Paths;
import java.time.Clock;
import java.util.LinkedHashMap;
import java.util.Map;
import org.apache.flink.api.common.eventtime.WatermarkStrategy;
import org.apache.flink.api.common.functions.OpenContext;
import org.apache.flink.api.common.state.ValueState;
import org.apache.flink.api.common.state.ValueStateDescriptor;
import org.apache.flink.connector.kafka.source.KafkaSource;
import org.apache.flink.connector.kafka.source.enumerator.initializer.OffsetsInitializer;
import org.apache.flink.connector.kafka.source.reader.deserializer.KafkaRecordDeserializationSchema;
import org.apache.flink.streaming.api.datastream.DataStream;
import org.apache.flink.streaming.api.datastream.SingleOutputStreamOperator;
import org.apache.flink.streaming.api.environment.StreamExecutionEnvironment;
import org.apache.flink.streaming.api.functions.ProcessFunction;
import org.apache.flink.util.Collector;
import org.apache.flink.util.OutputTag;
import org.apache.kafka.clients.consumer.OffsetResetStrategy;
import org.apache.kafka.common.TopicPartition;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Bronze 归档作业：Kafka → 契约校验 → PII → Iceberg Bronze。
 *
 * <p><b>位点恢复顺序</b>：优先 Flink checkpoint（精确一次），无 checkpoint 时回退到
 * Iceberg 快照里的 {@code lakehouse.kafka.offsets}；两者都没有才用 {@code earliest}。
 * 这样即使换消费组、误删 topic 或灾备重建，也不会重复灌历史。
 *
 * <p><b>启动</b>：
 * <pre>
 *   flink run flink-trail-archive.jar \
 *     --kafka.bootstrap kafka:9092 --kafka.topic traffic.raw.v1 \
 *     --catalog.type rest --catalog.uri http://iceberg-rest:8181 \
 *     --catalog.warehouse s3://lake/warehouse \
 *     --crypto.aes.keys '{"v1":"hex:..."}' --crypto.aes.active v1 \
 *     --crypto.plate.keys '{"v1":"hex:..."}' --crypto.plate.active v1
 * </pre>
 *
 * @author A-流
 * @since T-05
 */
public final class ArchiveJob {

    private static final Logger LOG = LoggerFactory.getLogger(ArchiveJob.class);

    /** 契约/DQ 拒绝的事件走侧输出，由 DLQ sink 接管。 */
    public static final OutputTag<String> DLQ_TAG = new OutputTag<String>("archive-dlq") {
        private static final long serialVersionUID = 1L;
    };

    private ArchiveJob() {
        // 入口类
    }

    /**
     * 入口。
     *
     * @param args {@code --key value}
     * @throws Exception 作业失败
     */
    public static void main(String[] args) throws Exception {
        ArchiveConfig config = ArchiveConfig.from(parseArgs(args));
        config.validate();
        LOG.info("{} 启动，topic={} catalog={}",
                ArchiveModule.describe(), config.kafkaTopic, config.catalogType);
        run(config);
    }

    /**
     * 解析 {@code --key value} 参数（Flink 2.x 不再提供 ParameterTool）。
     *
     * @param args 命令行
     * @return 键值表
     */
    static Map<String, String> parseArgs(String[] args) {
        Map<String, String> map = new LinkedHashMap<String, String>();
        for (int i = 0; i < args.length; i++) {
            String arg = args[i];
            if (!arg.startsWith("--")) {
                continue;
            }
            String key = arg.substring(2);
            String value = "true";
            int eq = key.indexOf('=');
            if (eq >= 0) {
                value = key.substring(eq + 1);
                key = key.substring(0, eq);
            } else if (i + 1 < args.length && !args[i + 1].startsWith("--")) {
                value = args[++i];
            }
            map.put(key, value);
        }
        return map;
    }

    /**
     * 构建并执行作业。
     *
     * @param config 配置
     * @throws Exception 执行失败
     */
    public static void run(ArchiveConfig config) throws Exception {
        StreamExecutionEnvironment env = StreamExecutionEnvironment.getExecutionEnvironment();
        env.enableCheckpointing(config.checkpointIntervalMs);

        KafkaSource<ArchiveMessage> source = buildSource(config);
        DataStream<ArchiveMessage> raw = env.fromSource(
                source, WatermarkStrategy.noWatermarks(), "kafka-traffic-raw");

        SingleOutputStreamOperator<BronzeRow> rows = raw
                .process(new ArchiveFunction(config))
                .name("contract-pii-map")
                .uid("contract-pii-map");

        rows.sinkTo(new ArchiveSink(config)).name("iceberg-bronze").uid("iceberg-bronze");

        // DLQ 侧输出：生产由独立 sink 接 Kafka，本地不接（未消费的侧输出不阻断作业）
        env.execute("flink-trail-archive");
    }

    /**
     * 构造 Kafka source；位点优先 checkpoint，其次 Iceberg 快照。
     *
     * @param config 配置
     * @return source
     */
    static KafkaSource<ArchiveMessage> buildSource(ArchiveConfig config) {
        OffsetsInitializer initializer = OffsetsInitializer.committedOffsets(
                "earliest".equalsIgnoreCase(config.kafkaOffsetReset)
                        ? OffsetResetStrategy.EARLIEST : OffsetResetStrategy.LATEST);

        Map<ArchiveOffsets.TopicPartition, Long> snapshotOffsets = snapshotOffsets(config);
        if (!snapshotOffsets.isEmpty()) {
            Map<TopicPartition, Long> kafkaOffsets = new LinkedHashMap<TopicPartition, Long>();
            for (Map.Entry<ArchiveOffsets.TopicPartition, Long> entry
                    : snapshotOffsets.entrySet()) {
                kafkaOffsets.put(new TopicPartition(
                        entry.getKey().topic(), entry.getKey().partition()), entry.getValue());
            }
            initializer = OffsetsInitializer.offsets(kafkaOffsets);
            LOG.info("从 Iceberg 快照恢复位点：{}", snapshotOffsets);
        }

        return KafkaSource.<ArchiveMessage>builder()
                .setBootstrapServers(config.kafkaBootstrap)
                .setTopics(config.kafkaTopic)
                .setGroupId(config.kafkaGroup)
                .setStartingOffsets(initializer)
                .setDeserializer(new ArchiveMessageDeserializer())
                .build();
    }

    /**
     * 读 Iceberg 快照位点；表不存在时返回空。
     *
     * @param config 配置
     * @return 位点
     */
    static Map<ArchiveOffsets.TopicPartition, Long> snapshotOffsets(ArchiveConfig config) {
        try {
            org.apache.iceberg.catalog.Catalog catalog = ArchiveSink.createCatalog(config);
            if (!catalog.tableExists(BronzeSchema.identifier())) {
                return new LinkedHashMap<ArchiveOffsets.TopicPartition, Long>();
            }
            return ArchiveOffsets.fromTable(catalog.loadTable(BronzeSchema.identifier()), 50);
        } catch (RuntimeException e) {
            LOG.warn("读取 Iceberg 快照位点失败，回退 checkpoint：{}", e.getMessage());
            return new LinkedHashMap<ArchiveOffsets.TopicPartition, Long>();
        }
    }

    private static Map<String, String> configMap(ArchiveConfig config) {
        Map<String, String> map = new LinkedHashMap<String, String>();
        map.put("kafka.topic", config.kafkaTopic);
        map.put("catalog.type", config.catalogType);
        map.put("archive.source", config.archiveSource);
        return map;
    }

    /**
     * 解析 + 校验 + 映射；拒绝的事件进侧输出，不抛异常（抛异常会拖垮 checkpoint）。
     */    static final class ArchiveFunction extends ProcessFunction<ArchiveMessage, BronzeRow> {

        private static final long serialVersionUID = 1L;

        private final ArchiveConfig config;

        private transient BronzeRowFactory factory;

        private transient ValueState<Long> rejected;

        /** 去重缓存：dedupe_key → 首个 ingest_id（LRU，subtask 内近似）。 */
        private transient java.util.LinkedHashMap<String, String> dedupe;

        ArchiveFunction(ArchiveConfig config) {
            this.config = config;
        }

        @Override
        public void open(OpenContext openContext) throws Exception {
            var runtime = getRuntimeContext();
            factory = new BronzeRowFactory(
                    SourceRegistryLoader.load(Paths.get(config.registryPath)),
                    config.protector(),
                    new Ulid(),
                    config.archiveSource,
                    config.strictHash,
                    config.maxFutureSkewSeconds,
                    Clock.systemUTC());
            rejected = runtime.getState(new ValueStateDescriptor<Long>("rejected-count", Long.class));
            final int maxEntries = (int) Math.min(Integer.MAX_VALUE, config.dedupeMaxEntries);
            dedupe = new java.util.LinkedHashMap<String, String>(1024, 0.75f, true) {
                private static final long serialVersionUID = 1L;

                @Override
                protected boolean removeEldestEntry(
                        java.util.Map.Entry<String, String> eldest) {
                    return size() > maxEntries;
                }
            };
        }

        @Override
        public void processElement(ArchiveMessage message, Context ctx,
                                   Collector<BronzeRow> out) {
            try {
                BronzeRow row = factory.build(message.value, message.topic,
                        message.partition, message.offset);
                String first = dedupe.get(row.dedupeKey);
                if (first != null) {
                    row.isDuplicate = true;
                    row.duplicateOf = first;
                } else {
                    dedupe.put(row.dedupeKey, row.ingestId);
                }
                out.collect(row);
            } catch (ArchiveRejectedException e) {
                ctx.output(DLQ_TAG, e.code() + "\t" + e.reason());
                bumpRejected();
            } catch (RuntimeException e) {
                ctx.output(DLQ_TAG, "S999\t" + e.getClass().getSimpleName() + ": " + e.getMessage());
                bumpRejected();
            }
        }

        private void bumpRejected() {
            try {
                Long current = rejected.value();
                rejected.update(current == null ? 1L : current + 1);
            } catch (Exception ignored) {
                // 状态不可用时不阻断主链路
            }
        }
    }
}
