/*
 * @description 模拟事件载体。它是「一条 Kafka 消息」的内存形态：来源类型、业务时间、车牌、
 *              位置编码、原始 payload。生产者只负责序列化与发送，字段语义全部在此固化。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.simulator.gen;

import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.jdbc.Payload;

import java.io.Serializable;
import java.time.Instant;
import java.util.Map;

/**
 * 待发送的模拟流水事件。
 */
public class SimEvent implements Serializable {

    private static final long serialVersionUID = 1L;

    private StateType stateType;
    private String sourceKey;
    private String pointUuid;
    private Instant captureTime;
    private Instant ingestTime;
    private String plateRaw;
    private String plateKey;
    private String locationCode;
    private Boolean direction;
    private Payload payload;

    public StateType getStateType() {
        return stateType;
    }

    public void setStateType(StateType stateType) {
        this.stateType = stateType;
    }

    public String getSourceKey() {
        return sourceKey;
    }

    public void setSourceKey(String sourceKey) {
        this.sourceKey = sourceKey;
    }

    public String getPointUuid() {
        return pointUuid;
    }

    public void setPointUuid(String pointUuid) {
        this.pointUuid = pointUuid;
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

    public String getPlateRaw() {
        return plateRaw;
    }

    public void setPlateRaw(String plateRaw) {
        this.plateRaw = plateRaw;
    }

    public String getPlateKey() {
        return plateKey;
    }

    public void setPlateKey(String plateKey) {
        this.plateKey = plateKey;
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

    /**
     * 返回 Map 视图：Kafka 生产端直接 JSON 序列化，Flink 侧消费同一份契约。
     * 造数批量写入时走 {@link Payload#getSlot(int)} 的数组快路径，不经过 Map。
     */
    public Map<String, Object> getPayload() {
        return payload;
    }

    public Payload getPayloadArray() {
        return payload;
    }

    public void setPayload(Payload payload) {
        this.payload = payload;
    }
}
