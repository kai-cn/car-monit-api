package com.ruoyi.simulator.generator;

import java.io.Serializable;

/**
 * 模拟产生的单条流水。
 */
public class SimulatedEvent implements Serializable {

    private static final long serialVersionUID = 1L;

    private final String stateType;
    private final long captureTime;
    private final String nodeCode;
    private final String nodeName;
    private final double lon;
    private final double lat;
    private final String json;

    public SimulatedEvent(String stateType, long captureTime, String nodeCode, String nodeName,
                          double lon, double lat, String json) {
        this.stateType = stateType;
        this.captureTime = captureTime;
        this.nodeCode = nodeCode;
        this.nodeName = nodeName;
        this.lon = lon;
        this.lat = lat;
        this.json = json;
    }

    public String getStateType() {
        return stateType;
    }

    public long getCaptureTime() {
        return captureTime;
    }

    public String getNodeCode() {
        return nodeCode;
    }

    public String getNodeName() {
        return nodeName;
    }

    public double getLon() {
        return lon;
    }

    public double getLat() {
        return lat;
    }

    public String getJson() {
        return json;
    }
}
