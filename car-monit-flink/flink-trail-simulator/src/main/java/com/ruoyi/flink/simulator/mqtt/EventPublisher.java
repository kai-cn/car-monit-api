/*
 * @description 模拟器的上报端抽象。IoTDA 与通用 MQTT 两种实现共用同一套调用方式，
 *              让 SimulatorCli 不必为每种传输写一份循环。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.simulator.mqtt;

import com.ruoyi.flink.simulator.gen.SimEvent;
import org.eclipse.paho.client.mqttv3.MqttException;

/**
 * 事件上报端。
 *
 * <p>实现类只负责「怎么把一条 {@link SimEvent} 送到对端」，不关心事件怎么生成。
 * 调用方（{@code SimulatorCli}）按模式选择实现：</p>
 *
 * <ul>
 *   <li>{@code --mode=iotda} → {@code IotdaMqttPublisher}，走 IoTDA 专有鉴权与 topic</li>
 *   <li>{@code --mode=mqtt}  → {@link GenericMqttPublisher}，走标准 MQTT 用户名密码</li>
 * </ul>
 */
public interface EventPublisher extends AutoCloseable {

    /** 建立连接（实现应保证幂等：已连接直接返回）。 */
    void connect() throws MqttException;

    /**
     * 上报一条事件。
     *
     * @param event 模拟事件
     * @return true 表示对端已确认接收
     */
    boolean publish(SimEvent event);

    /** 已成功上报条数。 */
    long publishedCount();

    /** 上报失败条数。 */
    long failedCount();

    /** 上报 topic 的展示用描述（IoTDA 是固定 topic，通用 MQTT 是带通配的模板）。 */
    String upTopic();

    @Override
    void close();
}
