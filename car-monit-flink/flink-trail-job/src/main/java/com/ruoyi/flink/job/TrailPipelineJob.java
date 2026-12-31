/*
 * @description 轨迹流处理作业拓扑。设计要点（与 v2 设计文档的差异见架构评审文档）：
 *              1) 单一 Kafka 入口 + 分支写原始 ODS，避免「原始入库」与「轨迹计算」消费两遍 Kafka；
 *              2) 去重放在车牌 keyed state 内，而不是 keyBy(eventId)——后者会为每条流水建一个 key，
 *                 70 万/日 × 7 天 = 490 万 key，RocksDB 元数据开销远大于收益；
 *              3) 字典采用「启动快照 + 广播增量」，启动快照直接读 DB/本地快照，不依赖 Redis 可用性；
 *              4) 轨迹发布为幂等 upsert（delete by cid + insert），天然支持 checkpoint 重放。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 * @usage java -cp flink-trail-job.jar com.ruoyi.flink.job.TrailPipelineJob --kafka.bootstrap.servers=... --jdbc.url=...
 */
package com.ruoyi.flink.job;

import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.dict.Dictionary;
import com.ruoyi.flink.common.dict.DictionaryLoader;
import com.ruoyi.flink.common.model.StandardEvent;
import com.ruoyi.flink.common.model.TrailFittingRow;
import com.ruoyi.flink.job.function.DictionaryBroadcastFunction;
import com.ruoyi.flink.job.function.EnvelopeParser;
import com.ruoyi.flink.job.function.TrailAggregateFunction;
import com.ruoyi.flink.job.sink.DlqRecord;
import com.ruoyi.flink.job.sink.KafkaDlqSink;
import com.ruoyi.flink.job.sink.RawOdsJdbcSink;
import com.ruoyi.flink.job.sink.RedisLiveTrailSink;
import com.ruoyi.flink.job.sink.TrailFittingJdbcSink;
import com.ruoyi.flink.job.source.RawRecord;
import com.ruoyi.flink.job.source.RawRecordDeserializer;
import org.apache.flink.api.common.eventtime.WatermarkStrategy;
import org.apache.flink.api.common.state.MapStateDescriptor;
import org.apache.flink.api.common.typeinfo.BasicTypeInfo;
import org.apache.flink.api.common.typeinfo.TypeInformation;
import org.apache.flink.api.java.typeutils.GenericTypeInfo;
import org.apache.flink.connector.kafka.source.KafkaSource;
import org.apache.flink.connector.kafka.source.enumerator.initializer.OffsetsInitializer;
import org.apache.flink.streaming.api.CheckpointingMode;
import org.apache.flink.streaming.api.datastream.BroadcastStream;
import org.apache.flink.streaming.api.datastream.DataStream;
import org.apache.flink.streaming.api.datastream.SingleOutputStreamOperator;
import org.apache.flink.streaming.api.environment.CheckpointConfig;
import org.apache.flink.streaming.api.environment.StreamExecutionEnvironment;
import org.apache.flink.util.OutputTag;
import org.apache.kafka.clients.consumer.OffsetResetStrategy;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.time.Duration;
import java.util.Map;

/**
 * 轨迹流处理作业主类。
 */
public final class TrailPipelineJob {

    private static final Logger LOG = LoggerFactory.getLogger(TrailPipelineJob.class);

    /** 字典广播状态描述符。 */
    public static final MapStateDescriptor<String, Dictionary> DICTIONARY_STATE =
            new MapStateDescriptor<String, Dictionary>("trail-dictionary",
                    BasicTypeInfo.STRING_TYPE_INFO, new GenericTypeInfo<Dictionary>(Dictionary.class));

    private TrailPipelineJob() {
    }

    public static void main(String[] args) throws Exception {
        PipelineOptions options = PipelineOptions.fromArgs(args);
        for (Map.Entry<String, String> entry : options.describe().entrySet()) {
            LOG.info("配置 {} = {}", entry.getKey(), entry.getValue());
        }
        StreamExecutionEnvironment env = StreamExecutionEnvironment.getExecutionEnvironment();
        build(env, options);
        String restorePath = options.get("restore.savepoint.path", "").trim();
        if (!restorePath.isEmpty()) {
            LOG.info("从外部 checkpoint/savepoint 恢复（NO_CLAIM 不删除原文件）: {}", restorePath);
            org.apache.flink.streaming.api.graph.StreamGraph streamGraph = env.getStreamGraph();
            streamGraph.setJobName("car-monit-trail-pipeline");
            streamGraph.setSavepointRestoreSettings(
                    org.apache.flink.runtime.jobgraph.SavepointRestoreSettings.forPath(
                            restorePath, true,
                            org.apache.flink.core.execution.RecoveryClaimMode.NO_CLAIM));
            env.execute(streamGraph);
        } else {
            env.execute("car-monit-trail-pipeline");
        }
    }

    /**
     * 构建完整流水线。抽成独立方法是为了让端到端联调工具能在同一 JVM 内
     * 用 {@code executeAsync()} 启动作业并在测试结束后 cancel，而不必外部 kill 进程。
     */
    public static void build(StreamExecutionEnvironment env, PipelineOptions options) {
        configureEnvironment(env, options);

        Dictionary bootstrap = DictionaryLoader.load(options);

        // 消费起点：优先用已提交位点；无位点时按 kafka.startup.mode 决定 earliest/latest。
        // 此前硬编码 EARLIEST 且不读配置，换 group.id 或首启会把 topic 全量重放一遍
        // （实测 3 万条历史事件被重新写进 ODS 历史分区，而列存分区无法回滚）。
        String startupMode = options.get("kafka.startup.mode");
        OffsetResetStrategy resetStrategy = (startupMode != null
                && "latest".equalsIgnoreCase(startupMode.trim()))
                ? OffsetResetStrategy.LATEST : OffsetResetStrategy.EARLIEST;
        KafkaSource<RawRecord> source = KafkaSource.<RawRecord>builder()
                .setBootstrapServers(options.kafkaBootstrap())
                .setTopics(options.rawTopic())
                .setGroupId(options.groupId())
                .setStartingOffsets(OffsetsInitializer.committedOffsets(resetStrategy))
                .setProperty("commit.offsets.on.checkpoint", "true")
                .setProperty("partition.discovery.interval.ms", "60000")
                .setDeserializer(new RawRecordDeserializer())
                .build();

        DataStream<RawRecord> raw = env.fromSource(source, WatermarkStrategy.noWatermarks(), "kafka-raw-source")
                .uid("kafka-raw-source")
                .setParallelism(options.parallelism());

        SingleOutputStreamOperator<StandardEvent> parsed = raw
                .process(new EnvelopeParser(options))
                .name("envelope-parser")
                .uid("envelope-parser")
                .setParallelism(options.parallelism());

        SingleOutputStreamOperator<StandardEvent> timestamped = parsed
                .assignTimestampsAndWatermarks(WatermarkStrategy
                        .<StandardEvent>forBoundedOutOfOrderness(Duration.ofSeconds(options.getLong("job.watermark.seconds")))
                        .withIdleness(Duration.ofSeconds(options.getLong("job.watermark.idleness.seconds")))
                        .withTimestampAssigner((event, timestamp) -> event.getCaptureTime().toEpochMilli()))
                .name("assign-watermark")
                .uid("assign-watermark");

        // 字典广播：启动快照保证首个元素也能解析，广播流承载后续增量
        BroadcastStream<Dictionary> dictionaryStream = env
                .fromElements(bootstrap)
                .name("dictionary-bootstrap")
                .uid("dictionary-bootstrap")
                .broadcast(DICTIONARY_STATE);

        SingleOutputStreamOperator<StandardEvent> enriched = timestamped
                .connect(dictionaryStream)
                .process(new DictionaryBroadcastFunction(options, bootstrap))
                .name("dictionary-resolve")
                .uid("dictionary-resolve")
                .setParallelism(options.parallelism());

        // 分支一：原始流水入库（ODS + 全量归档）
        if (options.getBoolean("sink.raw.enabled")) {
            enriched.sinkTo(new RawOdsJdbcSink(options))
                    .name("raw-ods-sink")
                    .uid("raw-ods-sink")
                    .setParallelism(options.parallelism());
        }

        // 分支二：轨迹聚合
        SingleOutputStreamOperator<TrailFittingRow> trails = enriched
                .keyBy(StandardEvent::getPlateKey)
                .process(new TrailAggregateFunction(options))
                .name("trail-aggregate")
                .uid("trail-aggregate")
                .setParallelism(options.parallelism());

        trails.sinkTo(new TrailFittingJdbcSink(options))
                .name("trail-fitting-sink")
                .uid("trail-fitting-sink")
                .setParallelism(options.parallelism());

        if (options.getBoolean("redis.enabled")) {
            trails.sinkTo(new RedisLiveTrailSink(options))
                    .name("redis-live-sink")
                    .uid("redis-live-sink")
                    .setParallelism(options.parallelism());
        }

        // DLQ：解析失败、去重冲突、迟到超窗
        DataStream<DlqRecord> dlq = parsed.getSideOutput(EnvelopeParser.INVALID_TAG)
                .union(trails.getSideOutput(TrailAggregateFunction.LATE_TAG));
        dlq.sinkTo(new KafkaDlqSink(options, options.get("kafka.topic.dlq")))
                .name("dlq-sink")
                .uid("dlq-sink")
                .setParallelism(1);

    }

    private static void configureEnvironment(StreamExecutionEnvironment env, PipelineOptions options) {
        // Flink 2.x 把 setStateBackend / setRestartStrategy / setCheckpointStorage(String)
        // 全部收敛到 Configuration，必须一次性 configure，不能分多次覆盖。
        org.apache.flink.configuration.Configuration conf = new org.apache.flink.configuration.Configuration();

        long interval = options.getLong("job.checkpoint.interval.ms");
        env.enableCheckpointing(interval, CheckpointingMode.EXACTLY_ONCE);
        env.getCheckpointConfig().setMinPauseBetweenCheckpoints(options.getLong("job.checkpoint.min-pause.ms"));
        env.getCheckpointConfig().setCheckpointTimeout(options.getLong("job.checkpoint.timeout.ms"));
        env.getCheckpointConfig().setMaxConcurrentCheckpoints(1);
        env.getCheckpointConfig().setExternalizedCheckpointRetention(
                org.apache.flink.configuration.ExternalizedCheckpointRetention.RETAIN_ON_CANCELLATION);
        String checkpointDir = options.get("job.checkpoint.dir", "");
        if (!checkpointDir.isEmpty()) {
            conf.set(org.apache.flink.configuration.CheckpointingOptions.CHECKPOINTS_DIRECTORY, checkpointDir);
            // 状态超过默认 5MB 内存上限会触发 checkpoint 失败，指定目录时改用文件系统存储
            conf.set(org.apache.flink.configuration.CheckpointingOptions.CHECKPOINT_STORAGE, "filesystem");
        }

        String backend = options.get("job.state.backend", "hashmap");
        conf.set(org.apache.flink.configuration.StateBackendOptions.STATE_BACKEND,
                "rocksdb".equalsIgnoreCase(backend) ? "rocksdb" : "hashmap");

        int restartAttempts = options.getInt("job.restart.max-attempts");
        long restartDelayMs = options.getLong("job.restart.delay.ms");
        conf.set(org.apache.flink.configuration.RestartStrategyOptions.RESTART_STRATEGY, "fixed-delay");
        conf.set(org.apache.flink.configuration.RestartStrategyOptions.RESTART_STRATEGY_FIXED_DELAY_ATTEMPTS,
                restartAttempts);
        conf.set(org.apache.flink.configuration.RestartStrategyOptions.RESTART_STRATEGY_FIXED_DELAY_DELAY,
                java.time.Duration.ofMillis(restartDelayMs));

        env.configure(conf);
        env.getConfig().setAutoWatermarkInterval(1000L);
    }
}
