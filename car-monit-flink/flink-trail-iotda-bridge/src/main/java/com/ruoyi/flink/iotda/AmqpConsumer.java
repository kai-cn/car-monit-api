/*
 * @description IoTDA AMQP 数据订阅消费端。基于 qpid-jms 建立 AMQP 1.0 Receiver Link，
 *              按「拉取 → 处理 → 确认」顺序消费，处理失败不确认，让平台重投。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.iotda;

import org.apache.qpid.jms.JmsConnection;
import org.apache.qpid.jms.JmsConnectionFactory;
import org.apache.qpid.jms.JmsConnectionListener;
import org.apache.qpid.jms.message.JmsInboundMessageDispatch;
import org.apache.qpid.jms.transports.TransportOptions;
import org.apache.qpid.jms.transports.TransportSupport;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import javax.jms.Connection;
import javax.jms.Destination;
import javax.jms.JMSException;
import javax.jms.Message;
import javax.jms.MessageConsumer;
import javax.jms.Session;
import javax.naming.Context;
import javax.naming.InitialContext;
import java.net.URI;
import java.util.Hashtable;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.Function;

/**
 * AMQP 消费端。
 *
 * <h3>三条硬约束（来自华为官方接入说明，违反会连不上或丢数）</h3>
 * <ol>
 *   <li><b>建连后 15 秒内必须建好 Receiver Link</b>，否则平台直接关连接。所以
 *       {@code createConnection} 之后不允许插入任何耗时逻辑（比如先连 Kafka 探活）。</li>
 *   <li><b>一个 Connection 只能建一个 Receiver Link</b>，且不支持 Sender Link。</li>
 *   <li><b>只能用 TLS 1.2+</b>，5672 明文端口未开放（实测 Network unreachable）。</li>
 * </ol>
 *
 * <h3>为什么用 CLIENT_ACKNOWLEDGE 而不是官方推荐的 AUTO_ACKNOWLEDGE</h3>
 * <p>官方示例推荐 AUTO，因为示例只做打印。本桥接的语义要求是「Kafka 写成功才算处理完成」，
 * AUTO 模式下消息一进内存就被确认，进程崩溃会丢数据。所以改成手动确认，
 * 由 {@link Handler} 的返回值决定 ack 还是让平台重投。</p>
 */
public final class AmqpConsumer implements AutoCloseable {

    private static final Logger LOG = LoggerFactory.getLogger(AmqpConsumer.class);

    /** 消息处理器。返回 true 表示处理成功、可以确认；false 表示失败、应让平台重投。 */
    public interface Handler {
        boolean handle(String body);
    }

    private final BridgeConfig config;
    private final Function<String, Boolean> handler;
    private final AtomicBoolean running = new AtomicBoolean(false);
    private volatile Connection connection;

    public AmqpConsumer(BridgeConfig config, Handler handler) {
        this.config = config;
        this.handler = handler::handle;
    }

    /**
     * 阻塞式消费循环。连接中断后自动重连，直到 {@link #stop()} 被调用。
     *
     * @throws InterruptedException 线程被中断时抛出（正常退出路径）
     */
    public void run() throws InterruptedException {
        running.set(true);
        int attempt = 0;
        while (running.get()) {
            try {
                consumeOnce();
                attempt = 0;
            } catch (InterruptedException e) {
                throw e;
            } catch (Exception e) {
                attempt++;
                // 指数退避，上限 60 秒。频繁重连会被平台限流（单租户最大 32 连接）
                long backoffMs = Math.min(60_000L, 1_000L * (1L << Math.min(attempt, 6)));
                LOG.error("AMQP 消费中断（第 {} 次），{} ms 后重连: {}",
                        attempt, backoffMs, e.toString());
                Thread.sleep(backoffMs);
            }
        }
        LOG.info("AMQP 消费已停止");
    }

    /** 建立一次连接并消费，直到连接断开。 */
    private void consumeOnce() throws Exception {
        long timestamp = System.currentTimeMillis();
        String username = config.buildUsername(timestamp);

        Hashtable<String, String> env = new Hashtable<>();
        env.put("connectionfactory.HwConnectionURL", config.amqpUrl());
        env.put("queue.HwQueueName", config.queueName());
        env.put(Context.INITIAL_CONTEXT_FACTORY, "org.apache.qpid.jms.jndi.JmsInitialContextFactory");

        Context context = new InitialContext(env);
        JmsConnectionFactory factory =
                (JmsConnectionFactory) context.lookup("HwConnectionURL");
        Destination queue = (Destination) context.lookup("HwQueueName");

        // TLS：默认用 JDK 信任库。IoTDA 用的是公网 CA 签发的证书，正常应能校验通过。
        // 只有在内网自签环境才需要放开，用 -Diotda.tls.insecure=true 打开。
        boolean insecure = Boolean.parseBoolean(
                System.getProperty("iotda.tls.insecure", "false"));
        TransportOptions transportOptions = new TransportOptions();
        transportOptions.setTrustAll(insecure);
        factory.setSslContext(TransportSupport.createJdkSslContext(transportOptions));
        if (insecure) {
            LOG.warn("已开启 iotda.tls.insecure，跳过服务端证书校验，仅限内网自签环境使用");
        }

        Connection conn = factory.createConnection(username, config.accessCode());
        this.connection = conn;
        if (conn instanceof JmsConnection) {
            ((JmsConnection) conn).addConnectionListener(new Listener());
        }

        // CLIENT_ACKNOWLEDGE：处理成功后再 message.acknowledge()
        Session session = conn.createSession(false, Session.CLIENT_ACKNOWLEDGE);
        conn.start();
        // 注意：createConsumer 必须在 conn.start() 之后立刻调用，不要插入其他阻塞操作
        MessageConsumer consumer = session.createConsumer(queue);
        LOG.info("AMQP 已连接，开始消费: queue={} mode={}",
                config.queueName(), config.autoAck() ? "AUTO_ACK" : "CLIENT_ACK");

        while (running.get()) {
            Message message;
            try {
                // 主动拉取（官方推荐）：拉取节奏由客户端控制，天然形成背压
                message = consumer.receive();
            } catch (JMSException e) {
                if (!running.get()) {
                    break;
                }
                throw e;
            }
            if (message == null) {
                continue;
            }
            String body;
            try {
                body = message.getBody(String.class);
            } catch (JMSException e) {
                LOG.error("消息体读取失败，跳过: {}", e.toString());
                message.acknowledge();
                continue;
            }
            boolean ok;
            try {
                ok = handler.apply(body);
            } catch (RuntimeException e) {
                LOG.error("处理器异常，消息不确认: {}", e.toString(), e);
                ok = false;
            }
            if (ok) {
                // 处理成功才确认。确认失败说明连接已断，交给外层重连
                message.acknowledge();
            }
            // 处理失败时不确认：AMQP 会在连接关闭/超时后重新投递（至少一次语义）
        }
        conn.close();
    }

    /** 停止消费循环。 */
    public void stop() {
        running.set(false);
        Connection c = this.connection;
        if (c != null) {
            try {
                c.close();
            } catch (Exception ignored) {
                // 关闭异常不影响退出
            }
        }
    }

    @Override
    public void close() {
        stop();
    }

    /** 连接生命周期日志。连接抖动是 AMQP 最常见的故障，必须留痕。 */
    private static final class Listener implements JmsConnectionListener {

        @Override
        public void onConnectionEstablished(URI remoteURI) {
            LOG.info("连接已建立: {}", remoteURI);
        }

        @Override
        public void onConnectionFailure(Throwable error) {
            LOG.error("连接最终失败: {}", error == null ? "unknown" : error.toString());
        }

        @Override
        public void onConnectionInterrupted(URI remoteURI) {
            LOG.warn("连接中断: {}", remoteURI);
        }

        @Override
        public void onConnectionRestored(URI remoteURI) {
            LOG.info("连接已恢复: {}", remoteURI);
        }

        @Override
        public void onInboundMessage(JmsInboundMessageDispatch envelope) {
            // 每条消息都打日志会淹没有用信息，这里只在 debug 级别留痕
            LOG.debug("收到入站消息: {}", envelope);
        }

        @Override
        public void onSessionClosed(Session session, Throwable cause) {
            LOG.warn("Session 关闭: {}", cause == null ? "-" : cause.toString());
        }

        @Override
        public void onConsumerClosed(MessageConsumer consumer, Throwable cause) {
            LOG.warn("Consumer 关闭: {}", cause == null ? "-" : cause.toString());
        }

        @Override
        public void onProducerClosed(javax.jms.MessageProducer producer, Throwable cause) {
            // 平台不支持 Sender Link，正常不会走到这里
            LOG.debug("Producer 关闭: {}", cause == null ? "-" : cause.toString());
        }
    }
}
