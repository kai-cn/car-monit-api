/*
 * @description 行程入口/出口信息。zdata_trail_fitting 的入口列（en 前缀）与出口列（ex 前缀）全部来自这里，
 *              它既可能来自收费站进出流水，也可能来自卡口流水里携带的入口快照，
 *              需要统一承载、按「信息完整度」择优覆盖。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.model;

import java.io.Serializable;
import java.time.Instant;

/**
 * 入口或出口信息。
 */
public class EnterExitInfo implements Serializable {

    private static final long serialVersionUID = 1L;

    private Instant time;
    private String stationId;
    private String stationName;
    private String laneId;
    private Integer vehicleClass;
    private String vehicleId;
    private Integer vehicleType;
    private Integer weight;
    private Integer axleCount;
    /** 该信息来自哪个来源，便于排查冲突。 */
    private String sourceStateType;
    /** 信息完整度评分，冲突时保留评分更高的版本。 */
    private int completeness;

    public EnterExitInfo copy() {
        EnterExitInfo info = new EnterExitInfo();
        info.time = time;
        info.stationId = stationId;
        info.stationName = stationName;
        info.laneId = laneId;
        info.vehicleClass = vehicleClass;
        info.vehicleId = vehicleId;
        info.vehicleType = vehicleType;
        info.weight = weight;
        info.axleCount = axleCount;
        info.sourceStateType = sourceStateType;
        info.completeness = completeness;
        return info;
    }

    /** 计算完整度：时间与站点是硬条件，其余字段按存在性加权。 */
    public int score() {
        int score = 0;
        if (time != null) {
            score += 4;
        }
        if (stationId != null && !stationId.isEmpty()) {
            score += 4;
        }
        if (stationName != null && !stationName.isEmpty()) {
            score += 1;
        }
        if (laneId != null && !laneId.isEmpty()) {
            score += 1;
        }
        if (vehicleId != null && !vehicleId.isEmpty()) {
            score += 2;
        }
        if (vehicleClass != null) {
            score += 1;
        }
        if (vehicleType != null) {
            score += 1;
        }
        if (weight != null && weight > 0) {
            score += 1;
        }
        if (axleCount != null && axleCount > 0) {
            score += 1;
        }
        this.completeness = score;
        return score;
    }

    public Instant getTime() {
        return time;
    }

    public void setTime(Instant time) {
        this.time = time;
    }

    public String getStationId() {
        return stationId;
    }

    public void setStationId(String stationId) {
        this.stationId = stationId;
    }

    public String getStationName() {
        return stationName;
    }

    public void setStationName(String stationName) {
        this.stationName = stationName;
    }

    public String getLaneId() {
        return laneId;
    }

    public void setLaneId(String laneId) {
        this.laneId = laneId;
    }

    public Integer getVehicleClass() {
        return vehicleClass;
    }

    public void setVehicleClass(Integer vehicleClass) {
        this.vehicleClass = vehicleClass;
    }

    public String getVehicleId() {
        return vehicleId;
    }

    public void setVehicleId(String vehicleId) {
        this.vehicleId = vehicleId;
    }

    public Integer getVehicleType() {
        return vehicleType;
    }

    public void setVehicleType(Integer vehicleType) {
        this.vehicleType = vehicleType;
    }

    public Integer getWeight() {
        return weight;
    }

    public void setWeight(Integer weight) {
        this.weight = weight;
    }

    public Integer getAxleCount() {
        return axleCount;
    }

    public void setAxleCount(Integer axleCount) {
        this.axleCount = axleCount;
    }

    public String getSourceStateType() {
        return sourceStateType;
    }

    public void setSourceStateType(String sourceStateType) {
        this.sourceStateType = sourceStateType;
    }

    public int getCompleteness() {
        return completeness;
    }

    public void setCompleteness(int completeness) {
        this.completeness = completeness;
    }
}
