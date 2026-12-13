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
    private final List<TripPoint> points = new ArrayList<TripPoint>(64);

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

    /**
     * 整体平移行程时间。
     * <p>用途：同一块车牌不可能同时跑两趟。模拟器按速率发车时会为随机车辆生成「过去 10 分钟内」
     * 的行程，车速快/池子小时同一车牌会拿到多条时间重叠的行程；聚合后表现为「同车 10 秒瞬移 3.6 km」
     * （校验项「相邻点速度物理可达」会直接判失败）。发现冲突时把整趟平移到该车空闲之后，
     * 比「丢弃这趟」更保吞吐，也不会把行程时间改到未来之外太多。</p>
     */
    public void shiftSeconds(long seconds) {
        // 负数是「整体前移」，用于把落在未来的行程拉回模拟时钟之前；
        // 早期这里写成 seconds <= 0 直接返回，负数平移被静默吞掉，
        // 导致 eventTime 超前平台时钟、归档作业按 DQ-004 拒收（实测单轮 89%）。
        if (seconds == 0) {
            return;
        }
        java.time.Duration delta = java.time.Duration.ofSeconds(seconds);
        if (entryTime != null) {
            entryTime = entryTime.plus(delta);
        }
        if (exitTime != null) {
            exitTime = exitTime.plus(delta);
        }
        for (TripPoint point : points) {
            if (point.getTime() != null) {
                point.setTime(point.getTime().plus(delta));
            }
        }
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
