package com.ruoyi.simulator.network;

/** 高速路网节点：普通路段点、门架或收费站。 */
public class HighwayNode {

    private String id;
    private String name;
    private NodeType type;
    private double lon;
    private double lat;
    private String roadCode;
    private String sectionCode;
    private String orgCode;
    private String deviceIp;
    private String pileNo;
    private String gantryCode;
    private String stationCode;

    public HighwayNode() {
    }

    public HighwayNode(String id, String name, NodeType type, double lon, double lat) {
        this.id = id;
        this.name = name;
        this.type = type;
        this.lon = lon;
        this.lat = lat;
    }

    public HighwayNode(String id, String name, NodeType type, double lon, double lat,
                       String roadCode, String sectionCode, String orgCode, String deviceIp,
                       String pileNo, String gantryCode, String stationCode) {
        this.id = id;
        this.name = name;
        this.type = type;
        this.lon = lon;
        this.lat = lat;
        this.roadCode = roadCode;
        this.sectionCode = sectionCode;
        this.orgCode = orgCode;
        this.deviceIp = deviceIp;
        this.pileNo = pileNo;
        this.gantryCode = gantryCode;
        this.stationCode = stationCode;
    }

    public String getId() {
        return id;
    }

    public void setId(String id) {
        this.id = id;
    }

    public String getName() {
        return name;
    }

    public void setName(String name) {
        this.name = name;
    }

    public NodeType getType() {
        return type;
    }

    public void setType(NodeType type) {
        this.type = type;
    }

    public double getLon() {
        return lon;
    }

    public void setLon(double lon) {
        this.lon = lon;
    }

    public double getLat() {
        return lat;
    }

    public void setLat(double lat) {
        this.lat = lat;
    }

    public String getRoadCode() {
        return roadCode;
    }

    public void setRoadCode(String roadCode) {
        this.roadCode = roadCode;
    }

    public String getSectionCode() {
        return sectionCode;
    }

    public void setSectionCode(String sectionCode) {
        this.sectionCode = sectionCode;
    }

    public String getOrgCode() {
        return orgCode;
    }

    public void setOrgCode(String orgCode) {
        this.orgCode = orgCode;
    }

    public String getDeviceIp() {
        return deviceIp;
    }

    public void setDeviceIp(String deviceIp) {
        this.deviceIp = deviceIp;
    }

    public String getPileNo() {
        return pileNo;
    }

    public void setPileNo(String pileNo) {
        this.pileNo = pileNo;
    }

    public String getGantryCode() {
        return gantryCode;
    }

    public void setGantryCode(String gantryCode) {
        this.gantryCode = gantryCode;
    }

    public String getStationCode() {
        return stationCode;
    }

    public void setStationCode(String stationCode) {
        this.stationCode = stationCode;
    }

    @Override
    public String toString() {
        return "HighwayNode{" + "id='" + id + '\'' + ", type=" + type
                + ", lon=" + lon + ", lat=" + lat + '}';
    }
}
