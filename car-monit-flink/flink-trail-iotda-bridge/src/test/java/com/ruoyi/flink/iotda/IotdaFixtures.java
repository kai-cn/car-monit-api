/*
 * @description 测试用 IoTDA 消息样本。payload 字段名严格照抄 flink-trail-simulator 的
 *              EventFactory，而不是照抄桥接自己的实现——这样测试才是「对上游的回归保护」，
 *              而不是「对自己的同义反复」。
 * @author workbuddy
 * @date 2026-12-14
 */
package com.ruoyi.flink.iotda;

import com.ruoyi.flink.common.util.Json;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * IoTDA 消息样本构造器。
 *
 * <h3>为什么字段名要抄 EventFactory</h3>
 * <p>桥接的输入是「设备经 IoTDA 规则引擎转发出来的原始业务字段」，其字段名由各厂商的历史
 * 系统决定，不是我们设计的。EventFactory 是项目里唯一一份「真实字段名」的权威副本
 * （它本身按现网 ODS 表的字段对齐）。样本从这里抄，桥接改了字段假设就会被测试打回。</p>
 *
 * <h3>几处容易踩的字段名差异（都已在此固化）</h3>
 * <ul>
 *   <li>省界称重：{@code plateNo}（驼峰）、{@code dataSource}（大写 S）</li>
 *   <li>服务区抓拍：{@code plateno}（全小写），且<b>没有</b> {@code datasource}</li>
 *   <li>收费流水：{@code vehicleplate} 形如 {@code 赣B21E85_0}，下划线后是颜色码</li>
 *   <li>入口流水用 {@code entollstationid}，出口流水用 {@code extollstationid}</li>
 * </ul>
 */
final class IotdaFixtures {

    /** 与真实设备一致的 deviceId 形态。 */
    static final String DEVICE_ID = "6b1ebd29cbb0cf6bb9a07e1f_dev001";
    static final String PRODUCT_ID = "6b1ebd29cbb0cf6bb9a07e1f";

    /** {@code 2026-12-14 10:00:00 +08:00} 对应的 IoTDA 事件时间（UTC）。 */
    static final String EVENT_TIME = "20261214T020000Z";

    /** 与 EVENT_TIME 等价的 {@link java.time.Instant}，供断言比较。 */
    static final java.time.Instant EVENT_INSTANT =
            java.time.Instant.parse("2026-12-14T02:00:00Z");

    private IotdaFixtures() {
    }

    // ------------------------------------------------------------------
    // 8 类事件的 payload
    // ------------------------------------------------------------------

    /** 门架抓拍：有 datasource、gantrycode、datauuid。 */
    static Map<String, Object> gantryCapture() {
        Map<String, Object> p = new LinkedHashMap<String, Object>();
        p.put("big_id", "9001");
        p.put("datasource", "ZdTrails:GantryCapture");
        p.put("cameratype", "GantryHuawei");
        p.put("deviceid", "G000135001000100010TAG81");
        p.put("gantrycode", "G000135001000100010");
        p.put("direction", 0);
        p.put("deviceip", "10.1.1.1");
        p.put("snapshottime", "2026-12-14 10:00:00");
        p.put("platenumber", "赣B21E85");
        p.put("platecolorcode", "0");
        p.put("datauuid", "uuid-gantry-0001");
        return p;
    }

    /** 省界抓拍：主键是 guid 而不是 datauuid；方向字段叫 headdrivingdirectioncode。 */
    static Map<String, Object> provCapture() {
        Map<String, Object> p = new LinkedHashMap<String, Object>();
        p.put("big_id", "9002");
        p.put("datasource", "ZdTrails:ProvCapture");
        p.put("gantryid", "G000135001000100010");
        p.put("deviceip", "10.1.1.1");
        p.put("headcapturetime", "2026-12-14 10:05:00");
        p.put("headdrivingdirectioncode", 1);
        p.put("platenumber", "赣B21E85");
        p.put("platecolorcode", "0");
        p.put("guid", "uuid-prov-0001");
        p.put("datauuid", "uuid-prov-0001-inner");
        return p;
    }

    /**
     * 省界称重：<b>没有门架编码</b>，只有省界名称与 deviceip；车牌字段是驼峰 plateNo；
     * 类型提示字段是大写 S 的 dataSource。
     */
    static Map<String, Object> borderWeighing() {
        Map<String, Object> p = new LinkedHashMap<String, Object>();
        p.put("dataSource", "ZdTrails:BorderWeighing");
        p.put("dataType", "weigh");
        p.put("plateNo", "赣B21E85");
        p.put("plateColorCode", "0");
        p.put("location", "赣粤省界");
        p.put("deviceip", "10.2.2.2");
        p.put("checkTime", "2026-12-14 10:10:00");
        p.put("vehicleWeight", 18000);
        p.put("datauuid", "uuid-border-0001");
        return p;
    }

    /** 收费站抓拍：tollcode + maindirection。 */
    static Map<String, Object> stationCapture() {
        Map<String, Object> p = new LinkedHashMap<String, Object>();
        p.put("big_id", "9004");
        p.put("datasource", "ZdTrails:StationCapture");
        p.put("tollcode", "S0001350010010");
        p.put("deviceip", "10.4.4.4");
        p.put("snapshottime", "2026-12-14 10:15:00");
        p.put("platenumber", "赣B21E85");
        p.put("platecolorcode", "0");
        p.put("maindirection", "1");
        p.put("datauuid", "uuid-station-0001");
        return p;
    }

    /**
     * 服务区抓拍：<b>完全没有 datasource</b>，只有 servicename 与 ipaddress。
     * 类型只能靠 topic 识别——这正是桥接必须支持 topic 兜底的原因。
     */
    static Map<String, Object> serviceAreaCapture() {
        Map<String, Object> p = new LinkedHashMap<String, Object>();
        p.put("big_id", "9005");
        p.put("datauuid", "uuid-sa-0001");
        p.put("plateno", "赣B21E85");
        p.put("servicename", "赣州服务区");
        p.put("ipaddress", "10.3.3.3");
        p.put("crosstime", "2026-12-14 10:20:00");
        p.put("directionname", "上行");
        p.put("devicename", "赣州服务区卡口");
        return p;
    }

    /** 计费交易：车牌形如 赣B21E85_0；<b>没有 datasource</b>。 */
    static Map<String, Object> feeRecord() {
        Map<String, Object> p = new LinkedHashMap<String, Object>();
        p.put("big_id", "9006");
        p.put("gantryid", "G000135001000100010");
        p.put("gantryhex", "0A01");
        p.put("transtime", "2026-12-14 10:25:00");
        p.put("vehicleplate", "赣B21E85_0");
        p.put("entime", "2026-12-14 09:00:00");
        p.put("entollstationhex", "S0001350010010");
        p.put("fee", 12);
        return p;
    }

    /** 入口流水：主键 id，车牌字段 identifyvehicleid，站点字段 entollstationid。 */
    static Map<String, Object> feeStationEnter() {
        Map<String, Object> p = new LinkedHashMap<String, Object>();
        p.put("big_id", "9007");
        p.put("id", "E9007");
        p.put("entime", "2026-12-14 09:00:00");
        p.put("entollstationid", "S0001350010010");
        p.put("entollstationname", "赣州北");
        p.put("identifyvehicleid", "赣B21E85");
        p.put("envehicleid", "赣B21E85");
        return p;
    }

    /**
     * 出口流水：主键 id，车牌字段 envehicleid。
     * 同时带入口站 entollstationid 与出口站 extollstationid——必须取出口站。
     */
    static Map<String, Object> feeStationExit() {
        Map<String, Object> p = new LinkedHashMap<String, Object>();
        p.put("big_id", "9008");
        p.put("id", "X9008");
        p.put("entime", "2026-12-14 09:00:00");
        p.put("entollstationid", "S0001350010010");
        p.put("entollstationhex", "S0001350010010");
        p.put("extime", "2026-12-14 11:30:00");
        p.put("extollstationid", "S0001350020020");
        p.put("extollstationname", "赣州南");
        p.put("envehicleid", "赣B21E85");
        p.put("identifyvehicleid", "赣B21E85");
        return p;
    }

    // ------------------------------------------------------------------
    // IoTDA 外壳
    // ------------------------------------------------------------------

    /**
     * 「消息上报」形态，topic 里带类型名。
     *
     * <p>topic 形如 {@code $oc/devices/{id}/user/traffic/{Type}}，类型名落在路径里，
     * 这是没有 datasource 的那 4 类来源的识别依据。</p>
     */
    static String messageReport(Map<String, Object> payload, String typeName) {
        return messageReportWithTopic(payload,
                "$oc/devices/" + DEVICE_ID + "/user/traffic/" + typeName, EVENT_TIME);
    }

    /** 「消息上报」形态，可指定任意 topic 与事件时间（用于构造负向/边界样本）。 */
    static String messageReportWithTopic(Map<String, Object> payload, String topic,
                                         String eventTime) {
        Map<String, Object> body = new LinkedHashMap<String, Object>();
        body.put("topic", topic);
        body.put("content", payload);
        return wrap("device.message", eventTime, body);
    }

    /** 「属性上报」形态：body.service_id + body.data.properties。 */
    static String propertyReport(String serviceId, Map<String, Object> properties,
                                 String eventTime) {
        Map<String, Object> data = new LinkedHashMap<String, Object>();
        data.put("properties", properties);
        data.put("event_time", eventTime);

        Map<String, Object> body = new LinkedHashMap<String, Object>();
        body.put("service_id", serviceId);
        body.put("data", data);
        return wrap("device.property", eventTime, body);
    }

    private static String wrap(String resource, String eventTime, Map<String, Object> body) {
        Map<String, Object> header = new LinkedHashMap<String, Object>();
        header.put("device_id", DEVICE_ID);
        header.put("product_id", PRODUCT_ID);
        header.put("app_id", "app-0001");
        header.put("node_id", "node-0001");
        header.put("gateway_id", DEVICE_ID);

        Map<String, Object> notify = new LinkedHashMap<String, Object>();
        notify.put("header", header);
        notify.put("body", body);

        Map<String, Object> root = new LinkedHashMap<String, Object>();
        root.put("resource", resource);
        root.put("event", "report");
        root.put("event_time", eventTime);
        root.put("notify_data", notify);
        return Json.write(root);
    }

    // ------------------------------------------------------------------
    // 真实链路报文
    // ------------------------------------------------------------------

    /**
     * 复刻**真实 IoTDA 转发报文**（从实际 AMQP 队列抓取后脱敏，结构逐字段对齐）。
     *
     * <h3>与上面几个构造器的关键差异</h3>
     * <p>设备往 {@code sys/messages/up} 发的是 IoTDA 规定的消息格式
     * {@code {name, id, content}}，规则引擎转发到 AMQP 时会把这条消息<b>整体</b>塞进
     * {@code body.content}，于是业务字段落到 {@code body.content.content}——比模拟器
     * 自己编的样本多一层。</p>
     *
     * <p>这一层如果没拆，payload 会是 {@code [name, id, content]}，事件类型与主键全取不到。
     * 单元测试当时全绿，是因为样本只按「body.content 就是业务字段」这一种结构写；
     * 真实链路一跑才暴露。所以这个构造器存在的意义就是把真实结构固化进测试。</p>
     */
    static String realForwardedMessageReport(Map<String, Object> payload, String typeName) {
        Map<String, Object> inner = new LinkedHashMap<String, Object>(payload);
        // 模拟器 / 规则模板注入的类型提示
        inner.put("service_id", typeName);

        // 设备侧发出的 IoTDA 消息格式
        Map<String, Object> message = new LinkedHashMap<String, Object>();
        message.put("name", typeName);
        message.put("id", String.valueOf(payload.get("datauuid")));
        message.put("content", inner);

        // 规则引擎转发到 AMQP 的 body
        Map<String, Object> body = new LinkedHashMap<String, Object>();
        body.put("topic", "$oc/devices/" + DEVICE_ID + "/sys/messages/up");
        body.put("content", message);

        Map<String, Object> header = new LinkedHashMap<String, Object>();
        header.put("app_id", "app-0001");
        header.put("device_id", DEVICE_ID);
        header.put("node_id", "dev001");
        header.put("product_id", PRODUCT_ID);
        header.put("gateway_id", DEVICE_ID);

        Map<String, Object> notify = new LinkedHashMap<String, Object>();
        notify.put("header", header);
        notify.put("body", body);

        // 真实报文比我们构造的多两个顶层字段，解析必须容忍
        Map<String, Object> root = new LinkedHashMap<String, Object>();
        root.put("resource", "device.message");
        root.put("event", "report");
        root.put("event_time", EVENT_TIME);
        root.put("event_time_ms", "2026-12-14T00:37:17.658Z");
        root.put("request_id", "2b81dcb4-15f9-42df-804f-c710fcd41d1d");
        root.put("notify_data", notify);
        return Json.write(root);
    }
}
