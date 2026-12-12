package com.ruoyi.flink.archive;

import java.io.Serializable;
import java.time.LocalDate;
import java.time.LocalDateTime;

/**
 * Bronze 行：与 {@code car-monit-lakehouse/src/lakehouse/schema.py} 的 26 列一一对应。
 *
 * <p><b>为什么字段用 public</b>：Flink POJO 序列化要求 public 类 + public 无参构造 +
 * public 字段（或 getter/setter）。用 public 字段可以让 Flink 走 PojoSerializer 而不是
 * Kryo，5 万条/s 下序列化开销差别很明显。
 *
 * <p><b>列顺序即字段 ID 顺序</b>（1..26），删列不得复用 ID，只能新增。
 *
 * @author A-流
 * @since T-05
 */
public class BronzeRow implements Serializable {

    private static final long serialVersionUID = 1L;

    /** 1. ULID，物理主键，Archive 生成。 */
    public String ingestId;

    /** 2. 来源幂等键。 */
    public String eventId;

    /** 3. 来源主键。 */
    public String sourceKey;

    /** 4. 来源版本/LSN/Outbox ID，可空。 */
    public String sourceVersion;

    /** 5. ORDERED | SOURCE_VERSION_UNKNOWN。 */
    public String versionQuality;

    /** 6. INSERT/UPDATE/DELETE/SNAPSHOT/REPAIR。 */
    public String operation;

    /** 7. event_id|source_version|operation 等三种规则。 */
    public String dedupeKey;

    /** 8. JCS 五字段 SHA-256。 */
    public String payloadHash;

    /** 9. 逻辑重复标记。 */
    public boolean isDuplicate;

    /** 10. 首个 ingest_id。 */
    public String duplicateOf;

    /** 11. 来源系统（注册表值）。 */
    public String sourceSystem;

    /** 12. 来源事件类型（注册表值）。 */
    public String sourceEventType;

    /** 13. 业务时间（UTC）。 */
    public LocalDateTime eventTime;

    /** 14. 平台接收时间（UTC）。 */
    public LocalDateTime ingestTime;

    /** 15. Asia/Shanghai 业务日。 */
    public LocalDate businessDate;

    /** 16. 来源主题。 */
    public String kafkaTopic;

    /** 17. 来源分区。 */
    public int kafkaPartition;

    /** 18. 来源位点。 */
    public long kafkaOffset;

    /** 19. bronze://topic/partition/offset。 */
    public String rawRef;

    /** 20. 信封主版本。 */
    public int schemaVersion;

    /** 21. 加密原始 payload。 */
    public byte[] payloadCipher;

    /** 22. HMAC token，仅湖仓。 */
    public String plateToken;

    /** 23. 明文车牌密文，受限，可空。 */
    public byte[] plateRawCipher;

    /** 24. DELETE 墓碑。 */
    public boolean tombstone;

    /** 25. KAFKA | REPAIR。 */
    public String archiveSource;

    /** 26. 写入时间（UTC）。 */
    public LocalDateTime ingestedAt;

    public BronzeRow() {
        // Flink POJO 需要
    }
}
