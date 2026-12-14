/*
 * @description 桥接服务主入口。串联「AMQP 拉取 → 契约映射 → Kafka 写入」，并处理
 *              毒消息隔离、优雅停机与运行指标输出。
 * @author workbuddy
 * @date 2026-12-14
 * @usage
 *   java -jar flink-trail-iotda-bridge.jar
 *   或带参数：
 *   java -Diotda.uucid=xxx -Diotda.access.key=xxx -Diotda.access.code=xxx \
 *        -Dkafka.bootstrap=localhost:9092 -jar flink-trail-iotda-bridge.jar
 */
package com.ruoyi.flink.iotda;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.time.Instant;
import java.util.Map;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;

/**
 * 桥接服务主入口。
 *
 * <p>线程模型：主线程阻塞在 AMQP 消费循环上；另起一个守护线程周期性打印指标。
 * 不做线程池异步处理——AMQP 拉取本身就是串行的，异步只会让「ack 时机」变模糊，
 * 违背「写成功才 ack」的设计。</p>
 */
public final class BridgeApp {

    private static final Logger LOG = LoggerFactory.getLogger(BridgeApp.class);

    private BridgeApp() {
    }

    public static void main(String[] args) {
        BridgeConfig config;
        try {
            config = BridgeConfig.fromEnv();
        } catch (IllegalStateException e) {
            // 配置缺失属于部署错误，直接退出，不要带着半残配置跑
            LOG.error("配置不完整，启动中止:\n{}", e.getMessage());
            System.exit(2);
            return;
        }

        LOG.info("IoTDA 桥接启动: {}", config.describe());

        EnvelopeSink sink = createSink(config);
        // 来源标识按输入源区分：MQTT 直连的数据不能标成 HUAWEI_IOTDA，
        // 否则下游无法区分「平台转发」与「设备直连」，溯源与对账都会失真。
        EnvelopeMapper mapper = new EnvelopeMapper(
                "mqtt".equals(config.sourceType()) ? "MQTT_BROKER" : "HUAWEI_IOTDA");
        AtomicLong received = new AtomicLong();
        AtomicLong mapped = new AtomicLong();
        AtomicLong deadLettered = new AtomicLong();

        MessageSource consumer = createSource(config, (topic, body) -> {
            received.incrementAndGet();
            // topic 用于 MQTT 直连时的事件类型兜底识别；AMQP 场景下传 null，类型在 body 里
            IotdaMessage msg = IotdaMessage.parse(topic, body);
            if (msg == null) {
                // 解析失败 = 毒消息，进 DLQ 后确认掉，否则会无限重投堵住队列
                sink.deadLetter(body, "PARSE_FAILED", "JSON 非法或缺少 notify_data.body");
                deadLettered.incrementAndGet();
                return true;
            }
            Map<String, Object> envelope;
            try {
                envelope = mapper.map(msg, Instant.now());
            } catch (EnvelopeMapper.MappingException e) {
                // 映射失败同样进 DLQ 并确认：这类消息重投多少次都不会成功
                sink.deadLetter(body, e.reasonCode(), e.getMessage());
                deadLettered.incrementAndGet();
                return true;
            }
            mapped.incrementAndGet();
            // 只有 Kafka 确认写入才返回 true（进而 ack）；写失败则让平台重投
            return sink.send(envelope);
        });

        // 指标输出：每 30 秒一行，便于在长跑时判断「是没数据还是卡住了」
        ScheduledExecutorService reporter = Executors.newSingleThreadScheduledExecutor(r -> {
            Thread t = new Thread(r, "bridge-metrics");
            t.setDaemon(true);
            return t;
        });
        reporter.scheduleAtFixedRate(() -> {
            try {
                LOG.info("运行指标: received={} mapped={} sent={} sendFailed={} dlq={}",
                        received.get(), mapped.get(), sink.sentCount(),
                        sink.failedCount(), deadLettered.get());
            } catch (RuntimeException e) {
                LOG.warn("指标输出异常: {}", e.toString());
            }
        }, 30, 30, TimeUnit.SECONDS);

        Runtime.getRuntime().addShutdownHook(new Thread(() -> {
            LOG.info("收到停机信号，正在关闭...");
            consumer.stop();
            reporter.shutdownNow();
            sink.flush();
            sink.close();
            LOG.info("已关闭。最终指标: received={} mapped={} sent={} sendFailed={} dlq={}",
                    received.get(), mapped.get(), sink.sentCount(),
                    sink.failedCount(), deadLettered.get());
        }, "bridge-shutdown"));

        try {
            consumer.run();
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            LOG.info("消费线程被中断，退出");
        } finally {
            reporter.shutdownNow();
            sink.close();
        }
    }

    /**
     * 按配置选择落地端。
     *
     * <p>注意 {@link KafkaSink} 的构造函数会立刻建立 Kafka 连接，因此必须在构造前分支——
     * 否则 stdout 模式在没有 Kafka 的机器上会直接抛异常，失去「排障用」的意义。</p>
     */
    private static EnvelopeSink createSink(BridgeConfig config) {
        if ("stdout".equals(config.sinkType())) {
            LOG.info("落地端=stdout：信封按行打印到标准输出，DLQ 走标准错误，不写 Kafka");
            return new StdoutSink();
        }
        LOG.info("落地端=kafka：{} topic={} dlq={}",
                config.kafkaBootstrap(), config.kafkaTopic(), config.dlqTopic());
        return new KafkaSink(config.kafkaBootstrap(), config.kafkaTopic(), config.dlqTopic());
    }

    /**
     * 按配置选择输入源。
     *
     * <p>两条路径的差别只在「消息从哪来」：AMQP 走 IoTDA 规则引擎转发，MQTT 直连自建
     * broker。之后的契约映射与落库完全相同，因此验证的是同一条数据链路。</p>
     */
    private static MessageSource createSource(BridgeConfig config, MessageSource.Handler handler) {
        if ("mqtt".equals(config.sourceType())) {
            LOG.info("输入源=mqtt：{}", config.mqtt().describe());
            return new MqttConsumer(config, handler);
        }
        LOG.info("输入源=amqp：queue={}", config.queueName());
        return new AmqpConsumer(config, handler);
    }
}
