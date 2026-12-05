/*
 * @description 行程计划。描述一次完整的高速通行：车辆、路线、方向、出入口、途经断面与时间轴。
 *              轨迹生成、原始流水生成、批量历史数据生成都消费同一份计划，
 *              保证「同一次行程」在 7 张流水表里的时间、地点、车型完全自洽。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.simulator.gen;

import com.ruoyi.flink.common.network.RoadNetwork;

import java.io.Serializable;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;

/**
 * 行程计划。
 */
public class TripPlan implements Serializable {

    private static final long serialVersionUID = 1L;

    private VehicleProfile vehicle;
    private RoadNetwork.Road road;
    private int direction;
    private RoadNetwork.TollStation entryToll;
    private RoadNetwork.TollStation exitToll;
    private Instant entryTime;
    private Instant exitTime;
    private double distanceKm;
    private double feeYuan;
    private final List<TripPoint> points = new ArrayList<TripPoint>();

    /**
     * 行程随机盐。轨迹点 UUID 由「车牌 + 时刻 + 类型」确定性生成，
     * 同一辆车在同一秒进入同一收费站的两个行程会得到相同 UUID → 相同 cid。
     * 加入每趟唯一的盐后，cid 在 1000 万级数据集里保持唯一（实测修复前 6 对碰撞）。
     */
    private long salt;

    public long getSalt() {
        return salt;
    }

    public void setSalt(long salt) {
        this.salt = salt;
    }

    public VehicleProfile getVehicle() {
        return vehicle;
    }

    public void setVehicle(VehicleProfile vehicle) {
        this.vehicle = vehicle;
    }

    public RoadNetwork.Road getRoad() {
        return road;
    }

    public void setRoad(RoadNetwork.Road road) {
        this.road = road;
    }

    public int getDirection() {
        return direction;
    }

    public void setDirection(int direction) {
        this.direction = direction;
    }

    public RoadNetwork.TollStation getEntryToll() {
        return entryToll;
    }

    public void setEntryToll(RoadNetwork.TollStation entryToll) {
        this.entryToll = entryToll;
    }

    public RoadNetwork.TollStation getExitToll() {
        return exitToll;
    }

    public void setExitToll(RoadNetwork.TollStation exitToll) {
        this.exitToll = exitToll;
    }

    public Instant getEntryTime() {
        return entryTime;
    }

    public void setEntryTime(Instant entryTime) {
        this.entryTime = entryTime;
    }

    public Instant getExitTime() {
        return exitTime;
    }

    public void setExitTime(Instant exitTime) {
        this.exitTime = exitTime;
    }

    public double getDistanceKm() {
        return distanceKm;
    }

    public void setDistanceKm(double distanceKm) {
        this.distanceKm = distanceKm;
    }

    public double getFeeYuan() {
        return feeYuan;
    }

    public void setFeeYuan(double feeYuan) {
        this.feeYuan = feeYuan;
    }

    public List<TripPoint> getPoints() {
        return points;
    }
}
