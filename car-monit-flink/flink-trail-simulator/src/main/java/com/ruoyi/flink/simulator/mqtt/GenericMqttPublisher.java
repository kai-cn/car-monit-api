/*
 * @description 通用 MQTT 上报端。用 MqttAuthStrategy 决定连哪、以什么身份、发到哪个 topic，
 *              发布循环本身与 IoTDA 版完全一致。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.simulator.mqtt;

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

import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.concurrent.atomic.AtomicLong;

/**
 * 通用 MQTT 上报端。
 *
 * <p>与 {@code IotdaMqttPublisher} 的差别只有三处，全部收敛在 {@link MqttAuthStrategy} 里：</p>
 * <ol>
 *   <li>broker 地址：自建 broker 用 {@code tcp://}，IoTDA 用 {@code ssl://}</li>
 *   <li>鉴权：自建用静态用户名密码，IoTDA 用「时间戳 + HMAC」动态凭据</li>
 *   <li>topic：自建按事件类型分 topic，IoTDA 是固定的 {@code .../sys/messages/up}</li>
 * </ol>
 *
 * <p><b>报文体保持一致</b>，因此桥接与下游无需任何改动——验证的是同一条数据链路，
 * 只是数据源从 IoTDA 换成了自建 broker。</p>
 */
public final class GenericMqttPublisher implements EventPublisher {

    private static final Logger LOG = LoggerFactory.getLogger(GenericMqttPublisher.class);

    /** 重连退避上限。 */
    private static final long MAX_BACKOFF_MS = 60_000L;

    private final MqttAuthStrategy strategy;

    private final AtomicLong published = new AtomicLong();
    private final AtomicLong failed = new AtomicLong();

    private MqttClient client;

    public GenericMqttPublisher(MqttAuthStrategy strategy) {
        this.strategy = strategy;
    }

    @Override
    public synchronized void connect() throws MqttException {
        if (client != null && client.isConnected()) {
            return;
        }
        closeQuietly();
        client = new MqttClient(strategy.brokerUri(), strategy.clientId(), new MemoryPersistence());
        client.setCallback(new LoggingCallback());

        MqttConnectOptions options = strategy.connectOptions();
        client.connect(options);
        LOG.info("已连接 MQTT broker: {}", strategy.describe());
    }

    @Override
    public boolean publish(SimEvent event) {
        String body = strategy.encode(event);
        String topic = strategy.topicFor(event);
        try {
            ensureConnected();
            MqttMessage message = new MqttMessage(body.getBytes(StandardCharsets.UTF_8));
            message.setQos(strategy.qos());
            message.setRetained(false);
            client.publish(topic, message);
            published.incrementAndGet();
            LOG.debug("已上报 {} topic={} sourceKey={}",
                    event.getStateType().code(), topic, event.getSourceKey());
            return true;
        } catch (MqttException e) {
            failed.incrementAndGet();
            LOG.error("上报失败: type={} topic={} sourceKey={} cause={}",
                    event.getStateType().code(), topic, event.getSourceKey(), e.toString());
            return false;
        }
    }

    /** 确保连接可用，断开则按指数退避重连。 */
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

    @Override
    public long publishedCount() {
        return published.get();
    }

    @Override
    public long failedCount() {
        return failed.get();
    }

    @Override
    public String upTopic() {
        return strategy instanceof PlainAuthStrategy
                ? ((PlainAuthStrategy) strategy).topicTemplate()
                : strategy.brokerUri();
    }

    @Override
    public void close() {
        closeQuietly();
    }

    private void closeQuietly() {
        if (client == null) {
            return;
        }
        try {
            if (client.isConnected()) {
                client.disconnect(Duration.ofSeconds(5).toMillis());
            }
            client.close(true);
        } catch (MqttException e) {
            LOG.warn("关闭 MQTT 连接时异常（忽略）: {}", e.toString());
        } finally {
            client = null;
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
}
