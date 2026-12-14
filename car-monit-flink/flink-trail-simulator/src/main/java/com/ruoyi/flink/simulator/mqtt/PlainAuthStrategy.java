/*
 * @description 标准 MQTT broker（Mosquitto / EMQX 等）的接入策略：用户名密码鉴权，
 *              topic 采用 {prefix}/{deviceId}/{stateType}，报文沿用与 IoTDA 完全一致的结构。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.simulator.mqtt;

import com.ruoyi.flink.simulator.gen.SimEvent;
import com.ruoyi.flink.simulator.iotda.IotdaMqttPublisher;
import org.eclipse.paho.client.mqttv3.MqttConnectOptions;

/**
 * 通用 MQTT 接入策略。
 *
 * <h3>topic 设计</h3>
 * <pre>
 * {prefix}/{deviceId}/{stateType}
 * 例：traffic/dev001/GantryCapture
 * </pre>
 * <p>把事件类型放在末段，桥接订阅 {@code traffic/+/+} 后可以直接从 topic 取类型，
 * 不必像 IoTDA 那样依赖报文里的 {@code service_id} 提示。报文里仍然保留
 * {@code service_id}，两条识别路径互为兜底。</p>
 *
 * <h3>为什么报文体与 IoTDA 保持一致</h3>
 * <p>本次验证的要求是「数据链路环节与之前一致，只换数据源」。如果 MQTT 模式另造一套
 * 报文格式，桥接与下游都要改，验证的就不是同一条链路了。因此这里直接复用
 * {@link IotdaMqttPublisher#toMessageReport}，产出同样的
 * {@code {name, id, content}} 信封——桥接的解析代码一行都不用改。</p>
 */
public final class PlainAuthStrategy implements MqttAuthStrategy {

    /** 事件类型占位符，仅用于日志展示。 */
    public static final String TYPE_PLACEHOLDER = "{stateType}";

    private final String host;
    private final int port;
    private final boolean tls;
    private final String username;
    private final String password;
    private final String topicPrefix;
    private final String deviceId;
    private final int qos;
    private final boolean cleanSession;

    private final String brokerUri;
    private final String clientId;
    private final String topicTemplate;

    public PlainAuthStrategy(String host, int port, boolean tls, String username, String password,
                             String topicPrefix, String deviceId, int qos, boolean cleanSession) {
        this.host = host;
        this.port = port;
        this.tls = tls;
        this.username = username;
        this.password = password;
        this.topicPrefix = normalizePrefix(topicPrefix);
        this.deviceId = deviceId;
        this.qos = qos;
        this.cleanSession = cleanSession;

        this.brokerUri = (tls ? "ssl://" : "tcp://") + host + ":" + port;
        // 同一台机器上并发跑多个模拟器时，clientId 冲突会让 broker 互相踢连接。
        // 拼进程号是成本最低的隔离手段。
        this.clientId = topicPrefix + "-" + deviceId + "-" + currentPid();
        this.topicTemplate = this.topicPrefix + "/" + deviceId + "/" + TYPE_PLACEHOLDER;
    }

    /** 去掉首尾斜杠，避免拼出 {@code //} 这种 broker 会当成合法但难排查的 topic。 */
    static String normalizePrefix(String prefix) {
        String v = prefix == null ? "" : prefix.trim();
        while (v.startsWith("/")) {
            v = v.substring(1);
        }
        while (v.endsWith("/")) {
            v = v.substring(0, v.length() - 1);
        }
        return v.isEmpty() ? "traffic" : v;
    }

    private static String currentPid() {
        try {
            return java.lang.management.ManagementFactory.getRuntimeMXBean().getName().split("@")[0];
        } catch (RuntimeException e) {
            // 拿不到 pid 不该阻断上报，用时间戳兜底
            return String.valueOf(System.currentTimeMillis() % 100000L);
        }
    }

    @Override
    public String brokerUri() {
        return brokerUri;
    }

    @Override
    public String clientId() {
        return clientId;
    }

    @Override
    public MqttConnectOptions connectOptions() {
        MqttConnectOptions options = new MqttConnectOptions();
        if (username != null && !username.isEmpty()) {
            options.setUserName(username);
        }
        if (password != null && !password.isEmpty()) {
            options.setPassword(password.toCharArray());
        }
        // 发布端不需要会话保持：它只发不收，保留会话只会在 broker 上堆无用状态。
        options.setCleanSession(cleanSession);
        // 自建 broker 的鉴权是静态的，不存在 IoTDA「凭据随小时失效」的问题，
        // 可以交给 Paho 自动重连，省掉手写退避。
        options.setAutomaticReconnect(true);
        options.setConnectionTimeout(10);
        options.setKeepAliveInterval(60);
        options.setMaxInflight(100);
        return options;
    }

    @Override
    public String topicFor(SimEvent event) {
        return topicPrefix + "/" + deviceId + "/" + event.getStateType().code();
    }

    @Override
    public String encode(SimEvent event) {
        return IotdaMqttPublisher.toMessageReport(event);
    }

    @Override
    public String describe() {
        return "uri=" + brokerUri
                + " clientId=" + clientId
                + " user=" + (username == null || username.isEmpty() ? "(匿名)" : username)
                + " qos=" + qos
                + " topic=" + topicTemplate;
    }

    @Override
    public int qos() {
        return qos;
    }

    /** 是否走 TLS，供日志展示。 */
    public boolean tls() {
        return tls;
    }

    /** topic 模板（含 {@code {stateType}} 占位符），用于日志与文档展示。 */
    public String topicTemplate() {
        return topicTemplate;
    }
}
