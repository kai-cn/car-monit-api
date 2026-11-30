package com.ruoyi.simulator.network;

import java.io.Serializable;
import java.util.Objects;

/**
 * 高速路网节点：城市枢纽、门架、收费站、服务区、省界。
 *
 * <p>坐标为 WGS84 经纬度，用于 Flink 输出的 trailpoints 及地图还原。</p>
 */
public class HighwayNode implements Serializable {

    private static final long serialVersionUID = 1L;

    private final String id;
    private final NodeType type;
    private final String code;
    private final String name;
    private final double lon;
    private final double lat;
    private final String roadCode;
    private final String roadName;
    private final String sectionCode;
    private final String sectionName;
    private final String orgCode;
    private final String orgName;
    private final String pileNo;
    private final String deviceIp;
    private final String city;

    public HighwayNode(String id, NodeType type, String code, String name, double lon, double lat,
                       String roadCode, String roadName, String sectionCode, String sectionName,
                       String orgCode, String orgName, String pileNo, String deviceIp, String city) {
        this.id = id;
        this.type = type;
        this.code = code;
        this.name = name;
        this.lon = lon;
        this.lat = lat;
        this.roadCode = roadCode;
        this.roadName = roadName;
        this.sectionCode = sectionCode;
        this.sectionName = sectionName;
        this.orgCode = orgCode;
        this.orgName = orgName;
        this.pileNo = pileNo;
        this.deviceIp = deviceIp;
        this.city = city;
    }

    public String getId() {
        return id;
    }

    public NodeType getType() {
        return type;
    }

    public String getCode() {
        return code;
    }

    public String getName() {
        return name;
    }

    public double getLon() {
        return lon;
    }

    public double getLat() {
        return lat;
    }

    public String getRoadCode() {
        return roadCode;
    }

    public String getRoadName() {
        return roadName;
    }

    public String getSectionCode() {
        return sectionCode;
    }

    public String getSectionName() {
        return sectionName;
    }

    public String getOrgCode() {
        return orgCode;
    }

    public String getOrgName() {
        return orgName;
    }

    public String getPileNo() {
        return pileNo;
    }

    public String getDeviceIp() {
        return deviceIp;
    }

    public String getCity() {
        return city;
    }

    public boolean isGantry() {
        return type == NodeType.GANTRY;
    }

    public boolean isToll() {
        return type == NodeType.TOLL;
    }

    @Override
    public boolean equals(Object o) {
        if (this == o) {
            return true;
        }
        if (!(o instanceof HighwayNode)) {
            return false;
        }
        return Objects.equals(id, ((HighwayNode) o).id);
    }

    @Override
    public int hashCode() {
        return Objects.hash(id);
    }

    @Override
    public String toString() {
        return type + ":" + code + "(" + name + ")@" + lon + "," + lat;
    }
}
