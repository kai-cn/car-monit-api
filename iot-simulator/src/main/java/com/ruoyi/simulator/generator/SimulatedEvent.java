package com.ruoyi.simulator.generator;

/** 单条待发送事件。 */
public class SimulatedEvent {

    private final String plate;
    private final String stateType;
    private final long captureTime;
    private final String json;

    public SimulatedEvent(String plate, String stateType, long captureTime, String json) {
        this.plate = plate;
        this.stateType = stateType;
        this.captureTime = captureTime;
        this.json = json;
    }

    public String getPlate() {
        return plate;
    }

    public String getStateType() {
        return stateType;
    }

    public long getCaptureTime() {
        return captureTime;
    }

    public String getJson() {
        return json;
    }

    @Override
    public String toString() {
        return "SimulatedEvent{" + "plate='" + plate + '\'' + ", stateType='" + stateType + '\''
                + ", captureTime=" + captureTime + '}';
    }
}
