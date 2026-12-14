/*
 * @description 模拟器的 IoTDA 上报端。把 SimEvent 转成 IoTDA「消息上报」报文，经 MQTTS 发到
 *              真实云端，再由 IoTDA 规则引擎转发到 AMQP——这条链路和真实设备走的是同一条。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.simulator.iotda;

import com.ruoyi.flink.common.util.Json;
import com.ruoyi.flink.simulator.gen.SimEvent;
import org.eclipse.paho.client.mqttv3.IMqttDeliveryToken;
import org.eclipse.paho.client.mqttv3.MqttCallback;
import org.eclipse.paho.client.mqttv3.MqttClient;
import org.eclipse.paho.client.mqttv3.MqttConnectOptions;
import org.eclipse.paho.client.mqttv3.MqttException;
import org.eclipse.paho.client.mqttv3.MqttMessage;
import org.eclipse.paho.client.mqttv3.persist.MemoryPersistence;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;
import javax.net.ssl.SSLContext;
import javax.net.ssl.SSLSocketFactory;
import javax.net.ssl.TrustManager;
import javax.net.ssl.X509TrustManager;
import java.nio.charset.StandardCharsets;
import java.security.cert.X509Certificate;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.concurrent.atomic.AtomicLong;

/**
 * IoTDA MQTT 上报端。
 *
 * <h3>凭据推导（这是整条链路最容易错的一步）</h3>
 * <pre>
 * timestamp = 当前 UTC 时间，格式 yyyyMMddHH（精确到小时）
 * clientId  = {deviceId}_0_0_{timestamp}
 * username  = {deviceId}
 * password  = hex( HMAC-SHA256( key = timestamp, msg = deviceSecret ) )
 * </pre>
 * <p><b>注意 HMAC 的参数顺序是反直觉的</b>：时间戳当 key、设备密钥当 message。
 * 反过来算出来的密码永远对不上，而 IoTDA 只会回一个笼统的 {@code rc=4}，
 * 看起来像「设备不存在」或「密钥错」，极难定位。</p>
 *
 * <p>timestamp 精确到小时且必须用 <b>UTC</b>：用本地时间会差 8 小时，同样只是 {@code rc=4}。
 * 因为凭据随小时变化，重连时必须重新生成，不能复用上次的 {@link MqttConnectOptions}。</p>
 */
public final class IotdaMqttPublisher implements com.ruoyi.flink.simulator.mqtt.EventPublisher {

    private static final Logger LOG = LoggerFactory.getLogger(IotdaMqttPublisher.class);

    /** IoTDA 的凭据时间戳格式，必须 UTC。 */
    private static final DateTimeFormatter HOUR_UTC =
            DateTimeFormatter.ofPattern("yyyyMMddHH").withZone(ZoneOffset.UTC);

    /** 消息上报的固定 topic 后缀。 */
    private static final String TOPIC_UP = "/sys/messages/up";

    /** 重连退避上限。 */
    private static final long MAX_BACKOFF_MS = 60_000L;

    private final String host;
    private final int port;
    private final String deviceId;
    private final String deviceSecret;
    private final boolean insecureTls;
    private final String upTopic;

    private final AtomicLong published = new AtomicLong();
    private final AtomicLong failed = new AtomicLong();

    private MqttClient client;

    public IotdaMqttPublisher(String host, int port, String deviceId, String deviceSecret,
                              boolean insecureTls) {
        this.host = host;
        this.port = port;
        this.deviceId = deviceId;
        this.deviceSecret = deviceSecret;
        this.insecureTls = insecureTls;
        this.upTopic = "$oc/devices/" + deviceId + TOPIC_UP;
    }

    // ------------------------------------------------------------------
    // 凭据
    // ------------------------------------------------------------------

    /**
     * 推导一小时的 MQTT 接入凭据。
     *
     * @param deviceId 设备 ID
     * @param secret   设备密钥
     * @param now      当前时刻（决定 timestamp）
     * @return 四项凭据
     */
    public static Credentials buildCredentials(String deviceId, String secret, Instant now) {
        String timestamp = HOUR_UTC.format(now);
        return new Credentials(
                deviceId + "_0_0_" + timestamp,
                deviceId,
                hmacSha256Hex(timestamp, secret),
                timestamp);
    }

    /**
     * HMAC-SHA256 并转小写十六进制。
     *
     * @param key    密钥（对 IoTDA 而言是时间戳）
     * @param message 待签名内容（对 IoTDA 而言是设备密钥）
     */
    static String hmacSha256Hex(String key, String message) {
        try {
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(new SecretKeySpec(key.getBytes(StandardCharsets.UTF_8), "HmacSHA256"));
            byte[] digest = mac.doFinal(message.getBytes(StandardCharsets.UTF_8));
            StringBuilder sb = new StringBuilder(digest.length * 2);
            for (byte b : digest) {
                sb.append(Character.forDigit((b >> 4) & 0xF, 16));
                sb.append(Character.forDigit(b & 0xF, 16));
            }
            return sb.toString();
        } catch (Exception e) {
            // 算法是 JDK 必备项，走到这里说明运行环境异常，直接抛出即可
            throw new IllegalStateException("HMAC-SHA256 计算失败", e);
        }
    }

    // ------------------------------------------------------------------
    // 报文
    // ------------------------------------------------------------------

    /**
     * 把模拟事件转成 IoTDA「消息上报」报文。
     *
     * <pre>
     * { "name": "GantryCapture", "id": "{sourceKey}", "content": { ...原始业务字段..., "service_id": "GantryCapture" } }
     * </pre>
     *
     * <h3>为什么必须注入 service_id</h3>
     * <p>IoTDA 转发到 AMQP 的「消息上报」body 只有 {@code topic} + {@code content}，不带
     * {@code service_id}；而 topic 是固定的 {@code .../sys/messages/up}，也不含类型名。
     * 8 类来源里只有 4 类在原始 payload 里带 {@code datasource}，其余 4 类（服务区抓拍、
     * 计费交易、出入口流水）不注入就无法识别类型，会被桥接判为
     * {@code UNKNOWN_EVENT_TYPE} 进 DLQ。</p>
     *
     * <p>真实部署时等价的做法是在规则引擎的转发模板里加一条
     * {@code "service_id": "${service_id}"}——桥接侧的识别逻辑完全一致。</p>
     */
    public static String toMessageReport(SimEvent event) {
        Map<String, Object> content = new LinkedHashMap<String, Object>(event.getPayload());
        content.put("service_id", event.getStateType().code());

        Map<String, Object> report = new LinkedHashMap<String, Object>();
        report.put("name", event.getStateType().code());
        // id 用业务主键，便于在 IoTDA 控制台「消息跟踪」里对上具体流水
        report.put("id", event.getSourceKey());
        report.put("content", content);
        return Json.write(report);
    }

    // ------------------------------------------------------------------
    // 连接与发送
    // ------------------------------------------------------------------

    /** 建立连接（幂等：已连接直接返回）。 */
    public synchronized void connect() throws MqttException {
        if (client != null && client.isConnected()) {
            return;
        }
        Credentials cred = buildCredentials(deviceId, deviceSecret, Instant.now());

        // clientId 随小时变化，而 Paho 的 clientId 在构造时固定，所以每次重连都重建客户端。
        // 复用旧客户端 + 用 options 覆盖 clientId 的写法在跨小时场景下容易踩到
        // 「构造值 与 options 值不一致」的分支，不如直接重建来得确定。
        closeQuietly();
        client = new MqttClient("ssl://" + host + ":" + port, cred.clientId(), new MemoryPersistence());
        client.setCallback(new LoggingCallback());

        MqttConnectOptions options = new MqttConnectOptions();
        options.setUserName(cred.username());
        options.setPassword(cred.password().toCharArray());
        options.setCleanSession(true);
        // 关掉自动重连：凭据随小时变化，Paho 的自动重连会复用旧密码，
        // 跨小时断线后必然一直认证失败。改由本类按退避策略重连并重新生成凭据。
        options.setAutomaticReconnect(false);
        options.setConnectionTimeout(10);
        options.setKeepAliveInterval(60);

        if (insecureTls) {
            options.setSocketFactory(trustAllFactory());
            LOG.warn("已开启 TLS 不校验模式，仅用于自签证书环境");
        }

        client.connect(options);
        LOG.info("已连接 IoTDA: uri=ssl://{}:{} deviceId={} clientId={} timestamp={}",
                host, port, deviceId, cred.clientId(), cred.timestamp());
    }

    /**
     * 上报一条事件。
     *
     * <p>QoS 1 + 同步 publish：返回即代表收到 PUBACK。IoTDA 免费单元有速率限制，
     * 同步发送天然形成背压，不会因为堆积把连接打爆。</p>
     *
     * @param event 模拟事件
     * @return true 表示已确认接收
     */
    public boolean publish(SimEvent event) {
        String body = toMessageReport(event);
        try {
            ensureConnected();
            MqttMessage message = new MqttMessage(body.getBytes(StandardCharsets.UTF_8));
            message.setQos(1);
            message.setRetained(false);
            client.publish(upTopic, message);
            published.incrementAndGet();
            LOG.debug("已上报 {} sourceKey={}", event.getStateType().code(), event.getSourceKey());
            return true;
        } catch (MqttException e) {
            failed.incrementAndGet();
            LOG.error("上报失败: type={} sourceKey={} cause={}",
                    event.getStateType().code(), event.getSourceKey(), e.toString());
            return false;
        }
    }

    /** 确保连接可用，断开则按指数退避重连（每次重连都重新生成凭据）。 */
    private void ensureConnected() throws MqttException {
        if (client != null && client.isConnected()) {
            return;
        }
        long backoff = 1_000L;
        for (int attempt = 1; ; attempt++) {
            try {
                connect();
                return;
            } catch (MqttException e) {
                LOG.warn("第 {} 次重连失败（{} ms 后重试）: {}", attempt, backoff, e.toString());
                try {
                    Thread.sleep(backoff);
                } catch (InterruptedException ie) {
                    Thread.currentThread().interrupt();
                    throw new MqttException(MqttException.REASON_CODE_CLIENT_EXCEPTION);
                }
                backoff = Math.min(backoff * 2, MAX_BACKOFF_MS);
            }
        }
    }

    public long publishedCount() {
        return published.get();
    }

    public long failedCount() {
        return failed.get();
    }

    public String upTopic() {
        return upTopic;
    }

    @Override
    public void close() {
        closeQuietly();
    }

    /** 断开并释放客户端，异常一律吞掉——关闭路径不该再抛。 */
    private void closeQuietly() {
        if (client == null) {
            return;
        }
        try {
            if (client.isConnected()) {
                // 先断开再关闭，避免 Paho 在 close 时抛「client is connected」
                client.disconnect(Duration.ofSeconds(5).toMillis());
            }
            client.close(true);
        } catch (MqttException e) {
            LOG.warn("关闭 MQTT 连接时异常（忽略）: {}", e.toString());
        } finally {
            client = null;
        }
    }

    // ------------------------------------------------------------------
    // 内部类型
    // ------------------------------------------------------------------

    /** 一小时的接入凭据。 */
    public static final class Credentials {
        private final String clientId;
        private final String username;
        private final String password;
        private final String timestamp;

        Credentials(String clientId, String username, String password, String timestamp) {
            this.clientId = clientId;
            this.username = username;
            this.password = password;
            this.timestamp = timestamp;
        }

        public String clientId() {
            return clientId;
        }

        public String username() {
            return username;
        }

        public String password() {
            return password;
        }

        public String timestamp() {
            return timestamp;
        }
    }

    /** 只记日志的回调，避免 Paho 因「未设置 callback」在断线时静默丢事件。 */
    private static final class LoggingCallback implements MqttCallback {
        @Override
        public void connectionLost(Throwable cause) {
            LOG.warn("MQTT 连接断开: {}", cause == null ? "unknown" : cause.toString());
        }

        @Override
        public void messageArrived(String topic, MqttMessage message) {
            // 模拟器只上报，不订阅
        }

        @Override
        public void deliveryComplete(IMqttDeliveryToken token) {
            // QoS 1 的确认已在 publish 返回前完成
        }
    }

    /** 无条件信任服务端证书。仅用于自签证书的私有化环境。 */
    private static SSLSocketFactory trustAllFactory() {
        try {
            TrustManager[] trustAll = new TrustManager[]{new X509TrustManager() {
                @Override
                public void checkClientTrusted(X509Certificate[] chain, String authType) {
                }

                @Override
                public void checkServerTrusted(X509Certificate[] chain, String authType) {
                }

                @Override
                public X509Certificate[] getAcceptedIssuers() {
                    return new X509Certificate[0];
                }
            }};
            SSLContext ctx = SSLContext.getInstance("TLS");
            ctx.init(null, trustAll, new java.security.SecureRandom());
            return ctx.getSocketFactory();
        } catch (Exception e) {
            throw new IllegalStateException("构造信任全部证书的 SSLContext 失败", e);
        }
    }
}
