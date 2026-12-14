/*
 * @description MQTT 输入源。直连自建 broker（Mosquitto / EMQX），订阅 {prefix}/+/+，
 *              把 topic 与报文体一并交给 Handler——topic 末段就是事件类型，是比报文内提示
 *              更可靠的一条识别路径。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.iotda;

import org.eclipse.paho.client.mqttv3.IMqttDeliveryToken;
import org.eclipse.paho.client.mqttv3.MqttCallbackExtended;
import org.eclipse.paho.client.mqttv3.MqttClient;
import org.eclipse.paho.client.mqttv3.MqttConnectOptions;
import org.eclipse.paho.client.mqttv3.MqttException;
import org.eclipse.paho.client.mqttv3.MqttMessage;
import org.eclipse.paho.client.mqttv3.persist.MemoryPersistence;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.nio.charset.StandardCharsets;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * MQTT 输入源。
 *
 * <h3>ack 语义</h3>
 * <p>QoS 1 下 Paho 在 {@link MqttCallbackExtended#messageArrived} 正常返回后自动回 PUBACK。
 * 若 Handler 返回 {@code false}（例如 Kafka 写失败），这里抛出异常让 Paho 断开连接——
 * broker 会保留未确认的消息，重连后重投。代价是连接抖动一次，收益是不丢消息。
 * 这与 AMQP 侧「写成功才 ack」的语义一致。</p>
 *
 * <h3>cleanSession=false</h3>
 * <p>订阅端用持久会话，桥接重启后能收到停机期间积压的消息。因此 clientId 必须固定
 * （{@code MQTT_CLIENT_ID}），不能像模拟器那样拼进程号。</p>
 */
public final class MqttConsumer implements MessageSource {

    private static final Logger LOG = LoggerFactory.getLogger(MqttConsumer.class);

    /** 重连退避上限。 */
    private static final long MAX_BACKOFF_MS = 60_000L;

    private final BridgeConfig config;
    private final Handler handler;
    private final AtomicBoolean running = new AtomicBoolean(false);

    /**
     * 当前这一轮连接的等待闸门。每轮新建一个——复用同一个 CountDownLatch 会让
     * 断线后的 {@code await()} 立即返回，从而退化成忙循环。
     */
    private volatile CountDownLatch currentLatch;

    private volatile MqttClient client;

    public MqttConsumer(BridgeConfig config, Handler handler) {
        this.config = config;
        this.handler = handler;
    }

    @Override
    public void run() throws InterruptedException {
        running.set(true);
        BridgeConfig.MqttOptions mqtt = config.mqtt();
        long backoff = 1_000L;

        while (running.get()) {
            CountDownLatch latch = new CountDownLatch(1);
            currentLatch = latch;
            try {
                connectAndSubscribe(mqtt);
                backoff = 1_000L;
                // 订阅成功后阻塞在这里，直到 stop() 或连接被 Paho 判定丢失
                latch.await();
            } catch (MqttException e) {
                if (!running.get()) {
                    break;
                }
                LOG.warn("MQTT 连接/订阅失败（{} ms 后重试）: {}", backoff, e.toString());
                Thread.sleep(backoff);
                backoff = Math.min(backoff * 2, MAX_BACKOFF_MS);
            } finally {
                closeQuietly();
            }
        }
        LOG.info("MQTT 消费循环退出");
    }

    private void connectAndSubscribe(BridgeConfig.MqttOptions mqtt) throws MqttException {
        closeQuietly();
        client = new MqttClient(mqtt.brokerUri(), mqtt.clientId, new MemoryPersistence());
        client.setCallback(new Callback());

        MqttConnectOptions options = new MqttConnectOptions();
        if (mqtt.username != null && !mqtt.username.isEmpty()) {
            options.setUserName(mqtt.username);
        }
        if (mqtt.password != null && !mqtt.password.isEmpty()) {
            options.setPassword(mqtt.password.toCharArray());
        }
        // 持久会话：桥接重启后仍能收到停机期间 broker 缓存的消息
        options.setCleanSession(false);
        // 重连由本类控制：Paho 的自动重连不会重新订阅，断线后订阅会静默失效
        options.setAutomaticReconnect(false);
        options.setConnectionTimeout(10);
        options.setKeepAliveInterval(60);
        options.setMaxInflight(100);

        client.connect(options);
        client.subscribe(mqtt.subscription(), mqtt.qos);
        LOG.info("MQTT 已连接并订阅: uri={} topic={} qos={} clientId={} cleanSession=false",
                mqtt.brokerUri(), mqtt.subscription(), mqtt.qos, mqtt.clientId);
    }

    @Override
    public void stop() {
        running.set(false);
        CountDownLatch latch = currentLatch;
        if (latch != null) {
            latch.countDown();
        }
        closeQuietly();
    }

    @Override
    public void close() {
        stop();
    }

    private void closeQuietly() {
        MqttClient c = client;
        if (c == null) {
            return;
        }
        try {
            if (c.isConnected()) {
                c.disconnect(5_000L);
            }
            c.close(true);
        } catch (MqttException e) {
            LOG.warn("关闭 MQTT 连接时异常（忽略）: {}", e.toString());
        } finally {
            client = null;
        }
    }

    /** Paho 回调：把 topic 与报文交给 Handler，按返回值决定是否确认。 */
    private final class Callback implements MqttCallbackExtended {

        @Override
        public void connectComplete(boolean reconnect, String serverURI) {
            LOG.info("MQTT 连接完成: uri={} reconnect={}", serverURI, reconnect);
            if (reconnect) {
                // 断线重连后 Paho 不会自动恢复订阅，必须显式重订
                try {
                    MqttClient c = client;
                    if (c != null) {
                        c.subscribe(config.mqtt().subscription(), config.mqtt().qos);
                        LOG.info("重连后已重新订阅: {}", config.mqtt().subscription());
                    }
                } catch (MqttException e) {
                    LOG.error("重连后重新订阅失败: {}", e.toString());
                }
            }
        }

        @Override
        public void connectionLost(Throwable cause) {
            LOG.warn("MQTT 连接断开: {}", cause == null ? "unknown" : cause.toString());
            // 唤醒 run() 的等待，让它走重连分支
            CountDownLatch latch = currentLatch;
            if (latch != null) {
                latch.countDown();
            }
        }

        @Override
        public void messageArrived(String topic, MqttMessage message) throws Exception {
            String body = new String(message.getPayload(), StandardCharsets.UTF_8);
            boolean ok;
            try {
                ok = handler.handle(topic, body);
            } catch (RuntimeException e) {
                LOG.error("处理消息异常 topic={} cause={}", topic, e.toString());
                ok = false;
            }
            if (!ok) {
                // 抛异常阻止 PUBACK：broker 会保留消息，重连后重投。
                // 与 AMQP 侧「写成功才 ack」保持一致。
                throw new MqttException(MqttException.REASON_CODE_CLIENT_EXCEPTION);
            }
        }

        @Override
        public void deliveryComplete(IMqttDeliveryToken token) {
            // 桥接只订阅，不发布
        }
    }
}
