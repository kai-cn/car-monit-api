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
    private static final String AMQP_QUERY =
            "?amqp.vhost=default&amqp.idleTimeout=8000&amqp.saslMechanisms=PLAIN";

    private static final String AMQP_URL_TEMPLATE =
            "amqps://%s.iot-amqps.%s.myhuaweicloud.com:5671" + AMQP_QUERY;

    /** 默认 AMQP 端口。 */
    private static final String DEFAULT_AMQP_PORT = "5671";

    private final String amqpUrl;
    private final String accessKey;
    private final String accessCode;
    private final String queueName;
    private final String kafkaBootstrap;
    private final String kafkaTopic;
    private final String dlqTopic;
    private final boolean autoAck;
    private final String sinkType;
    private final String sourceType;
    private final MqttOptions mqtt;

    private BridgeConfig(String amqpUrl, String accessKey, String accessCode, String queueName,
                         String kafkaBootstrap, String kafkaTopic, String dlqTopic, boolean autoAck,
                         String sinkType, String sourceType, MqttOptions mqtt) {
        this.amqpUrl = amqpUrl;
        this.accessKey = accessKey;
        this.accessCode = accessCode;
        this.queueName = queueName;
        this.kafkaBootstrap = kafkaBootstrap;
        this.kafkaTopic = kafkaTopic;
        this.dlqTopic = dlqTopic;
        this.autoAck = autoAck;
        this.sinkType = sinkType;
        this.sourceType = sourceType;
        this.mqtt = mqtt;
    }

    /**
     * 通用 MQTT 输入源配置。
     *
     * <p>与 AMQP 的关系是「二选一」：{@code IOTDA_SOURCE=amqp} 走 IoTDA 规则引擎转发，
     * {@code IOTDA_SOURCE=mqtt} 直连自建 broker。下游的映射与落库完全相同。</p>
     */
    public static final class MqttOptions {
        public final String host;
        public final int port;
        public final boolean tls;
        public final String username;
        public final String password;
        public final String topicPrefix;
        public final String clientId;
        public final int qos;

        MqttOptions(String host, int port, boolean tls, String username, String password,
                    String topicPrefix, String clientId, int qos) {
            this.host = host;
            this.port = port;
            this.tls = tls;
            this.username = username;
            this.password = password;
            this.topicPrefix = topicPrefix;
            this.clientId = clientId;
            this.qos = qos;
        }

        /** 连接串，形如 {@code tcp://127.0.0.1:1883}。 */
        public String brokerUri() {
            return (tls ? "ssl://" : "tcp://") + host + ":" + port;
        }

        /**
         * 订阅串。模拟器把事件类型放在 topic 末段，因此用两级通配即可覆盖全部 8 类：
         * {@code traffic/+/GantryCapture} 会被 {@code traffic/+/+} 命中。
         */
        public String subscription() {
            return topicPrefix + "/+/+";
        }

        /** 日志展示用，绝不包含密码。 */
        public String describe() {
            return "uri=" + brokerUri()
                    + " topic=" + topicPrefix + "/+/+"
                    + " clientId=" + clientId
                    + " qos=" + qos
                    + " user=" + (username == null || username.isEmpty() ? "(匿名)" : username);
        }
    }

    /**
     * 从运行环境构建配置。
     *
     * @return 配置实例
     * @throws IllegalStateException 缺少必填项时抛出，附带缺失清单（一次报全，不要让人试错）
     */
    public static BridgeConfig fromEnv() {
        String source = get("iotda.source", "IOTDA_SOURCE", "amqp").toLowerCase();
        if (!"amqp".equals(source) && !"mqtt".equals(source)) {
            throw new IllegalStateException(
                    "IOTDA_SOURCE 只能是 amqp 或 mqtt，当前=" + source + "\n"
                            + "  amqp：IoTDA 规则引擎转发到 AMQP 队列（生产形态）\n"
                            + "  mqtt：直连自建 broker（Mosquitto / EMQX）");
        }

        String uucid = get("iotda.uucid", "IOTDA_UUCID", "");
        String region = get("iotda.region", "IOTDA_REGION", "cn-north-4");
        // 两种给法等价：完整连接串（IOTDA_AMQP_URL）或控制台上的接入地址（IOTDA_AMQP_HOST）。
        // 后者是裸域名，本类负责补 scheme/端口/固定参数——控制台复制出来就是这种形态，
        // 让人手工拼 "amqps://...:5671?amqp.vhost=..." 是最容易拼错的一步。
        String amqpUrl = get("iotda.amqp.url", "IOTDA_AMQP_URL", "");
        if (amqpUrl.isEmpty()) {
            amqpUrl = get("iotda.amqp.host", "IOTDA_AMQP_HOST", "");
        }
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

        MqttOptions mqtt = new MqttOptions(
                get("mqtt.host", "MQTT_HOST", "127.0.0.1"),
                Integer.parseInt(get("mqtt.port", "MQTT_PORT", "1883")),
                Boolean.parseBoolean(get("mqtt.tls", "MQTT_TLS", "false")),
                get("mqtt.username", "MQTT_USERNAME", ""),
                get("mqtt.password", "MQTT_PASSWORD", ""),
                get("mqtt.topic.prefix", "MQTT_TOPIC_PREFIX", "traffic"),
                get("mqtt.client.id", "MQTT_CLIENT_ID", "iotda-bridge"),
                Integer.parseInt(get("mqtt.qos", "MQTT_QOS", "1")));

        // 只有 amqp 模式才校验 AMQP 凭证。mqtt 模式下这些变量本来就该是空的，
        // 若无条件校验，切到 MQTT 反而起不来。
        if ("amqp".equals(source)) {
            List<String> missing = new ArrayList<>();
            if (accessKey.isEmpty()) {
                missing.add("IOTDA_ACCESS_KEY");
            }
            if (accessCode.isEmpty()) {
                missing.add("IOTDA_ACCESS_CODE");
            }
            if (amqpUrl.isEmpty() && uucid.isEmpty()) {
                missing.add("IOTDA_AMQP_HOST（或 IOTDA_AMQP_URL / IOTDA_UUCID）");
            }
            if (!missing.isEmpty()) {
                throw new IllegalStateException(
                        "缺少必填配置: " + String.join(", ", missing) + "\n"
                                + "  接入凭证：控制台「实例详情 → 预置接入凭证」生成 accessKey / accessCode\n"
                                + "  接入地址：控制台「实例详情 → 应用接入 → AMQPS (5671)」那一行的地址，\n"
                                + "            整行复制给 IOTDA_AMQP_HOST 即可（不用手工拼 amqps:// 和端口）\n"
                                + "  示例:\n"
                                + "    export IOTDA_AMQP_HOST=<控制台上的 AMQPS 接入地址>\n"
                                + "    export IOTDA_ACCESS_KEY=<accessKey>\n"
                                + "    export IOTDA_ACCESS_CODE=<accessCode>\n"
                                + "  若要走自建 broker：export IOTDA_SOURCE=mqtt");
            }
        }

        if (amqpUrl.isEmpty()) {
            amqpUrl = String.format(AMQP_URL_TEMPLATE, uucid, region);
        } else {
            amqpUrl = normalizeAmqpUrl(amqpUrl);
        }

        return new BridgeConfig(amqpUrl, accessKey, accessCode, queue, bootstrap, topic, dlq,
                autoAck, sink, source, mqtt);
    }

    /**
     * 把控制台复制出来的接入地址补成完整连接串。
     *
     * <p>控制台给的是裸域名（如 {@code xxxx.st1.iotda-app.cn-north-4.myhuaweicloud.com}），
     * 而 AMQP 需要 {@code amqps://host:5671?amqp.vhost=...} 这种形态。手工拼写是最容易
     * 出错的一步，所以这里全部代劳：缺 scheme 补 {@code amqps://}，缺端口补 5671，
     * 缺参数补三个固定项。</p>
     *
     * <p>已经带 {@code ?} 的串视为用户自己拼好的完整连接串，原样使用，不做任何改写。</p>
     */
    static String normalizeAmqpUrl(String raw) {
        String v = raw.trim();
        if (v.isEmpty()) {
            return v;
        }
        if (v.contains("?")) {
            return v;
        }
        if (!v.contains("://")) {
            v = "amqps://" + v;
        }
        int schemeEnd = v.indexOf("://") + 3;
        String scheme = v.substring(0, schemeEnd);
        String authority = v.substring(schemeEnd);

        // 去掉可能的尾部斜杠，qpid 不需要 path
        while (authority.endsWith("/")) {
            authority = authority.substring(0, authority.length() - 1);
        }
        // 只判断 authority 部分有没有端口，避免把 scheme 里的冒号算进来
        if (authority.indexOf(':') < 0) {
            authority = authority + ":" + DEFAULT_AMQP_PORT;
        }
        return scheme + authority + AMQP_QUERY;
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

    /** 输入源类型：{@code amqp}（IoTDA 转发）或 {@code mqtt}（自建 broker 直连）。 */
    public String sourceType() {
        return sourceType;
    }

    /** MQTT 输入源配置；{@code amqp} 模式下这些值不生效，但仍可读取。 */
    public MqttOptions mqtt() {
        return mqtt;
    }

    /** 打印配置摘要，凭据一律脱敏。 */
    public String describe() {
        if ("mqtt".equals(sourceType)) {
            return "source=mqtt, " + mqtt.describe()
                    + ", sink=" + sinkType
                    + ", kafka=" + kafkaBootstrap
                    + ", topic=" + kafkaTopic
                    + ", dlq=" + dlqTopic;
        }
        return "source=amqp, amqpUrl=" + amqpUrl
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
