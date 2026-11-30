package com.ruoyi.simulator.network;

import java.io.Serializable;

/**
 * 无向路网边，权重为公里数。
 */
public class HighwayEdge implements Serializable {

    private static final long serialVersionUID = 1L;

    private final String from;
    private final String to;
    private final double distanceKm;

    public HighwayEdge(String from, String to, double distanceKm) {
        this.from = from;
        this.to = to;
        this.distanceKm = distanceKm;
    }

    public String getFrom() {
        return from;
    }

    public String getTo() {
        return to;
    }

    public double getDistanceKm() {
        return distanceKm;
    }

    @Override
    public String toString() {
        return from + "->" + to + " " + String.format("%.1fkm", distanceKm);
    }
}
