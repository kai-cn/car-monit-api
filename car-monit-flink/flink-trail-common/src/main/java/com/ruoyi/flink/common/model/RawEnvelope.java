/*
 * @description Kafka 原始消息信封。IoTDA 规则引擎把不同厂商设备的数据统一转发到 Kafka，
 *              但现网同时存在两种信封：设计稿约定的标准信封与历史遗留的 {operationType,data}。
 *              本模型只描述「标准信封」，遗留信封由解析器适配后映射到同一模型。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.model;

import com.fasterxml.jackson.annotation.JsonIgnoreProperties;
import com.fasterxml.jackson.annotation.JsonProperty;

import java.io.Serializable;
import java.util.Map;

/**
 * 原始事件信封（Kafka value 反序列化目标）。
 */
@JsonIgnoreProperties(ignoreUnknown = true)
public class RawEnvelope implements Serializable {

    private static final long serialVersionUID = 1L;

    @JsonProperty("schemaVersion")
    private Integer schemaVersion;

    @JsonProperty("eventId")
    private String eventId;

    @JsonProperty("pointUuid")
    private String pointUuid;

    @JsonProperty("stateType")
    private String stateType;

    @JsonProperty("sourceSystem")
    private String sourceSystem;

    @JsonProperty("deviceId")
    private String deviceId;

    @JsonProperty("eventTime")
    private String eventTime;

    @JsonProperty("ingestTime")
    private String ingestTime;

    @JsonProperty("plateRaw")
    private String plateRaw;

    @JsonProperty("locationCode")
    private String locationCode;

    @JsonProperty("direction")
    private Boolean direction;

    @JsonProperty("sourceKey")
    private String sourceKey;

    @JsonProperty("payload")
    private Map<String, Object> payload;

    /** 遗留信封字段：INSERT/UPDATE/DELETE。 */
    @JsonProperty("operationType")
    private String operationType;

    public Integer getSchemaVersion() {
        return schemaVersion;
    }

    public void setSchemaVersion(Integer schemaVersion) {
        this.schemaVersion = schemaVersion;
    }

    public String getEventId() {
        return eventId;
    }

    public void setEventId(String eventId) {
        this.eventId = eventId;
    }

    public String getPointUuid() {
        return pointUuid;
    }

    public void setPointUuid(String pointUuid) {
        this.pointUuid = pointUuid;
    }

    public String getStateType() {
        return stateType;
    }

    public void setStateType(String stateType) {
        this.stateType = stateType;
    }

    public String getSourceSystem() {
        return sourceSystem;
    }

    public void setSourceSystem(String sourceSystem) {
        this.sourceSystem = sourceSystem;
    }

    public String getDeviceId() {
        return deviceId;
    }

    public void setDeviceId(String deviceId) {
        this.deviceId = deviceId;
    }

    public String getEventTime() {
        return eventTime;
    }

    public void setEventTime(String eventTime) {
        this.eventTime = eventTime;
    }

    public String getIngestTime() {
        return ingestTime;
    }

    public void setIngestTime(String ingestTime) {
        this.ingestTime = ingestTime;
    }

    public String getPlateRaw() {
        return plateRaw;
    }

    public void setPlateRaw(String plateRaw) {
        this.plateRaw = plateRaw;
    }

    public String getLocationCode() {
        return locationCode;
    }

    public void setLocationCode(String locationCode) {
        this.locationCode = locationCode;
    }

    public Boolean getDirection() {
        return direction;
    }

    public void setDirection(Boolean direction) {
        this.direction = direction;
    }

    public String getSourceKey() {
        return sourceKey;
    }

    public void setSourceKey(String sourceKey) {
        this.sourceKey = sourceKey;
    }

    public Map<String, Object> getPayload() {
        return payload;
    }

    public void setPayload(Map<String, Object> payload) {
        this.payload = payload;
    }

    public String getOperationType() {
        return operationType;
    }

    public void setOperationType(String operationType) {
        this.operationType = operationType;
    }
}
