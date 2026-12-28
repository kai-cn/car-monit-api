/*
 * @description v2 同步作业入口：Kafka(3 topics) → 解析校验 → keyBy(table:pk) → ES bulk sink。
 *              不维护去重状态（2 亿 key 会撑爆堆），重复/乱序由 ES external_gte 吸收。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 * @usage
 *   flink run -c com.ruoyi.flink.sync.SearchSyncJob flink-trail-search-sync.jar \
 *     --bootstrap-servers=kafka:29092 --es=http://elasticsearch:9200
 */
package com.ruoyi.flink.sync;

import com.ruoyi.flink.common.cdc.ChangeEvent;
import org.apache.flink.api.common.eventtime.WatermarkStrategy;
import org.apache.flink.api.common.serialization.SimpleStringSchema;
import org.apache.flink.connector.kafka.source.KafkaSource;
import org.apache.flink.connector.kafka.source.enumerator.initializer.OffsetsInitializer;
import org.apache.flink.streaming.api.CheckpointingMode;
import org.apache.flink.streaming.api.datastream.DataStream;
import org.apache.flink.streaming.api.datastream.SingleOutputStreamOperator;
import org.apache.flink.streaming.api.environment.StreamExecutionEnvironment;
import org.apache.flink.util.ParameterTool;   // Flink 2.0 起从 api.java.utils 迁到 util
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * 同步作业。
 */
public final class SearchSyncJob {

    private static final Logger LOG = LoggerFactory.getLogger(SearchSyncJob.class);

    private SearchSyncJob() {
    }

    public static void main(String[] args) throws Exception {
        // Flink 的 ParameterTool 只认 `--key value`，不认 `--key=value`：
        // 后者会被整体忽略并静默回落默认值（实测：作业连 127.0.0.1:9092 而不是 kafka:29092，
        // 表现为「作业 RUNNING、零消费、零报错」）。这里统一归一化，两种写法都支持。
        ParameterTool params = ParameterTool.fromArgs(normalizeArgs(args));
        String bootstrap = params.get("bootstrap-servers", "127.0.0.1:9092");
        String topics = params.get("topics", "search-sync-v2-flow,search-sync-v2-fee,search-sync-v2-trail");
        String group = params.get("group", "flink-search-sync-v2");
        String es = params.get("es", "http://127.0.0.1:9200");
        String esUser = params.get("es-user", "");
        String esPassword = params.get("es-password", "");
        String dlqTopic = params.get("dlq-topic", "search-sync-v2-dlq");
        int batch = params.getInt("batch", 500);
        long flushMs = params.getLong("flush-ms", 1000);
        long checkpointMs = params.getLong("checkpoint-ms", 30000);
        // 整行回查（opt2 投影）：传入 jdbc-url 即启用，CDC 事件 index 前按主键重建完整文档
        String jdbcUrl = params.get("jdbc-url", "");
        String jdbcUser = params.get("jdbc-user", "postgres");
        String jdbcPassword = params.get("jdbc-password", "");
        String schema = params.get("schema", "jl_data01");

        // 新旧链路切换开关：默认写 v2 索引（snapshot-flow-v2-YYYYMM）；
        // 生产切到 v3 时传 --index-prefix snapshot=snapshot-flow,fee=fee-records,trail=trail-fitting，
        // 写入立刻落到 v3 的月索引上（模板/别名由 pro-business-api 的 v3 bootstrap 建）。
        String prefixSpec = params.get("index-prefix", "");
        java.util.Map<String, String> prefixes = com.ruoyi.flink.common.search.SearchTables
                .applyIndexPrefixOverrides(
                        com.ruoyi.flink.common.search.SearchTables.parseIndexPrefixOverrides(prefixSpec));
        LOG.info("索引前缀: {}（来源: {}）", prefixes,
                prefixSpec.isEmpty() ? "代码默认（v2）" : "--index-prefix");

        StreamExecutionEnvironment env = StreamExecutionEnvironment.getExecutionEnvironment();
        env.enableCheckpointing(checkpointMs, CheckpointingMode.EXACTLY_ONCE);
        env.getCheckpointConfig().setMinPauseBetweenCheckpoints(10000);
        env.getCheckpointConfig().setCheckpointTimeout(120000);
        env.getCheckpointConfig().setMaxConcurrentCheckpoints(1);

        KafkaSource<String> source = KafkaSource.<String>builder()
                .setBootstrapServers(bootstrap)
                .setTopics(topics.split(","))
                .setGroupId(group)
                .setStartingOffsets(OffsetsInitializer.committedOffsets(
                        org.apache.kafka.clients.consumer.OffsetResetStrategy.EARLIEST))
                .setValueOnlyDeserializer(new SimpleStringSchema())
                .setProperty("partition.discovery.interval.ms", "60000")
                .build();

        DataStream<String> raw = env.fromSource(source, WatermarkStrategy.noWatermarks(), "kafka-search-sync-v2");
        SingleOutputStreamOperator<ChangeEvent> events = raw
                .process(new EventParseFunction(bootstrap, dlqTopic))
                .name("parse-validate").uid("parse-validate");

        events.keyBy(e -> e.getTable() + ":" + e.getPrimaryKey())
                .sinkTo(new EsBulkSink(es, esUser, esPassword, bootstrap, dlqTopic, batch, flushMs,
                        jdbcUrl, jdbcUser, jdbcPassword, schema))
                .name("es-bulk-sink").uid("es-bulk-sink")
                .setParallelism(params.getInt("sink-parallelism", 4));

        LOG.info("提交作业 search-sync-v2: bootstrap={}, topics={}, es={}", bootstrap, topics, es);
        env.execute("search-sync-v2");
    }

    /** 把 `--key=value` 拆成 `--key value`，其余参数原样保留。 */
    static String[] normalizeArgs(String[] args) {
        java.util.List<String> out = new java.util.ArrayList<String>(args.length * 2);
        for (String arg : args) {
            if (arg != null && arg.startsWith("--")) {
                int eq = arg.indexOf('=');
                if (eq > 2) {
                    out.add(arg.substring(0, eq));
                    out.add(arg.substring(eq + 1));
                    continue;
                }
            }
            out.add(arg);
        }
        return out.toArray(new String[0]);
    }
}
