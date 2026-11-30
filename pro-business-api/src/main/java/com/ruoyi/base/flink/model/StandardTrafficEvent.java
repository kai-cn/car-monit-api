package com.ruoyi.base.flink.model;

import lombok.Data;

import java.io.Serializable;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * 标准化交通事件：所有来源进入 Flink 聚合前的统一模型。
 *
 * <p>字段口径见设计文档：`captureTime` 为业务发生时间（epoch millis），
 * `plateKey` 为规范化分组键，`locationCode` 保留原始设备编码，
 * `locationId` 为字典解析后的设施编号。</p>
 */
@Data
public class StandardTrafficEvent implements Serializable {

    private static final long serialVersionUID = 1L;

    /** 契约版本 */
    private int schemaVersion = 1;

    /** 稳定幂等键：sourceSystem:stateType:sourceKey */
    private String eventId;

    /** 轨迹点唯一标识 */
    private String pointUuid;

    /** GantryCapture / BorderWeighingCapture / ... */
    private String stateType;

    /** IOTDA / HUAWEI_IOTDA / LEGACY / CDC */
    private String sourceSystem;

    /** 来源物理表 */
    private String sourceTable;

    /** 来源业务主键（big_id/datauuid/guid/passid...） */
    private String sourceKey;

    /** 原始车牌 */
    private String plateRaw;

    /** 规范化车牌核心 */
    private String plateCore;

    /** 车牌颜色码；null 表示无颜色后缀 */
    private Integer plateColorCode;

    /** 轨迹聚合分组键 */
    private String plateKey;

    /** 业务时间（epoch millis） */
    private long captureTime;

    /** 接入时间（epoch millis），仅用于延迟监控 */
    private long ingestTime;

    /** true=进入收费站，false=驶出，null=非进出类 */
    private Boolean direction;

    /** 原始位置编码，如 gantryip:36.103.130.67 */
    private String locationCode;

    /** 字典解析后的设施编号 */
    private String locationId;

    /** 字典是否解析成功 */
    private boolean locationResolved;

    /** 路线/路段/机构/桩号等维度，来自字典或源表 */
    private String roadCode;
    private String sectionCode;
    private String orgCode;
    private String pileNo;
    private String lon;
    private String lat;

    /** 该来源的紧凑业务字段白名单（不把宽表塞进 Flink 状态） */
    private Map<String, String> attributes = new HashMap<>();

    /** 质量标记，如 location_unresolved / plate_unparsed */
    private List<String> qualityFlags = new ArrayList<>();

    private TrafficOperation operation = TrafficOperation.UPSERT;

    /** 原始消息（仅用于 DLQ，不进入轨迹状态） */
    private String rawMessage;

    /** 轨迹点排序用的来源优先级，数字越小越靠前 */
    private int stateTypePriority;

    public void addQualityFlag(String flag) {
        if (flag != null && !qualityFlags.contains(flag)) {
            qualityFlags.add(flag);
        }
    }

    public String attribute(String key) {
        return attributes == null ? null : attributes.get(key);
    }
}
