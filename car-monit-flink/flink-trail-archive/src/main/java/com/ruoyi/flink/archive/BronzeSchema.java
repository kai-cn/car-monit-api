package com.ruoyi.flink.archive;

import java.util.HashMap;
import java.util.Map;
import org.apache.iceberg.PartitionSpec;
import org.apache.iceberg.Schema;
import org.apache.iceberg.Table;
import org.apache.iceberg.TableProperties;
import org.apache.iceberg.catalog.Catalog;
import org.apache.iceberg.catalog.Namespace;
import org.apache.iceberg.catalog.SupportsNamespaces;
import org.apache.iceberg.catalog.TableIdentifier;
import org.apache.iceberg.types.Types;

/**
 * Bronze 表定义：与 {@code docs/unified-platform/appendix/E-核心DDL.sql} 和
 * {@code car-monit-lakehouse/src/lakehouse/schema.py} 逐列一致。
 *
 * <p><b>字段 ID 已冻结</b>：Iceberg 用 ID 追踪列，删列后 ID 不得复用，只能新增。
 * Java 与 Python 两侧必须用同一套 ID，否则同一个 catalog 里两张表无法互相读取。
 *
 * <p><b>分区</b>：{@code day(event_time)}，字段 ID 1000，名 {@code event_time_day}。
 *
 * @author A-流
 * @since T-05
 */
public final class BronzeSchema {

    /** 表名（namespace.table）。 */
    public static final String NAMESPACE = "bronze";

    /** 表名。 */
    public static final String TABLE = "bronze_raw_event";

    /** 默认目标文件大小：256MB（02 §11）。 */
    public static final long DEFAULT_TARGET_FILE_SIZE = 268435456L;

    /** 分区字段名。 */
    public static final String PARTITION_NAME = "event_time_day";

    /** 26 列，顺序与 DDL 一致。 */
    public static final Schema SCHEMA = new Schema(
            Types.NestedField.required(1, "ingest_id", Types.StringType.get(),
                    "ULID，物理主键，Archive 生成"),
            Types.NestedField.required(2, "event_id", Types.StringType.get(), "来源幂等键"),
            Types.NestedField.required(3, "source_key", Types.StringType.get(), "来源主键"),
            Types.NestedField.optional(4, "source_version", Types.StringType.get(),
                    "来源版本/LSN/Outbox ID，可空"),
            Types.NestedField.required(5, "version_quality", Types.StringType.get(),
                    "ORDERED | SOURCE_VERSION_UNKNOWN"),
            Types.NestedField.required(6, "operation", Types.StringType.get(),
                    "INSERT/UPDATE/DELETE/SNAPSHOT/REPAIR"),
            Types.NestedField.required(7, "dedupe_key", Types.StringType.get(),
                    "event_id|source_version|operation 等三种规则"),
            Types.NestedField.required(8, "payload_hash", Types.StringType.get(),
                    "JCS 五字段 SHA-256"),
            Types.NestedField.required(9, "is_duplicate", Types.BooleanType.get(),
                    "逻辑重复标记"),
            Types.NestedField.optional(10, "duplicate_of", Types.StringType.get(),
                    "首个 ingest_id"),
            Types.NestedField.required(11, "source_system", Types.StringType.get(),
                    "来源系统（注册表值）"),
            Types.NestedField.required(12, "source_event_type", Types.StringType.get(),
                    "来源事件类型（注册表值）"),
            Types.NestedField.required(13, "event_time", Types.TimestampType.withoutZone(),
                    "业务时间（UTC）"),
            Types.NestedField.required(14, "ingest_time", Types.TimestampType.withoutZone(),
                    "平台接收时间（UTC）"),
            Types.NestedField.required(15, "business_date", Types.DateType.get(),
                    "Asia/Shanghai 业务日"),
            Types.NestedField.required(16, "kafka_topic", Types.StringType.get(), "来源主题"),
            Types.NestedField.required(17, "kafka_partition", Types.IntegerType.get(), "来源分区"),
            Types.NestedField.required(18, "kafka_offset", Types.LongType.get(), "来源位点"),
            Types.NestedField.required(19, "raw_ref", Types.StringType.get(),
                    "bronze://topic/partition/offset"),
            Types.NestedField.required(20, "schema_version", Types.IntegerType.get(), "信封主版本"),
            Types.NestedField.optional(21, "payload_cipher", Types.BinaryType.get(),
                    "加密原始 payload"),
            Types.NestedField.optional(22, "plate_token", Types.StringType.get(),
                    "HMAC token，仅湖仓"),
            Types.NestedField.optional(23, "plate_raw_cipher", Types.BinaryType.get(),
                    "明文车牌密文，受限，可空"),
            Types.NestedField.required(24, "tombstone", Types.BooleanType.get(), "DELETE 墓碑"),
            Types.NestedField.required(25, "archive_source", Types.StringType.get(),
                    "KAFKA | REPAIR"),
            Types.NestedField.required(26, "ingested_at", Types.TimestampType.withoutZone(),
                    "写入时间（UTC）")
    );

    /** 分区：day(event_time) → event_time_day。 */
    public static final PartitionSpec SPEC = PartitionSpec.builderFor(SCHEMA)
            .day("event_time", PARTITION_NAME)
            .build();

    private BronzeSchema() {
        // 常量类
    }

    /**
     * 表属性：与 Python 基座一致（format-version=2、zstd、256MB、快照保留 30 天）。
     *
     * @param targetFileSizeBytes 目标文件大小
     * @return 属性表
     */
    public static Map<String, String> properties(long targetFileSizeBytes) {
        Map<String, String> props = new HashMap<String, String>();
        props.put(TableProperties.FORMAT_VERSION, "2");
        props.put(TableProperties.PARQUET_COMPRESSION, "zstd");
        props.put("write.parquet.compression-level", "3");
        props.put(TableProperties.WRITE_TARGET_FILE_SIZE_BYTES,
                String.valueOf(targetFileSizeBytes));
        props.put(TableProperties.WRITE_DISTRIBUTION_MODE, "hash");
        props.put(TableProperties.METADATA_DELETE_AFTER_COMMIT_ENABLED, "true");
        props.put(TableProperties.METADATA_PREVIOUS_VERSIONS_MAX, "20");
        props.put(TableProperties.MAX_SNAPSHOT_AGE_MS,
                String.valueOf(30L * 24 * 3600 * 1000));
        props.put(TableProperties.MIN_SNAPSHOTS_TO_KEEP, "5");
        return props;
    }

    /**
     * 建表（幂等）。
     *
     * @param catalog  catalog
     * @param targetFileSizeBytes 目标文件大小
     * @return 表句柄
     */
    public static Table ensureTable(Catalog catalog, long targetFileSizeBytes) {
        TableIdentifier identifier = TableIdentifier.of(NAMESPACE, TABLE);
        if (catalog instanceof SupportsNamespaces) {
            SupportsNamespaces namespaces = (SupportsNamespaces) catalog;
            Namespace namespace = Namespace.of(NAMESPACE);
            if (!namespaces.namespaceExists(namespace)) {
                try {
                    namespaces.createNamespace(namespace);
                } catch (RuntimeException ignored) {
                    // 另一个 subtask 同时建了同名 namespace：正常并发，忽略后继续 load
                }
            }
        }
        if (catalog.tableExists(identifier)) {
            return catalog.loadTable(identifier);
        }
        try {
            return catalog.createTable(identifier, SCHEMA, SPEC, properties(targetFileSizeBytes));
        } catch (RuntimeException createFailed) {
            // 并行度 > 1 时两个 subtask 会同时"看不到表"然后都去建，
            // 后到者拿到 AlreadyExists / ServiceFailure（REST 层是 500 + 唯一键冲突），
            // 这还可能是 HadoopCatalog 的文件锁（"Unable to acquire lock ... v1.metadata.json"）。
            // 都不是错误——赢家建完后重新 load 即可。锁失败时赢家可能还在写 metadata，
            // 所以要短暂重试，而不是查一次不存在就抛。
            for (int i = 0; i < 20; i++) {
                if (catalog.tableExists(identifier)) {
                    return catalog.loadTable(identifier);
                }
                try {
                    Thread.sleep(150L);
                } catch (InterruptedException interrupted) {
                    Thread.currentThread().interrupt();
                    break;
                }
            }
            throw createFailed;
        }
    }

    /**
     * 表标识。
     *
     * @return {@code bronze.bronze_raw_event}
     */
    public static TableIdentifier identifier() {
        return TableIdentifier.of(NAMESPACE, TABLE);
    }
}
