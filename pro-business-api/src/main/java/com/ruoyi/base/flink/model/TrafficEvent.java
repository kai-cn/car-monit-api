package com.ruoyi.base.flink.model;

import lombok.AllArgsConstructor;
import lombok.Data;
import lombok.NoArgsConstructor;

import java.io.Serializable;

/** 标准化后的单条流水事件。 */
@Data
@NoArgsConstructor
@AllArgsConstructor
public class TrafficEvent implements Serializable {

    private static final long serialVersionUID = 1L;

    /** 来源事件唯一 ID，用于幂等去重。 */
    private String pointUuid;
    /** 原始车牌。 */
    private String plateRaw;
    /** 归一化车牌（大写、去空格）。 */
    private String plateKey;
    /** FeeStationEnter / GantryCapture / FeeRecord / FeeStationExit。 */
    private String stateType;
    /** 事件时间（epoch millis）。 */
    private long captureTime;
    /** 原始位置编码，例如 gantryip:36.1.1.1 / gantry:G002 / station:T001。 */
    private String locationCode;
    private String sourceSystem;
    private String sourceKey;
    /** 原始业务字段 JSON，用于轨迹点富集。 */
    private String payloadJson;
    private String rawJson;

    public String fingerprint() {
        return pointUuid + "|" + stateType + "|" + captureTime + "|" + locationCode
                + "|" + (payloadJson == null ? "" : payloadJson);
    }
}
