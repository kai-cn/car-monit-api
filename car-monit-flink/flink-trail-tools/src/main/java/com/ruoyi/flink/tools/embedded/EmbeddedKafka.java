/*
 * @description 内嵌 Kafka 封装（真实 broker，非 mock）。本机无 Docker 时用它跑通
 *              「生产者 → Kafka → Flink → GaussDB」完整链路；CI 环境同样复用，避免依赖外部中间件。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.tools.embedded;

import org.springframework.kafka.test.EmbeddedKafkaBroker;

/**
 * 内嵌 Kafka 集群（单 broker + ZooKeeper）。
 */
public class EmbeddedKafka implements AutoCloseable {

    private final EmbeddedKafkaBroker broker;

    private EmbeddedKafka(EmbeddedKafkaBroker broker) {
        this.broker = broker;
    }

    public static EmbeddedKafka start(String topic, int partitions) {
        EmbeddedKafkaBroker broker = new EmbeddedKafkaBroker(1, true, partitions, topic);
        broker.afterPropertiesSet();
        return new EmbeddedKafka(broker);
    }

    public String bootstrap() {
        return broker.getBrokersAsString();
    }

    @Override
    public void close() {
        broker.destroy();
    }
}
