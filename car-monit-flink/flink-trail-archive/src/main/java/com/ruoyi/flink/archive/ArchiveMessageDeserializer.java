package com.ruoyi.flink.archive;

import java.nio.charset.StandardCharsets;
import org.apache.flink.api.common.typeinfo.TypeInformation;
import org.apache.flink.connector.kafka.source.reader.deserializer.KafkaRecordDeserializationSchema;
import org.apache.flink.util.Collector;
import org.apache.kafka.clients.consumer.ConsumerRecord;

/**
 * Kafka 反序列化：保留 topic/partition/offset，不只取 value。
 *
 * @author A-流
 * @since T-05
 */
public class ArchiveMessageDeserializer
        implements KafkaRecordDeserializationSchema<ArchiveMessage> {

    private static final long serialVersionUID = 1L;

    @Override
    public void deserialize(ConsumerRecord<byte[], byte[]> record,
                            Collector<ArchiveMessage> out) {
        if (record == null || record.value() == null) {
            return;
        }
        out.collect(new ArchiveMessage(
                new String(record.value(), StandardCharsets.UTF_8),
                record.topic(),
                record.partition(),
                record.offset()));
    }

    @Override
    public TypeInformation<ArchiveMessage> getProducedType() {
        return TypeInformation.of(ArchiveMessage.class);
    }
}
