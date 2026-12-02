/*
 * @description 轨迹点模型。字段集合严格对齐现网 zdata_trail_fitting.trailpoints 样本：
 *              每个数组元素是一条紧凑 JSON，必须同时包含「时间、来源、车牌、位置编码、经纬度」，
 *              否则下游地图绘制与逃费分析无法工作。设计文档 v2 的 TrailPoint 缺少经纬度，
 *              本实现补齐 lon/lat/sectionCode/orgCode/pileNo，详见架构评审文档。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.model;

import com.ruoyi.flink.common.enumtype.StateType;

import java.io.Serializable;
import java.time.Instant;

/**
 * 单个轨迹点（可序列化，随 Flink keyed state 持久化）。
 */
public class TrailPoint implements Serializable {

    private static final long serialVersionUID = 1L;

    private String pointUuid;
    private StateType stateType;
    private String plateNumber;
    private Instant captureTime;
    /** true=收费站进入，false=驶出，null=非进出类。 */
    private Boolean direction;
    private String locationCode;
    private String locationId;
    private String sectionCode;
    private String orgCode;
    private String pileNo;
    private Double lon;
    private Double lat;
    /** 抓拍瞬时速度（km/h），称重/收费流水可能为空。 */
    private Integer speed;

    public TrailPoint copy() {
        TrailPoint p = new TrailPoint();
        p.pointUuid = pointUuid;
        p.stateType = stateType;
        p.plateNumber = plateNumber;
        p.captureTime = captureTime;
        p.direction = direction;
        p.locationCode = locationCode;
        p.locationId = locationId;
        p.sectionCode = sectionCode;
        p.orgCode = orgCode;
        p.pileNo = pileNo;
        p.lon = lon;
        p.lat = lat;
        p.speed = speed;
        return p;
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

    public String getPlateNumber() {
        return plateNumber;
    }

    public void setPlateNumber(String plateNumber) {
        this.plateNumber = plateNumber;
    }

    public Instant getCaptureTime() {
        return captureTime;
    }

    public void setCaptureTime(Instant captureTime) {
        this.captureTime = captureTime;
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

    public Integer getSpeed() {
        return speed;
    }

    public void setSpeed(Integer speed) {
        this.speed = speed;
    }
}
