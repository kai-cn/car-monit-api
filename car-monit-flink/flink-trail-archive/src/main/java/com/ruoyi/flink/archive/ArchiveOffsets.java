package com.ruoyi.flink.archive;

import com.ruoyi.contract.json.JsonParser;
import com.ruoyi.contract.json.JsonValue;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.TreeMap;
import org.apache.iceberg.Snapshot;
import org.apache.iceberg.Table;

/**
 * 位点编解码：存在 Iceberg 快照的 {@code snapshot_properties} 里。
 *
 * <p><b>为什么不信 consumer group offset</b>：Kafka 的 {@code __consumer_offsets}
 * 只能证明"消费到哪"，不能证明"这批数据进了湖"。先提交位点再写湖会丢数，
 * 先写湖再提交位点会重放——重放可以靠 {@code is_duplicate} 吸收，丢数不行。
 *
 * <p><b>格式与 Python 基座一致</b>：{@code {"topic":{"0":123}}}，
 * 存的是 <b>next offset</b>（下一条要读的位置），不是最后一条的 offset。
 *
 * @author A-流
 * @since T-05
 */
public final class ArchiveOffsets {

    /** 快照属性键，与 {@code lakehouse/offsets.py} 的 {@code SUMMARY_KEY} 一致。 */
    public static final String SUMMARY_KEY = "lakehouse.kafka.offsets";

    /** 批次 ID 属性键。 */
    public static final String BATCH_KEY = "lakehouse.batch_id";

    private ArchiveOffsets() {
        // 工具类
    }

    /**
     * 编码：键排序，便于两侧逐字节比对。
     *
     * @param offsets {@code (topic, partition) -> nextOffset}
     * @return JSON
     */
    public static String encode(Map<TopicPartition, Long> offsets) {
        Map<String, TreeMap<Integer, Long>> grouped =
                new TreeMap<String, TreeMap<Integer, Long>>();
        for (Map.Entry<TopicPartition, Long> entry : offsets.entrySet()) {
            TopicPartition tp = entry.getKey();
            TreeMap<Integer, Long> partitions = grouped.get(tp.topic);
            if (partitions == null) {
                partitions = new TreeMap<Integer, Long>();
                grouped.put(tp.topic, partitions);
            }
            partitions.put(tp.partition, entry.getValue());
        }
        StringBuilder sb = new StringBuilder("{");
        boolean firstTopic = true;
        for (Map.Entry<String, TreeMap<Integer, Long>> topic : grouped.entrySet()) {
            if (!firstTopic) {
                sb.append(',');
            }
            firstTopic = false;
            sb.append('"').append(escape(topic.getKey())).append("\":{");
            boolean firstPartition = true;
            for (Map.Entry<Integer, Long> partition : topic.getValue().entrySet()) {
                if (!firstPartition) {
                    sb.append(',');
                }
                firstPartition = false;
                sb.append('"').append(partition.getKey()).append("\":")
                        .append(partition.getValue());
            }
            sb.append('}');
        }
        return sb.append('}').toString();
    }

    /**
     * 解码。
     *
     * @param text JSON，可为 null
     * @return 位点表（空表示无位点）
     */
    public static Map<TopicPartition, Long> decode(String text) {
        Map<TopicPartition, Long> result = new LinkedHashMap<TopicPartition, Long>();
        if (text == null || text.trim().isEmpty()) {
            return result;
        }
        JsonValue root = JsonParser.parse(text);
        if (!root.isObject()) {
            return result;
        }
        for (Map.Entry<String, JsonValue> topic : root.asObject().entrySet()) {
            JsonValue partitions = topic.getValue();
            if (partitions == null || !partitions.isObject()) {
                continue;
            }
            for (Map.Entry<String, JsonValue> partition : partitions.asObject().entrySet()) {
                JsonValue value = partition.getValue();
                if (value == null || !value.isNumber()) {
                    continue;
                }
                try {
                    result.put(new TopicPartition(topic.getKey(),
                                    Integer.parseInt(partition.getKey())),
                            (long) value.asDouble());
                } catch (NumberFormatException ignored) {
                    // 跳过坏分区号
                }
            }
        }
        return result;
    }

    /**
     * 从最近的快照往回找第一个带位点的快照。
     *
     * <p>不是所有快照都带位点：维护作业（compaction/expire）产生的快照没有。
     *
     * @param table Iceberg 表
     * @param maxSnapshots 最多回溯多少个快照
     * @return 位点；找不到返回空表
     */
    public static Map<TopicPartition, Long> fromTable(Table table, int maxSnapshots) {
        if (table == null) {
            return new LinkedHashMap<TopicPartition, Long>();
        }
        Iterable<Snapshot> snapshots = table.snapshots();
        java.util.List<Snapshot> list = new java.util.ArrayList<Snapshot>();
        for (Snapshot snapshot : snapshots) {
            list.add(snapshot);
        }
        int from = Math.max(0, list.size() - maxSnapshots);
        for (int i = list.size() - 1; i >= from; i--) {
            Snapshot snapshot = list.get(i);
            Map<String, String> summary = snapshot.summary();
            if (summary == null) {
                continue;
            }
            String text = summary.get(SUMMARY_KEY);
            Map<TopicPartition, Long> offsets = decode(text);
            if (!offsets.isEmpty()) {
                return offsets;
            }
        }
        return new LinkedHashMap<TopicPartition, Long>();
    }

    private static String escape(String text) {
        return text.replace("\\", "\\\\").replace("\"", "\\\"");
    }

    /** {@code (topic, partition)} 值对象。 */
    public static final class TopicPartition implements Comparable<TopicPartition> {

        private final String topic;

        private final int partition;

        /**
         * @param topic     主题
         * @param partition 分区
         */
        public TopicPartition(String topic, int partition) {
            this.topic = topic;
            this.partition = partition;
        }

        public String topic() {
            return topic;
        }

        public int partition() {
            return partition;
        }

        @Override
        public boolean equals(Object other) {
            if (this == other) {
                return true;
            }
            if (!(other instanceof TopicPartition)) {
                return false;
            }
            TopicPartition that = (TopicPartition) other;
            return partition == that.partition && topic.equals(that.topic);
        }

        @Override
        public int hashCode() {
            return 31 * topic.hashCode() + partition;
        }

        @Override
        public int compareTo(TopicPartition other) {
            int byTopic = topic.compareTo(other.topic);
            return byTopic != 0 ? byTopic : Integer.compare(partition, other.partition);
        }

        @Override
        public String toString() {
            return topic + "-" + partition;
        }
    }
}
