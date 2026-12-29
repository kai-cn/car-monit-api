package com.ruoyi.flink.archive;

import java.io.IOException;
import java.io.Serializable;
import java.nio.ByteBuffer;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.apache.flink.api.connector.sink2.Sink;
import org.apache.flink.api.connector.sink2.SinkWriter;
import org.apache.flink.api.connector.sink2.WriterInitContext;
import org.apache.iceberg.AppendFiles;
import org.apache.iceberg.CatalogProperties;
import org.apache.iceberg.CatalogUtil;
import org.apache.iceberg.DataFile;
import org.apache.iceberg.PartitionKey;
import org.apache.iceberg.PartitionSpec;
import org.apache.iceberg.Schema;
import org.apache.iceberg.Table;
import org.apache.iceberg.exceptions.CommitFailedException;
import org.apache.iceberg.catalog.Catalog;
import org.apache.iceberg.data.GenericRecord;
import org.apache.iceberg.data.Record;
import org.apache.iceberg.data.parquet.GenericParquetWriter;
import org.apache.iceberg.io.DataWriter;
import org.apache.iceberg.io.OutputFile;
import org.apache.iceberg.parquet.Parquet;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Iceberg Bronze sink：按 checkpoint 提交快照，并把本批 Kafka 位点写进
 * {@code snapshot_properties}。
 *
 * <p><b>为什么不用 FlinkSink</b>：{@code FlinkSink.forRowData(...).snapshotProperties(...)}
 * 的属性是作业级静态值，而我们要的是<b>每批</b>位点——这是重启后从 Iceberg 快照恢复
 * 消费位置的唯一依据。自己提交才能精确控制。
 *
 * <p><b>一致性语义</b>：{@code flush} 时先写 Parquet、再提交 Iceberg 快照，最后才让
 * Flink checkpoint 完成。checkpoint 失败会重放，重放产生的重复行由 {@code is_duplicate}
 * 吸收——这与 Python 基座"先写湖再提交位点"的取舍一致：<b>宁可重放，不可丢数</b>。
 *
 * @author A-流
 * @since T-05
 */
public class ArchiveSink implements Sink<BronzeRow> {

    private static final long serialVersionUID = 1L;

    private static final Logger LOG = LoggerFactory.getLogger(ArchiveSink.class);

    private final ArchiveConfig config;

    /**
     * @param config 配置
     */
    public ArchiveSink(ArchiveConfig config) {
        this.config = config;
    }

    @Override
    public SinkWriter<BronzeRow> createWriter(WriterInitContext context) throws IOException {
        return new ArchiveWriter(config);
    }

    /**
     * 建 Catalog：反射加载实现类，避免把 hadoop-common 拖进编译期。
     *
     * @param config 配置
     * @return Catalog
     */
    public static Catalog createCatalog(ArchiveConfig config) {
        String impl;
        if ("in-memory".equals(config.catalogType)) {
            impl = "org.apache.iceberg.inmemory.InMemoryCatalog";
        } else if ("hadoop".equals(config.catalogType)) {
            impl = "org.apache.iceberg.hadoop.HadoopCatalog";
        } else if ("jdbc".equals(config.catalogType)) {
            impl = "org.apache.iceberg.jdbc.JdbcCatalog";
        } else {
            impl = "org.apache.iceberg.rest.RESTCatalog";
        }
        Map<String, String> props = new HashMap<String, String>(config.catalogProperties);
        if (config.catalogUri != null && !config.catalogUri.isEmpty()) {
            props.put(CatalogProperties.URI, config.catalogUri);
        }
        if (config.catalogWarehouse != null && !config.catalogWarehouse.isEmpty()) {
            props.put(CatalogProperties.WAREHOUSE_LOCATION, config.catalogWarehouse);
        }
        try {
            Class<?> clazz = Class.forName(impl);
            Catalog catalog = (Catalog) clazz.getDeclaredConstructor().newInstance();
            // Iceberg 1.12 的 HadoopCatalog 实现 Configurable，initialize() 直接读 this.conf；
            // 不先 setConf 会以 conf=null 调 Util.getFs → NPE。hadoop 仅在运行时存在，用反射避编译期依赖。
            try {
                Class<?> configurable = Class.forName("org.apache.hadoop.conf.Configurable");
                if (configurable.isInstance(catalog)) {
                    Object hconf = Class.forName("org.apache.hadoop.conf.Configuration")
                            .getDeclaredConstructor().newInstance();
                    configurable.getMethod("setConf", Class.forName("org.apache.hadoop.conf.Configuration"))
                            .invoke(catalog, hconf);
                }
            } catch (ClassNotFoundException ignored) {
                // 非 hadoop catalog（in-memory 等）没有 Configurable，跳过
            }
            catalog.initialize(config.catalogName, props);
            return catalog;
        } catch (ReflectiveOperationException e) {
            throw new IllegalStateException("无法加载 Iceberg Catalog: " + impl, e);
        }
    }

    /** 写手：缓冲 → 写 Parquet → 提交快照。 */
    static final class ArchiveWriter implements SinkWriter<BronzeRow> {

        private final ArchiveConfig config;

        private final Table table;

        private final List<BronzeRow> buffer = new ArrayList<BronzeRow>();

        private final Map<ArchiveOffsets.TopicPartition, Long> pendingOffsets =
                new LinkedHashMap<ArchiveOffsets.TopicPartition, Long>();

        private long committedRows;

        private long committedBatches;

        ArchiveWriter(ArchiveConfig config) {
            this.config = config;
            Catalog catalog = createCatalog(config);
            this.table = BronzeSchema.ensureTable(catalog, config.targetFileSizeBytes);
            LOG.info("{} 已连接 Bronze 表 {}，当前快照 {}",
                    ArchiveModule.describe(), table.name(),
                    table.currentSnapshot() == null ? "无" : table.currentSnapshot().snapshotId());
        }

        @Override
        public void write(BronzeRow element, Context context) {
            buffer.add(element);
            ArchiveOffsets.TopicPartition tp =
                    new ArchiveOffsets.TopicPartition(element.kafkaTopic, element.kafkaPartition);
            Long current = pendingOffsets.get(tp);
            long next = element.kafkaOffset + 1;
            if (current == null || next > current) {
                pendingOffsets.put(tp, next);
            }
            // 行数上限兜底：超了就先落一次快照，不等 checkpoint。
            // 位点跟着快照一起提交，所以提前落盘不会丢位点，只是文件更碎一些。
            if (buffer.size() >= config.maxBufferRows) {
                try {
                    commit();
                } catch (IOException e) {
                    throw new RuntimeException("缓冲超限提前提交失败", e);
                }
            }
        }

        @Override
        public void flush(boolean endOfInput) throws IOException {
            if (buffer.isEmpty()) {
                return;
            }
            commit();
        }

        @Override
        public void close() throws Exception {
            if (!buffer.isEmpty()) {
                commit();
            }
        }

        /** 写 Parquet 并提交一个 Iceberg 快照（带位点属性）。 */
        private void commit() throws IOException {
            Schema schema = table.schema();
            PartitionSpec spec = table.spec();
            Map<Integer, List<BronzeRow>> byPartition =
                    new LinkedHashMap<Integer, List<BronzeRow>>();

            for (BronzeRow row : buffer) {
                int day = (int) row.eventTime.toLocalDate().toEpochDay();
                List<BronzeRow> group = byPartition.get(day);
                if (group == null) {
                    group = new ArrayList<BronzeRow>();
                    byPartition.put(day, group);
                }
                group.add(row);
            }

            List<DataFile> files = new ArrayList<DataFile>();
            for (Map.Entry<Integer, List<BronzeRow>> entry : byPartition.entrySet()) {
                files.add(writePartition(schema, spec, entry.getKey(), entry.getValue()));
            }

            String batchId = UUID.randomUUID().toString();
            commitWithRetry(files, batchId);
            String offsetsJson = ArchiveOffsets.encode(pendingOffsets);

            committedRows += buffer.size();
            committedBatches += 1;
            LOG.info("提交 Bronze 快照：rows={} files={} batch={} offsets={}",
                    buffer.size(), files.size(), batchId, offsetsJson);

            buffer.clear();
            pendingOffsets.clear();
        }

        /**
         * 提交快照，带冲突重试与位点合并。
         *
         * <p><b>为什么必须重试</b>：sink 并行度 &gt; 1 时多个 subtask 同时向同一张表提交，
         * Iceberg 的乐观并发控制会让后到者抛 {@link CommitFailedException}。
         * 不重试的后果是任务反复失败重启，位点却已经前进——数据静默丢失。
         *
         * <p><b>为什么必须合并位点</b>：每个 subtask 只持有自己分区的位点，
         * 直接写会覆盖掉其他 subtask 的进度，重启后从旧位点重放（或更糟，跳过）。
         * 这里以最新快照的位点为基线，按分区块取 max 后合并提交。
         */
        private void commitWithRetry(List<DataFile> files, String batchId) throws IOException {
            final int maxAttempts = 8;
            for (int attempt = 1; ; attempt++) {
                try {
                    // 必须先 refresh：并行度 > 1 时另一个 subtask 可能刚提交过，
                    // 本地 table 对象还停在上一个快照，直接读会把它的分区位点覆盖掉。
                    table.refresh();
                    Map<ArchiveOffsets.TopicPartition, Long> merged =
                            new LinkedHashMap<ArchiveOffsets.TopicPartition, Long>(
                                    ArchiveOffsets.fromTable(table, 5));
                    for (Map.Entry<ArchiveOffsets.TopicPartition, Long> entry
                            : pendingOffsets.entrySet()) {
                        Long current = merged.get(entry.getKey());
                        if (current == null || entry.getValue() > current) {
                            merged.put(entry.getKey(), entry.getValue());
                        }
                    }
                    AppendFiles append = table.newAppend();
                    for (DataFile file : files) {
                        append.appendFile(file);
                    }
                    append.set(ArchiveOffsets.SUMMARY_KEY, ArchiveOffsets.encode(merged));
                    append.set(ArchiveOffsets.BATCH_KEY, batchId);
                    append.commit();
                    return;
                } catch (CommitFailedException | IllegalStateException e) {
                    // HadoopCatalog 在文件系统上做乐观锁：并发提交时后到者拿到的不是
                    // CommitFailedException，而是 IllegalStateException("Lock for ... currently
                    // held by ..." / "Unable to acquire lock ...")。两者都是可重试的写冲突，
                    // 只接前者会让作业在第一个 checkpoint 上就失败重启。
                    boolean retryable = e instanceof CommitFailedException
                            || String.valueOf(e.getMessage()).contains("lock");
                    if (!retryable || attempt >= maxAttempts) {
                        if (e instanceof CommitFailedException) {
                            throw (CommitFailedException) e;
                        }
                        throw e;
                    }
                    table.refresh();
                    LOG.warn("Bronze 提交冲突，重试 {}/{}: {}", attempt, maxAttempts, e.getMessage());
                    try {
                        Thread.sleep(50L * attempt);
                    } catch (InterruptedException interrupted) {
                        Thread.currentThread().interrupt();
                        throw new IOException("提交重试被中断", interrupted);
                    }
                }
            }
        }

        private DataFile writePartition(Schema schema,
                                        PartitionSpec spec,
                                        int epochDay,
                                        List<BronzeRow> rows) throws IOException {
            PartitionKey partitionKey = new PartitionKey(spec, schema);
            partitionKey.set(0, epochDay);

            String partitionPath = spec.partitionToPath(partitionKey);
            String path = table.location()
                    + "/data/" + partitionPath + "/"
                    + UUID.randomUUID() + ".parquet";
            OutputFile outputFile = table.io().newOutputFile(path);

            DataWriter<Record> writer = Parquet.writeData(outputFile)
                    .schema(schema)
                    .createWriterFunc(GenericParquetWriter::create)
                    .withSpec(spec)
                    .withPartition(partitionKey)
                    // 默认块 128MB、页 1MB：一次提交里 6 个分区并行写，每个 writer 都按块大小
                    // 申请压缩缓冲，2 个 slot 分 1.6GB 堆时直接 OOM（实测踩到，重启后重放 26%）。
                    // 32MB 块对下游读没有影响（文件仍按 target-file-size 滚动），但内存峰值降 4 倍。
                    .set("write.parquet.block-size", "16777216")
                    .set("write.parquet.page-size-bytes", "1048576")
                    .set("write.parquet.dict-size-bytes", "1048576")
                    .build();
            try {
                for (BronzeRow row : rows) {
                    writer.write(toRecord(schema, row));
                }
            } finally {
                writer.close();
            }
            return writer.toDataFile();
        }

        private static Record toRecord(Schema schema, BronzeRow row) {
            GenericRecord record = GenericRecord.create(schema);
            record.setField("ingest_id", row.ingestId);
            record.setField("event_id", row.eventId);
            record.setField("source_key", row.sourceKey);
            record.setField("source_version", row.sourceVersion);
            record.setField("version_quality", row.versionQuality);
            record.setField("operation", row.operation);
            record.setField("dedupe_key", row.dedupeKey);
            record.setField("payload_hash", row.payloadHash);
            record.setField("is_duplicate", row.isDuplicate);
            record.setField("duplicate_of", row.duplicateOf);
            record.setField("source_system", row.sourceSystem);
            record.setField("source_event_type", row.sourceEventType);
            record.setField("event_time", row.eventTime);
            record.setField("ingest_time", row.ingestTime);
            record.setField("business_date", row.businessDate);
            record.setField("kafka_topic", row.kafkaTopic);
            record.setField("kafka_partition", row.kafkaPartition);
            record.setField("kafka_offset", row.kafkaOffset);
            record.setField("raw_ref", row.rawRef);
            record.setField("schema_version", row.schemaVersion);
            record.setField("payload_cipher",
                    row.payloadCipher == null ? null : ByteBuffer.wrap(row.payloadCipher));
            record.setField("plate_token", row.plateToken);
            record.setField("plate_raw_cipher",
                    row.plateRawCipher == null ? null : ByteBuffer.wrap(row.plateRawCipher));
            record.setField("tombstone", row.tombstone);
            record.setField("archive_source", row.archiveSource);
            record.setField("ingested_at", row.ingestedAt);
            return record;
        }

        long committedRows() {
            return committedRows;
        }

        long committedBatches() {
            return committedBatches;
        }

        /** 测试与运维用：拿当前表句柄，避免测试再建一个 Catalog。 */
        Table table() {
            return table;
        }
    }
}
