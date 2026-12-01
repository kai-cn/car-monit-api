package com.ruoyi.base.flink.parse;

import com.alibaba.fastjson2.JSON;
import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.base.flink.mapping.EventFieldMapper;
import com.ruoyi.base.flink.model.TrafficEvent;

/** Kafka 消息解析入口，统一做结构校验与未来时间校验。 */
public final class TrafficMessageParser {

    /** 允许的未来时间偏差：5 分钟。 */
    public static final long FUTURE_TOLERANCE_MS = 5L * 60 * 1000;

    private TrafficMessageParser() {
    }

    public static TrafficEvent parse(String message) {
        return parse(message, System.currentTimeMillis());
    }

    public static TrafficEvent parse(String message, long now) {
        if (message == null || message.trim().isEmpty()) {
            throw new IllegalArgumentException("消息为空");
        }
        JSONObject root;
        try {
            root = JSON.parseObject(message);
        } catch (Exception e) {
            throw new IllegalArgumentException("消息不是合法 JSON", e);
        }
        if (root == null || root.isEmpty()) {
            throw new IllegalArgumentException("消息不是合法 JSON 对象");
        }
        TrafficEvent event = EventFieldMapper.map(root);
        if (event.getCaptureTime() > now + FUTURE_TOLERANCE_MS) {
            throw new IllegalArgumentException("事件时间超过当前时间 5 分钟: " + event.getCaptureTime());
        }
        if (event.getPlateKey().isEmpty()) {
            throw new IllegalArgumentException("车牌为空");
        }
        return event;
    }
}
