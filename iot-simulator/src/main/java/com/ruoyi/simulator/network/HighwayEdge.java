package com.ruoyi.simulator.network;

/** 有向路网边，双向邻接由 {@link HighwayNetwork} 维护。 */
public class HighwayEdge {

    private String from;
    private String to;
    private double km;

    public HighwayEdge() {
    }

    public HighwayEdge(String from, String to, double km) {
        this.from = from;
        this.to = to;
        this.km = km;
    }

    public String getFrom() {
        return from;
    }

    public void setFrom(String from) {
        this.from = from;
    }

    public String getTo() {
        return to;
    }

    public void setTo(String to) {
        this.to = to;
    }

    public double getKm() {
        return km;
    }

    public void setKm(double km) {
        this.km = km;
    }

    @Override
    public String toString() {
        return from + "->" + to + "(" + km + "km)";
    }
}
