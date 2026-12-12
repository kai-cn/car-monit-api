package com.ruoyi.flink.archive;

import static org.assertj.core.api.Assertions.assertThat;

import java.nio.file.Path;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.util.HashMap;
import java.util.Map;
import org.apache.iceberg.FileScanTask;
import org.apache.iceberg.Snapshot;
import org.apache.iceberg.Table;
import org.apache.iceberg.io.CloseableIterable;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Sink 语义：append-only 行数、快照位点、多分区文件、重复行照写。 */
class ArchiveSinkTest {

    @TempDir
    Path tmp;

    private ArchiveConfig config() {
        Map<String, String> map = new HashMap<String, String>();
        map.put("catalog.type", "in-memory");
        map.put("catalog.warehouse", tmp.toString());
        map.put("crypto.payload.mode", "none");
        map.put("write.target-file-size-bytes", "1048576");
        return ArchiveConfig.from(map);
    }

    private static BronzeRow row(String eventId, int partition, long offset,
                                 LocalDateTime eventTime) {
        BronzeRow row = new BronzeRow();
        row.ingestId = "01J" + String.format("%023d", offset);
        row.eventId = eventId;
        row.sourceKey = eventId;
        row.sourceVersion = null;
        row.versionQuality = "SOURCE_VERSION_UNKNOWN";
        row.operation = "INSERT";
        row.dedupeKey = eventId + "|offset:traffic.raw.v1:" + partition + ":" + offset;
        row.payloadHash = "sha256:" + "0".repeat(64);
        row.isDuplicate = false;
        row.duplicateOf = null;
        row.sourceSystem = "HUAWEI_IOTDA";
        row.sourceEventType = "GantryCapture";
        row.eventTime = eventTime;
        row.ingestTime = eventTime.plusSeconds(1);
        row.businessDate = eventTime.toLocalDate();
        row.kafkaTopic = "traffic.raw.v1";
        row.kafkaPartition = partition;
        row.kafkaOffset = offset;
        row.rawRef = "bronze://traffic.raw.v1/" + partition + "/" + offset;
        row.schemaVersion = 1;
        row.payloadCipher = null;
        row.plateToken = null;
        row.plateRawCipher = null;
        row.tombstone = false;
        row.archiveSource = ArchiveModule.SOURCE_KAFKA;
        row.ingestedAt = LocalDateTime.of(2026, 12, 11, 4, 0);
        return row;
    }

    private static long rowCount(Table table) throws Exception {
        long rows = 0;
        try (CloseableIterable<FileScanTask> tasks = table.newScan().planFiles()) {
            for (FileScanTask task : tasks) {
                rows += task.file().recordCount();
            }
        }
        return rows;
    }

    @Test
    void writesRowsAndSnapshotOffsets() throws Exception {
        ArchiveSink.ArchiveWriter writer = new ArchiveSink.ArchiveWriter(config());
        LocalDateTime time = LocalDateTime.of(2026, 12, 11, 2, 20, 30);
        writer.write(row("E1", 0, 0, time), null);
        writer.write(row("E2", 0, 1, time), null);
        writer.write(row("E3", 0, 2, time), null);
        writer.flush(true);

        Table table = writer.table();
        assertThat(rowCount(table)).isEqualTo(3);

        Snapshot snapshot = table.currentSnapshot();
        assertThat(snapshot.summary()).containsKey(ArchiveOffsets.SUMMARY_KEY);
        assertThat(snapshot.summary().get(ArchiveOffsets.SUMMARY_KEY))
                .isEqualTo("{\"traffic.raw.v1\":{\"0\":3}}");
        assertThat(snapshot.summary()).containsKey(ArchiveOffsets.BATCH_KEY);

        Map<ArchiveOffsets.TopicPartition, Long> restored =
                ArchiveOffsets.fromTable(table, 10);
        assertThat(restored.get(new ArchiveOffsets.TopicPartition("traffic.raw.v1", 0)))
                .isEqualTo(3L);
    }

    @Test
    void sameDayDifferentKafkaPartitionsShareOneFile() throws Exception {
        ArchiveSink.ArchiveWriter writer = new ArchiveSink.ArchiveWriter(config());
        LocalDateTime time = LocalDateTime.of(2026, 12, 11, 2, 20, 30);
        writer.write(row("E1", 0, 0, time), null);
        writer.write(row("E2", 1, 0, time), null);
        writer.flush(true);

        Table table = writer.table();
        assertThat(rowCount(table)).isEqualTo(2);

        int files = 0;
        try (CloseableIterable<FileScanTask> tasks = table.newScan().planFiles()) {
            for (FileScanTask ignored : tasks) {
                files++;
            }
        }
        // Iceberg 按 event_time_day 分区，Kafka 分区不参与，同一天应合并成一个文件
        assertThat(files).isEqualTo(1);
        assertThat(ArchiveOffsets.fromTable(table, 10))
                .containsEntry(new ArchiveOffsets.TopicPartition("traffic.raw.v1", 0), 1L)
                .containsEntry(new ArchiveOffsets.TopicPartition("traffic.raw.v1", 1), 1L);
    }

    @Test
    void differentDaysProduceDifferentPartitions() throws Exception {
        ArchiveSink.ArchiveWriter writer = new ArchiveSink.ArchiveWriter(config());
        writer.write(row("E1", 0, 0, LocalDateTime.of(2026, 12, 11, 2, 0)), null);
        writer.write(row("E2", 0, 1, LocalDateTime.of(2026, 12, 12, 2, 0)), null);
        writer.flush(true);

        int files = 0;
        try (CloseableIterable<FileScanTask> tasks = writer.table().newScan().planFiles()) {
            for (FileScanTask ignored : tasks) {
                files++;
            }
        }
        assertThat(files).isEqualTo(2);
        assertThat(rowCount(writer.table())).isEqualTo(2);
    }

    @Test
    void duplicateDeliveryStillAppendsRow() throws Exception {
        ArchiveSink.ArchiveWriter writer = new ArchiveSink.ArchiveWriter(config());
        LocalDateTime time = LocalDateTime.of(2026, 12, 11, 2, 20, 30);

        BronzeRow first = row("E1", 0, 0, time);
        BronzeRow replay = row("E1", 0, 1, time);
        replay.isDuplicate = true;
        replay.duplicateOf = first.ingestId;

        writer.write(first, null);
        writer.write(replay, null);
        writer.flush(true);

        // append-only：投递两次就两行，不是一行
        assertThat(rowCount(writer.table())).isEqualTo(2);
    }

    @Test
    void eachFlushCreatesOneSnapshot() throws Exception {
        ArchiveSink.ArchiveWriter writer = new ArchiveSink.ArchiveWriter(config());
        LocalDateTime time = LocalDateTime.of(2026, 12, 11, 2, 20, 30);
        writer.write(row("E1", 0, 0, time), null);
        writer.flush(true);
        writer.write(row("E2", 0, 1, time), null);
        writer.flush(true);

        int snapshots = 0;
        for (Snapshot ignored : writer.table().snapshots()) {
            snapshots++;
        }
        assertThat(snapshots).isEqualTo(2);
        assertThat(writer.committedBatches()).isEqualTo(2);
        assertThat(writer.committedRows()).isEqualTo(2);
    }
}
