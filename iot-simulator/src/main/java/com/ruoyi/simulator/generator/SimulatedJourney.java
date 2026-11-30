package com.ruoyi.simulator.generator;

import com.ruoyi.simulator.network.HighwayNode;

import java.io.Serializable;
import java.util.ArrayList;
import java.util.List;

/**
 * 一次完整行程：车牌、入口/出口、门架顺序、全部流水。
 */
public class SimulatedJourney implements Serializable {

    private static final long serialVersionUID = 1L;

    private final String plate;
    private final HighwayNode entryStation;
    private final HighwayNode exitStation;
    private final long startTime;
    private final long endTime;
    private final double totalKm;
    private final List<HighwayNode> gantries = new ArrayList<>();
    private final List<SimulatedEvent> events = new ArrayList<>();
    /** 与 events 一一对应的“沿路网累计公里数”，用于校验转弯/互通处的真实速度 */
    private final List<Double> eventCumulativeKm = new ArrayList<>();

    public SimulatedJourney(String plate, HighwayNode entryStation, HighwayNode exitStation,
                            long startTime, long endTime, double totalKm) {
        this.plate = plate;
        this.entryStation = entryStation;
        this.exitStation = exitStation;
        this.startTime = startTime;
        this.endTime = endTime;
        this.totalKm = totalKm;
    }

    public String getPlate() {
        return plate;
    }

    public HighwayNode getEntryStation() {
        return entryStation;
    }

    public HighwayNode getExitStation() {
        return exitStation;
    }

    public long getStartTime() {
        return startTime;
    }

    public long getEndTime() {
        return endTime;
    }

    public double getTotalKm() {
        return totalKm;
    }

    public List<HighwayNode> getGantries() {
        return gantries;
    }

    public List<SimulatedEvent> getEvents() {
        return events;
    }

    public List<Double> getEventCumulativeKm() {
        return eventCumulativeKm;
    }

    public int expectedPointCount() {
        return 2 + gantries.size() * 2;
    }

    public List<String> expectedCodes() {
        List<String> codes = new ArrayList<>();
        codes.add(entryStation.getCode());
        for (HighwayNode gantry : gantries) {
            codes.add(gantry.getCode());
            codes.add(gantry.getCode());
        }
        codes.add(exitStation.getCode());
        return codes;
    }
}
