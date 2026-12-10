/*
 * @description 内嵌 Kafka 封装（真实 broker，非 mock）。本机无 Docker 时用它跑通
 *              「生产者 → Kafka → Flink → GaussDB」完整链路；CI 环境同样复用，避免依赖外部中间件。
 *
 *              Kafka 4.x 砍掉了 ZooKeeper 模式与 ControlledShutdownRequest$Builder，
 *              旧的 EmbeddedKafkaBroker(ZK) 起的 3.2.3 broker 在 kafka-clients 4.2 下
 *              会 NoClassDefFoundError（EV-10）。改用 KRaft 版 EmbeddedKafkaKraftBroker：
 *              无 ZK、与 Kafka 4.x 协议一致，且内置 broker 与父 pom 的 kafka-clients 4.2 对齐。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02 / 2026-12-10 迁 KRaft
 */
package com.ruoyi.flink.tools.embedded;

import org.springframework.kafka.test.EmbeddedKafkaBroker;
import org.springframework.kafka.test.EmbeddedKafkaKraftBroker;

/**
 * 内嵌 Kafka 集群（单 broker + KRaft controller）。
 */
public class EmbeddedKafka implements AutoCloseable {

    private final EmbeddedKafkaBroker broker;

    private EmbeddedKafka(EmbeddedKafkaBroker broker) {
        this.broker = broker;
    }

    public static EmbeddedKafka start(String topic, int partitions) {
        // KRaft 构造：(brokerCount, partitionsPerTopic, topics...)
        EmbeddedKafkaBroker broker = new EmbeddedKafkaKraftBroker(1, partitions, topic);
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
