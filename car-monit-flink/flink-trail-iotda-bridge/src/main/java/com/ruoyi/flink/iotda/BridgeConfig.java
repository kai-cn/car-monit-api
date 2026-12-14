/*
 * @description 桥接服务配置。所有参数从环境变量或 -D 系统属性读取，不落配置文件——
 *              因为其中含 AMQP 接入凭证，凭据不进仓库是硬约定。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.iotda;

import java.util.ArrayList;
import java.util.List;

/**
 * 桥接服务配置。
 *
 * <p>取值优先级：系统属性（-Dkey=value） &gt; 环境变量 &gt; 默认值。
 * 默认值只给非敏感项（区域、topic 名），凭据类一律无默认值，缺失直接 fail-fast。</p>
 *
 * <p>AMQP 接入点不是「实例 ID」，而是 <b>UUCID</b>（Unique User Connect ID），
 * 在 IoTDA 控制台总览页获取。两者长得很像但不同，用错会一直认证失败。</p>
 */
public final class BridgeConfig {

    /** AMQP 连接串的固定参数。vhost 只支持 default，SASL 只支持 PLAIN。 */
    private static final String AMQP_URL_TEMPLATE =
            "amqps://%s.iot-amqps.%s.myhuaweicloud.com:5671"
                    + "?amqp.vhost=default&amqp.idleTimeout=8000&amqp.saslMechanisms=PLAIN";

    private final String amqpUrl;
    private final String accessKey;
    private final String accessCode;
    private final String queueName;
    private final String kafkaBootstrap;
    private final String kafkaTopic;
    private final String dlqTopic;
    private final boolean autoAck;
    private final String sinkType;

    private BridgeConfig(String amqpUrl, String accessKey, String accessCode, String queueName,
                         String kafkaBootstrap, String kafkaTopic, String dlqTopic, boolean autoAck,
                         String sinkType) {
        this.amqpUrl = amqpUrl;
        this.accessKey = accessKey;
        this.accessCode = accessCode;
        this.queueName = queueName;
        this.kafkaBootstrap = kafkaBootstrap;
        this.kafkaTopic = kafkaTopic;
        this.dlqTopic = dlqTopic;
        this.autoAck = autoAck;
        this.sinkType = sinkType;
    }

    /**
     * 从运行环境构建配置。
     *
     * @return 配置实例
     * @throws IllegalStateException 缺少必填项时抛出，附带缺失清单（一次报全，不要让人试错）
     */
    public static BridgeConfig fromEnv() {
        String uucid = get("iotda.uucid", "IOTDA_UUCID", "");
        String region = get("iotda.region", "IOTDA_REGION", "cn-north-4");
        String amqpUrl = get("iotda.amqp.url", "IOTDA_AMQP_URL", "");
        String accessKey = get("iotda.access.key", "IOTDA_ACCESS_KEY", "");
        String accessCode = get("iotda.access.code", "IOTDA_ACCESS_CODE", "");
        String queue = get("iotda.queue", "IOTDA_QUEUE", "amqp-mqtt-raw-data");
        String bootstrap = get("kafka.bootstrap", "KAFKA_BOOTSTRAP", "localhost:9092");
        String topic = get("kafka.topic", "KAFKA_TOPIC", "traffic.raw.v1");
        String dlq = get("kafka.dlq.topic", "KAFKA_DLQ_TOPIC", "traffic-invalid-dlq");
        boolean autoAck = Boolean.parseBoolean(get("amqp.auto.ack", "AMQP_AUTO_ACK", "false"));
        String sink = get("iotda.sink", "IOTDA_SINK", "kafka").toLowerCase();

        if (!"kafka".equals(sink) && !"stdout".equals(sink)) {
            throw new IllegalStateException(
                    "IOTDA_SINK 只能是 kafka 或 stdout，当前=" + sink + "\n"
                            + "  kafka  ：写 traffic.raw.v1（生产形态）\n"
                            + "  stdout ：把信封按行打印到标准输出（无 Kafka 时排障用）");
        }

        List<String> missing = new ArrayList<>();
        if (accessKey.isEmpty()) {
            missing.add("IOTDA_ACCESS_KEY");
        }
        if (accessCode.isEmpty()) {
            missing.add("IOTDA_ACCESS_CODE");
        }
        if (amqpUrl.isEmpty() && uucid.isEmpty()) {
            missing.add("IOTDA_UUCID（或直接给 IOTDA_AMQP_URL）");
        }
        if (!missing.isEmpty()) {
            throw new IllegalStateException(
                    "缺少必填配置: " + String.join(", ", missing) + "\n"
                            + "  接入凭证在 IoTDA 控制台「实例详情 → 预置接入凭证」生成\n"
                            + "  UUCID 在「控制台总览页」获取\n"
                            + "  示例:\n"
                            + "    export IOTDA_UUCID=<uucid>\n"
                            + "    export IOTDA_ACCESS_KEY=<accessKey>\n"
                            + "    export IOTDA_ACCESS_CODE=<accessCode>");
        }

        if (amqpUrl.isEmpty()) {
            amqpUrl = String.format(AMQP_URL_TEMPLATE, uucid, region);
        }

        return new BridgeConfig(amqpUrl, accessKey, accessCode, queue, bootstrap, topic, dlq, autoAck, sink);
    }

    /** 按「系统属性 &gt; 环境变量 &gt; 默认值」取值，空串视为未设置。 */
    private static String get(String propKey, String envKey, String defaultValue) {
        String v = System.getProperty(propKey);
        if (v == null || v.trim().isEmpty()) {
            v = System.getenv(envKey);
        }
        if (v == null || v.trim().isEmpty()) {
            return defaultValue;
        }
        return v.trim();
    }

    /**
     * 构造 AMQP 用户名。
     *
     * <p>格式固定为 {@code accessKey={ak}|timestamp={毫秒时间戳}}，注意末尾不强制竖线
     * （官方示例是 {@code accessKey=xxx|timestamp=123}，文档正文写作 {@code ...|}，
     * 两种写法服务端都接受，这里按示例代码取不带尾竖线的写法）。</p>
     *
     * <p>时间戳与服务器相差超过 5 分钟会被拒，所以每次建连都要重新生成，不能缓存。</p>
     *
     * @param nowMillis 当前毫秒时间戳
     * @return 用户名
     */
    public String buildUsername(long nowMillis) {
        return "accessKey=" + accessKey + "|timestamp=" + nowMillis;
    }

    public String amqpUrl() {
        return amqpUrl;
    }

    public String accessCode() {
        return accessCode;
    }

    public String queueName() {
        return queueName;
    }

    public String kafkaBootstrap() {
        return kafkaBootstrap;
    }

    public String kafkaTopic() {
        return kafkaTopic;
    }

    public String dlqTopic() {
        return dlqTopic;
    }

    /** true 表示 SDK 自动 ack；false 表示处理完再手动 ack（更安全，默认）。 */
    public boolean autoAck() {
        return autoAck;
    }

    /** 落地端类型：{@code kafka} 或 {@code stdout}。 */
    public String sinkType() {
        return sinkType;
    }

    /** 打印配置摘要，凭据一律脱敏。 */
    public String describe() {
        return "amqpUrl=" + amqpUrl
                + ", queue=" + queueName
                + ", accessKey=" + mask(accessKey)
                + ", accessCode=" + mask(accessCode)
                + ", sink=" + sinkType
                + ", kafka=" + kafkaBootstrap
                + ", topic=" + kafkaTopic
                + ", dlq=" + dlqTopic
                + ", autoAck=" + autoAck;
    }

    private static String mask(String v) {
        if (v == null || v.isEmpty()) {
            return "<empty>";
        }
        if (v.length() <= 4) {
            return "****";
        }
        return v.substring(0, 2) + "****" + v.substring(v.length() - 2);
    }
}
