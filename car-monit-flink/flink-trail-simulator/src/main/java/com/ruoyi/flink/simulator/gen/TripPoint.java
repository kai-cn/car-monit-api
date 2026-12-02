/*
 * @description 一次行程中的候选断面点。生成器先规划「车辆从哪个站进、经过哪些门架、从哪个站出」，
 *              再按真实抓拍率抽样决定哪些点真正产生流水——这是轨迹出现合理缺失点的来源，
 *              也是验证 Flink 拼接能力（而不是只拼接完美序列）的关键。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.simulator.gen;

import com.ruoyi.flink.common.network.RoadNetwork;

import java.io.Serializable;
import java.time.Instant;

/**
 * 行程候选点。
 */
public class TripPoint implements Serializable {

    private static final long serialVersionUID = 1L;

    public enum Kind {
        GANTRY, BORDER, TOLL_ENTRY, TOLL_EXIT, SERVICE
    }

    private Kind kind;
    private RoadNetwork.Gantry gantry;
    private RoadNetwork.TollStation toll;
    private RoadNetwork.ServiceArea service;
    private Instant time;
    private boolean captured = true;
    private int speedKmh;
    private int lane = 1;
    private double mileageKm;

    public static TripPoint gantry(RoadNetwork.Gantry gantry, Instant time, int speedKmh, double mileageKm) {
        TripPoint p = new TripPoint();
        p.kind = gantry.isBorder() ? Kind.BORDER : Kind.GANTRY;
        p.gantry = gantry;
        p.time = time;
        p.speedKmh = speedKmh;
        p.mileageKm = mileageKm;
        return p;
    }

    public static TripPoint toll(RoadNetwork.TollStation toll, Instant time, boolean entry) {
        TripPoint p = new TripPoint();
        p.kind = entry ? Kind.TOLL_ENTRY : Kind.TOLL_EXIT;
        p.toll = toll;
        p.time = time;
        p.mileageKm = toll.getMileageKm();
        return p;
    }

    public static TripPoint service(RoadNetwork.ServiceArea service, Instant time, double mileageKm) {
        TripPoint p = new TripPoint();
        p.kind = Kind.SERVICE;
        p.service = service;
        p.time = time;
        p.mileageKm = mileageKm;
        return p;
    }

    public Kind getKind() {
        return kind;
    }

    public RoadNetwork.Gantry getGantry() {
        return gantry;
    }

    public RoadNetwork.TollStation getToll() {
        return toll;
    }

    public RoadNetwork.ServiceArea getService() {
        return service;
    }

    public Instant getTime() {
        return time;
    }

    public void setTime(Instant time) {
        this.time = time;
    }

    public boolean isCaptured() {
        return captured;
    }

    public void setCaptured(boolean captured) {
        this.captured = captured;
    }

    public int getSpeedKmh() {
        return speedKmh;
    }

    public void setSpeedKmh(int speedKmh) {
        this.speedKmh = speedKmh;
    }

    public int getLane() {
        return lane;
    }

    public void setLane(int lane) {
        this.lane = lane;
    }

    public double getMileageKm() {
        return mileageKm;
    }

    public void setMileageKm(double mileageKm) {
        this.mileageKm = mileageKm;
    }
}
