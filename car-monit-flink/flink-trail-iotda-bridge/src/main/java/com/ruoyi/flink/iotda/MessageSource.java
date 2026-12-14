/*
 * @description 桥接的输入源抽象。AMQP 与 MQTT 两种实现共用同一套消费语义，
 *              让 BridgeApp 的映射与落库流程完全不必感知传输差异。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.iotda;

/**
 * 消息输入源。
 *
 * <p>设计目的：本次验证要求「数据链路环节与之前一致，只换数据源」。把输入侧抽出来后，
 * {@link EnvelopeMapper} 与 {@link EnvelopeSink} 一行都不用改——AMQP 换成 MQTT
 * 只是换了一个 {@code MessageSource} 实现。</p>
 *
 * <p>实现：</p>
 * <ul>
 *   <li>{@link AmqpConsumer} —— IoTDA 规则引擎转发到 AMQP 队列</li>
 *   <li>{@link MqttConsumer} —— 自建 broker（Mosquitto / EMQX）直连</li>
 * </ul>
 */
public interface MessageSource extends AutoCloseable {

    /**
     * 消息处理器。
     *
     * <p>返回值决定确认语义：{@code true} 表示处理成功、可以 ack；
     * {@code false} 表示失败、应让上游重投。</p>
     */
    interface Handler {
        /**
         * @param topic 消息来源 topic。AMQP 场景下 topic 在 body 里，这里传 {@code null}；
         *              MQTT 场景下传真实 topic（形如 {@code traffic/dev001/GantryCapture}）
         * @param body  报文原文
         * @return true 表示处理成功可确认
         */
        boolean handle(String topic, String body);
    }

    /**
     * 阻塞式消费循环，直到 {@link #stop()} 被调用。
     *
     * @throws InterruptedException 线程被中断时抛出（正常退出路径）
     */
    void run() throws InterruptedException;

    /** 请求停止消费循环（幂等）。 */
    void stop();

    @Override
    void close();
}
