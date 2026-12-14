/*
 * @description IoTDA 流转消息模型与容错解析。把 AMQP 收到的 JSON 拆成「设备身份 + 事件类型 +
 *              业务字段」三部分，屏蔽「属性上报」与「消息上报」两种 body 结构的差异。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.iotda;

import com.fasterxml.jackson.databind.JsonNode;
import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.util.Json;

import java.time.Instant;
import java.time.format.DateTimeFormatter;
import java.time.format.DateTimeParseException;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * 一条 IoTDA 流转消息。
 *
 * <p>IoTDA 推送的 JSON 有固定外壳，业务数据藏在 {@code notify_data.body} 里，
 * 但「属性上报」和「消息上报」的 body 结构不同：</p>
 *
 * <pre>
 * 属性上报：body = { service_id, data: { properties: {...}, event_time: "..." } }
 * 消息上报：body = { topic, content: {...} }
 * </pre>
 *
 * <p>本项目 POC 阶段统一走「消息上报」（不需要先建物模型），但仍兼容属性上报，
 * 因为后续如果补了物模型，设备侧可能切过去，桥接不该因此失败。</p>
 *
 * <h3>事件类型必须能被识别出来</h3>
 * <p>IoTDA 的「消息上报」body 只有 {@code topic} + {@code content}，不带 {@code service_id}，
 * 因此类型识别按以下顺序降级，任一条命中即可：</p>
 * <ol>
 *   <li>{@code body.service_id}（属性上报天然有）</li>
 *   <li>payload 里的类型提示字段：{@code service_id} / {@code datasource} / {@code stateType}
 *       / {@code eventType}（忽略大小写，因为省界称重写的是 {@code dataSource}）</li>
 *   <li>topic 路径里的类型名，如 {@code $oc/devices/{id}/user/traffic/GantryCapture}</li>
 * </ol>
 * <p>三条都不命中时 {@link #resolveStateType()} 返回 {@code null}，调用方写入 DLQ。
 * 部署时务必让规则模板或自定义 topic 带上其中至少一条——服务区抓拍、计费交易、
 * 出入口流水这三类在原始 ODS 里本来就没有 {@code datasource} 字段。</p>
 */
public final class IotdaMessage {

    /** IoTDA 事件时间格式：{@code 20261214T020000Z}（紧凑 ISO8601，UTC）。 */
    private static final DateTimeFormatter IOTDA_TIME =
            DateTimeFormatter.ofPattern("yyyyMMdd'T'HHmmssX");

    private final String resource;
    private final String event;
    private final String rawEventTime;
    private final String deviceId;
    private final String productId;
    private final String serviceId;
    private final String topic;
    private final Map<String, Object> payload;

    private IotdaMessage(String resource, String event, String rawEventTime, String deviceId,
                         String productId, String serviceId, String topic, Map<String, Object> payload) {
        this.resource = resource;
        this.event = event;
        this.rawEventTime = rawEventTime;
        this.deviceId = deviceId;
        this.productId = productId;
        this.serviceId = serviceId;
        this.topic = topic;
        this.payload = payload;
    }

    /**
     * 解析一条 IoTDA 消息。
     *
     * @param json AMQP 消息体原文
     * @return 解析结果；JSON 非法或缺少必要结构时返回 {@code null}（调用方进 DLQ）
     */
    @SuppressWarnings("unchecked")
    public static IotdaMessage parse(String json) {
        return parse(null, json);
    }

    /**
     * 解析一条报文，并接受外部传入的 topic。
     *
     * <p>AMQP 场景下 topic 在 body 里，传 {@code null} 即可；MQTT 场景下 topic 是订阅时
     * 拿到的真实主题（形如 {@code traffic/dev001/GantryCapture}），事件类型直接出现在
     * 末段——这是比报文内 {@code service_id} 更可靠的一条识别路径，作为兜底传入。</p>
     *
     * @param externalTopic 外部 topic；为 {@code null} 时只从 body 里找
     * @param json          报文原文
     * @return 解析结果；JSON 非法或缺少必要结构时返回 {@code null}（调用方进 DLQ）
     */
    @SuppressWarnings("unchecked")
    public static IotdaMessage parse(String externalTopic, String json) {
        if (json == null || json.trim().isEmpty()) {
            return null;
        }
        JsonNode root;
        try {
            root = Json.readTree(json);
        } catch (Exception e) {
            return null;
        }
        if (root == null || !root.isObject()) {
            return null;
        }

        String resource = text(root, "resource");
        String event = text(root, "event");
        String rawEventTime = text(root, "event_time");

        JsonNode notify = root.path("notify_data");
        JsonNode header = notify.path("header");
        JsonNode body = notify.path("body");
        if (!notify.isObject()) {
            // MQTT 直连（IOTDA_SOURCE=mqtt）时没有 notify_data 外壳，
            // 报文本身就是「消息上报」信封 {name,id,content}，直接当 body 用。
            // 注意判断的是「外壳不存在」而不是「body 为空」——后者是 AMQP 侧的
            // 畸形报文，应当继续走「无业务字段 → 返回 null」的路径进 DLQ。
            body = root;
        }

        // 设备身份：标准外壳在 header 里；规则引擎用「自定义模板」时会丢掉 header，
        // 把 device_id 平铺到 body 或顶层，两条都要兼容。
        String deviceId = firstNonEmpty(
                text(header, "device_id"),
                text(root, "device_id"),
                text(body, "device_id"));
        String productId = firstNonEmpty(
                text(header, "product_id"),
                text(root, "product_id"),
                text(body, "product_id"));
        // body.topic（AMQP 外壳）优先；没有则用调用方给的订阅 topic（MQTT 直连）
        String topic = firstNonEmpty(text(body, "topic"), externalTopic);
        if (deviceId == null && externalTopic != null) {
            // MQTT 直连的报文没有 device_id 字段，设备身份只在 topic 里：
            // 约定 {prefix}/{deviceId}/{stateType}
            deviceId = deviceIdFromTopic(externalTopic);
        }

        // ---- 业务字段定位：按可能性从高到低尝试 ----
        // 1) 消息上报（真实链路）：body.content 是 IoTDA 的消息信封 {name,id,content}，
        //    真正的业务字段在再下一层 body.content.content
        // 2) 属性上报：body.data.properties
        // 3) 消息上报（无信封）：body.content 直接就是业务字段
        // 4) 扁平：body.properties
        // 5) body 本身就是业务字段（无包装）
        // 6) 顶层 payload（兼容直接投递的简化格式）
        JsonNode payloadNode = null;
        for (JsonNode candidate : new JsonNode[]{
                unwrapMessageReport(body),
                body.path("data").path("properties"),
                body.path("content"),
                body.path("properties"),
                body.path("data"),
                root.path("payload")}) {
            if (candidate != null && candidate.isObject() && candidate.size() > 0) {
                payloadNode = candidate;
                break;
            }
        }
        if (payloadNode == null && body.isObject() && body.size() > 0) {
            // 兜底：body 去掉已知元字段后当作业务字段
            payloadNode = body;
        }
        if (payloadNode == null || !payloadNode.isObject()) {
            return null;
        }

        Map<String, Object> payload;
        try {
            payload = Json.mapper().convertValue(payloadNode, LinkedHashMap.class);
        } catch (Exception e) {
            return null;
        }
        // body 兜底时把元字段剔除，避免污染 payload
        if (payloadNode == body) {
            payload.remove("topic");
            payload.remove("service_id");
            payload.remove("data");
        }

        // ---- 事件类型识别 ----
        // 优先级：body.service_id（属性上报有）→ payload 里的类型提示 → topic 里的类型名。
        // 8 类来源里只有 4 类在 payload 里带 datasource（门架/省界/收费站抓拍 + 省界称重），
        // 服务区抓拍、计费交易、出入口流水都没有，所以必须有 topic 兜底，
        // 否则这 4 类会全部进 DLQ。
        String serviceId = firstNonEmpty(
                text(body, "service_id"),
                text(body.path("data"), "service_id"),
                hint(payload, "service_id"),
                hint(payload, "datasource"),
                hint(payload, "stateType"),
                hint(payload, "eventType"));
        if (serviceId == null) {
            serviceId = fromTopic(topic);
        }

        return new IotdaMessage(resource, event, rawEventTime, deviceId, productId,
                serviceId, topic, payload);
    }

    /**
     * 识别事件类型。
     *
     * <p>优先用 {@code service_id}（物模型服务标识，与 {@link StateType#code()} 对齐），
     * 退化时用 payload 里的 {@code datasource}（形如 {@code ZdTrails:GantryCapture}）。
     * {@link StateType#fromCode(String)} 本身兼容这两种写法。</p>
     *
     * @return 匹配的类型；识别不出返回 {@code null}（调用方进 DLQ）
     */
    public StateType resolveStateType() {
        return StateType.fromCode(serviceId);
    }

    /**
     * 解析事件时间。
     *
     * @return 事件时间；缺失或格式不认识时返回 {@code null}，由调用方用 ingestTime 兜底
     */
    public Instant resolveEventTime() {
        if (rawEventTime == null || rawEventTime.trim().isEmpty()) {
            return null;
        }
        String v = rawEventTime.trim();
        try {
            return Instant.from(IOTDA_TIME.parse(v));
        } catch (DateTimeParseException ignored) {
            // 兼容普通 ISO8601（部分规则模板会改成这个格式）
            return com.ruoyi.flink.common.time.TimeSupport.parse(v);
        }
    }

    private static String text(JsonNode node, String field) {
        if (node == null || node.isMissingNode()) {
            return null;
        }
        JsonNode v = node.get(field);
        if (v == null || v.isNull()) {
            return null;
        }
        String s = v.asText();
        return s == null || s.trim().isEmpty() ? null : s.trim();
    }

    /**
     * 拆掉「消息上报」的外层信封，取出真正的业务字段。
     *
     * <p>设备往 {@code $oc/devices/{id}/sys/messages/up} 发的是 IoTDA 规定的消息格式：</p>
     * <pre>{ "name": "...", "id": "...", "content": { ...业务字段... } }</pre>
     * <p>规则引擎转发到 AMQP 时，会把这条消息整体塞进 {@code body.content}，于是变成：</p>
     * <pre>body.content = { name, id, content: { ...业务字段... } }</pre>
     * <p>也就是业务字段实际在 {@code body.content.content}。不做这一层拆解，payload 会是
     * {@code [name, id, content]}，事件类型和主键全部取不到，整批进 DLQ。</p>
     *
     * <p>只在「外层同时带 name 或 id」时才拆，避免把业务字段里恰好叫 {@code content}
     * 的对象误当信封拆掉。</p>
     *
     * @return 内层业务对象；不是消息上报信封时返回 {@code null}，由调用方继续尝试其他结构
     */
    private static JsonNode unwrapMessageReport(JsonNode body) {
        JsonNode outer = body.path("content");
        if (!outer.isObject()) {
            return null;
        }
        if (!outer.has("name") && !outer.has("id")) {
            return null;
        }
        JsonNode inner = outer.path("content");
        return inner.isObject() && inner.size() > 0 ? inner : null;
    }

    /**
     * 忽略大小写取 payload 字段。
     *
     * <p>必须忽略大小写：省界称重上报的是 {@code dataSource}（大写 S），其余来源是
     * {@code datasource}。用精确匹配会让省界称重直接识别失败。</p>
     */
    private static String hint(Map<String, Object> payload, String key) {
        Object direct = payload.get(key);
        if (direct != null) {
            return asString(direct);
        }
        for (Map.Entry<String, Object> e : payload.entrySet()) {
            if (e.getKey() != null && e.getKey().equalsIgnoreCase(key)) {
                return asString(e.getValue());
            }
        }
        return null;
    }

    /**
     * 从 IoTDA topic 里找事件类型名。
     *
     * <p>自定义 topic 形如 {@code $oc/devices/{deviceId}/user/traffic/GantryCapture}，
     * 类型名直接出现在路径里。这是「payload 不带任何类型提示」时的最后一条识别路径，
     * 服务区抓拍、计费交易、出入口流水依赖它。</p>
     */
    private static String fromTopic(String topic) {
        if (topic == null || topic.isEmpty()) {
            return null;
        }
        for (StateType type : StateType.values()) {
            if (topic.contains(type.code())) {
                return type.code();
            }
        }
        return null;
    }

    /**
     * 从 MQTT 订阅 topic 里取设备 ID。
     *
     * <p>约定 {@code {prefix}/{deviceId}/{stateType}}，例如 {@code traffic/dev001/GantryCapture}。
     * 只有在「末段确实是已知事件类型」时才认，避免把任意三级 topic 都误判成设备报文。</p>
     */
    static String deviceIdFromTopic(String topic) {
        if (topic == null || topic.isEmpty()) {
            return null;
        }
        String[] parts = topic.split("/");
        if (parts.length < 3) {
            return null;
        }
        String last = parts[parts.length - 1];
        for (StateType type : StateType.values()) {
            if (type.code().equals(last)) {
                return parts[parts.length - 2];
            }
        }
        return null;
    }

    private static String asString(Object v) {
        return v == null ? null : String.valueOf(v);
    }

    private static String firstNonEmpty(String... values) {
        for (String v : values) {
            if (v != null && !v.trim().isEmpty()) {
                return v.trim();
            }
        }
        return null;
    }

    public String resource() {
        return resource;
    }

    public String event() {
        return event;
    }

    public String deviceId() {
        return deviceId;
    }

    public String productId() {
        return productId;
    }

    public String serviceId() {
        return serviceId;
    }

    public String topic() {
        return topic;
    }

    public Map<String, Object> payload() {
        return payload;
    }

    public String rawEventTime() {
        return rawEventTime;
    }
}
