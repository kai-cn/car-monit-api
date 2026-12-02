/*
 * @description 标准化交通事件。所有来源的流水在进入轨迹聚合前必须归一化为该模型：
 *              统一的车牌分组键、业务时间、位置编码、进出方向与唯一 ID。
 *              这样轨迹算子只面向一种数据结构，新增来源只需扩展解析器。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.model;

import com.ruoyi.flink.common.enumtype.StateType;

import java.io.Serializable;
import java.time.Instant;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;

/**
 * 标准交通事件（可序列化，作为 Flink DataStream 元素）。
 */
public class StandardEvent implements Serializable {

    private static final long serialVersionUID = 1L;

    private String eventId;
    private String pointUuid;
    private StateType stateType;
    private String sourceTable;
    private String sourceKey;
    private String plateRaw;
    private String plateCore;
    private String plateColorCode;
    private String plateKey;
    private Instant captureTime;
    private Instant ingestTime;
    private Boolean direction;
    private String locationCode;
    private String locationId;
    private Double lon;
    private Double lat;
    private String sectionCode;
    private String orgCode;
    private String pileNo;
    private Integer speed;
    private boolean valid = true;
    private String errorCode;
    private String errorMessage;
    private Set<String> qualityFlags = new HashSet<String>();
    private Map<String, Object> payload = new HashMap<String, Object>();

    /** Kafka 位点，仅用于原始归档与 DLQ 追踪，不进入轨迹点。 */
    private String kafkaTopic;
    private int kafkaPartition = -1;
    private long kafkaOffset = -1L;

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

    public StateType getStateType() {
        return stateType;
    }

    public void setStateType(StateType stateType) {
        this.stateType = stateType;
    }

    public String getSourceTable() {
        return sourceTable;
    }

    public void setSourceTable(String sourceTable) {
        this.sourceTable = sourceTable;
    }

    public String getSourceKey() {
        return sourceKey;
    }

    public void setSourceKey(String sourceKey) {
        this.sourceKey = sourceKey;
    }

    public String getPlateRaw() {
        return plateRaw;
    }

    public void setPlateRaw(String plateRaw) {
        this.plateRaw = plateRaw;
    }

    public String getPlateCore() {
        return plateCore;
    }

    public void setPlateCore(String plateCore) {
        this.plateCore = plateCore;
    }

    public String getPlateColorCode() {
        return plateColorCode;
    }

    public void setPlateColorCode(String plateColorCode) {
        this.plateColorCode = plateColorCode;
    }

    public String getPlateKey() {
        return plateKey;
    }

    public void setPlateKey(String plateKey) {
        this.plateKey = plateKey;
    }

    public Instant getCaptureTime() {
        return captureTime;
    }

    public void setCaptureTime(Instant captureTime) {
        this.captureTime = captureTime;
    }

    public Instant getIngestTime() {
        return ingestTime;
    }

    public void setIngestTime(Instant ingestTime) {
        this.ingestTime = ingestTime;
    }

    public Boolean getDirection() {
        return direction;
    }

    public void setDirection(Boolean direction) {
        this.direction = direction;
    }

    public String getLocationCode() {
        return locationCode;
    }

    public void setLocationCode(String locationCode) {
        this.locationCode = locationCode;
    }

    public String getLocationId() {
        return locationId;
    }

    public void setLocationId(String locationId) {
        this.locationId = locationId;
    }

    public Double getLon() {
        return lon;
    }

    public void setLon(Double lon) {
        this.lon = lon;
    }

    public Double getLat() {
        return lat;
    }

    public void setLat(Double lat) {
        this.lat = lat;
    }

    public String getSectionCode() {
        return sectionCode;
    }

    public void setSectionCode(String sectionCode) {
        this.sectionCode = sectionCode;
    }

    public String getOrgCode() {
        return orgCode;
    }

    public void setOrgCode(String orgCode) {
        this.orgCode = orgCode;
    }

    public String getPileNo() {
        return pileNo;
    }

    public void setPileNo(String pileNo) {
        this.pileNo = pileNo;
    }

    public Integer getSpeed() {
        return speed;
    }

    public void setSpeed(Integer speed) {
        this.speed = speed;
    }

    public boolean isValid() {
        return valid;
    }

    public void setValid(boolean valid) {
        this.valid = valid;
    }

    public String getErrorCode() {
        return errorCode;
    }

    public void setErrorCode(String errorCode) {
        this.errorCode = errorCode;
    }

    public String getErrorMessage() {
        return errorMessage;
    }

    public void setErrorMessage(String errorMessage) {
        this.errorMessage = errorMessage;
    }

    public Set<String> getQualityFlags() {
        return qualityFlags;
    }

    public void setQualityFlags(Set<String> qualityFlags) {
        this.qualityFlags = qualityFlags;
    }

    public Map<String, Object> getPayload() {
        return payload;
    }

    public void setPayload(Map<String, Object> payload) {
        this.payload = payload;
    }

    public String getKafkaTopic() {
        return kafkaTopic;
    }

    public void setKafkaTopic(String kafkaTopic) {
        this.kafkaTopic = kafkaTopic;
    }

    public int getKafkaPartition() {
        return kafkaPartition;
    }

    public void setKafkaPartition(int kafkaPartition) {
        this.kafkaPartition = kafkaPartition;
    }

    public long getKafkaOffset() {
        return kafkaOffset;
    }

    public void setKafkaOffset(long kafkaOffset) {
        this.kafkaOffset = kafkaOffset;
    }

    /** 标记事件不可用，并记录可枚举的错误码，便于 DLQ 聚合统计。 */
    public void invalidate(String code, String message) {
        this.valid = false;
        this.errorCode = code;
        this.errorMessage = message;
    }
}
