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
            String offsetsJson = ArchiveOffsets.encode(pendingOffsets);
            AppendFiles append = table.newAppend();
            for (DataFile file : files) {
                append.appendFile(file);
            }
            append.set(ArchiveOffsets.SUMMARY_KEY, offsetsJson);
            append.set(ArchiveOffsets.BATCH_KEY, batchId);
            append.commit();

            committedRows += buffer.size();
            committedBatches += 1;
            LOG.info("提交 Bronze 快照：rows={} files={} batch={} offsets={}",
                    buffer.size(), files.size(), batchId, offsetsJson);

            buffer.clear();
            pendingOffsets.clear();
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
