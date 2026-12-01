package com.ruoyi.simulator.generator;

import java.util.List;

/** 一次完整行程：入口 -> 门架 -> 出口，以及轨迹校验所需的元数据。 */
public class SimulatedJourney {

    private final String plate;
    private final long startTime;
    private final long endTime;
    private final double totalKm;
    private final List<SimulatedEvent> events;
    private final List<Double> eventCumulativeKm;
    private final List<String> expectedCodes;

    public SimulatedJourney(String plate, long startTime, long endTime, double totalKm,
                            List<SimulatedEvent> events, List<Double> eventCumulativeKm,
                            List<String> expectedCodes) {
        this.plate = plate;
        this.startTime = startTime;
        this.endTime = endTime;
        this.totalKm = totalKm;
        this.events = events;
        this.eventCumulativeKm = eventCumulativeKm;
        this.expectedCodes = expectedCodes;
    }

    public String getPlate() {
        return plate;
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

    public List<SimulatedEvent> getEvents() {
        return events;
    }

    public List<Double> getEventCumulativeKm() {
        return eventCumulativeKm;
    }

    public List<String> expectedCodes() {
        return expectedCodes;
    }

    public List<String> getExpectedCodes() {
        return expectedCodes;
    }

    /** 事件数量，即 Flink 侧期望的轨迹点数（2 + 2 * 门架数）。 */
    public int expectedPointCount() {
        return events.size();
    }

    public int getExpectedPointCount() {
        return events.size();
    }
}
