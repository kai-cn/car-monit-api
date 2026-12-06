/*
 * @description 设备位置解析结果。轨迹点的可读性、地图可绘制性完全取决于能否把
 *              {@code gantryip:36.103.130.67} 解析成「G35 济广高速 三龙互通门架」及其经纬度。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.model;

import com.ruoyi.flink.common.network.RoadNetwork;

import java.io.Serializable;

/**
 * 位置字典项（门架 / 收费站 / 服务区 / 省界断面）。
 */
public class LocationInfo implements Serializable {

    private static final long serialVersionUID = 1L;

    /** 设施类型。 */
    public enum Type {
        GANTRY, TOLL, SERVICE, BORDER, UNKNOWN
    }

    private String locationId;
    private Type type = Type.UNKNOWN;
    private String name;
    private double lon;
    private double lat;
    private String sectionCode;
    private String sectionName;
    private String roadCode;
    private String roadName;
    private String orgCode;
    private String orgName;
    private String tollCode;
    private String tollName;
    private String pileNo;
    private boolean resolved;
    private int direction;
    private double mileageKm;

    public static LocationInfo unresolved(String locationCode) {
        LocationInfo info = new LocationInfo();
        info.locationId = locationCode;
        info.resolved = false;
        return info;
    }

    public static LocationInfo fromGantry(RoadNetwork.Gantry g) {
        LocationInfo info = new LocationInfo();
        info.locationId = g.getCode();
        info.type = g.isBorder() ? Type.BORDER : Type.GANTRY;
        info.name = g.isBorder() && g.getBorderName() != null ? g.getBorderName() : g.getName();
        info.lon = g.getLon();
        info.lat = g.getLat();
        info.sectionCode = g.getSectionCode();
        info.sectionName = g.getSectionName();
        info.roadCode = g.getRoadCode();
        info.roadName = g.getRoadName();
        info.orgCode = g.getOrgCode();
        info.orgName = g.getOrgName();
        info.tollCode = g.getTollCode();
        info.tollName = g.getTollName();
        info.pileNo = g.getPileNo();
        info.direction = g.getDirection();
        info.mileageKm = g.getMileageKm();
        info.resolved = true;
        return info;
    }

    /**
     * 用另一份字典项「补全」当前项：只覆盖对方确实有值的字段。
     * <p>为什么不是整项替换：数据库字典的查询是 LEFT JOIN，路段/管理中心的维表缺行时
     * {@code section_name}/{@code org_name} 会是 null；整项替换会把路网快照里本来正确的
     * 名称清空。实测症状是「route_sections 一直是 0 条」，而链路上没有任何报错。
     * 另外数据库侧没有省界标记，替换还会把 BORDER 降级成 GANTRY、丢掉 borderName。</p>
     */
    public void overlayFrom(LocationInfo other) {
        if (other == null) {
            return;
        }
        if (other.type != null && other.type != Type.UNKNOWN && this.type != Type.BORDER) {
            this.type = other.type;
        }
        // BORDER 的 name 来自路网快照的 borderName（fromGantry 把「赣粤省界（寻乌）」
        // 存在 name 里）；数据库侧没有省界语义，这里若用普通门架名覆盖会丢掉省界显示名。
        // 与上面的 type 保护保持一致：BORDER 的 name 也不被 DB 叠加覆盖。独立审核 A-B4。
        if (this.type != Type.BORDER) {
            this.name = prefer(other.name, this.name);
        }
        this.sectionCode = prefer(other.sectionCode, this.sectionCode);
        this.sectionName = prefer(other.sectionName, this.sectionName);
        this.roadCode = prefer(other.roadCode, this.roadCode);
        this.roadName = prefer(other.roadName, this.roadName);
        this.orgCode = prefer(other.orgCode, this.orgCode);
        this.orgName = prefer(other.orgName, this.orgName);
        this.tollCode = prefer(other.tollCode, this.tollCode);
        this.tollName = prefer(other.tollName, this.tollName);
        this.pileNo = prefer(other.pileNo, this.pileNo);
        if (other.lon != 0D && other.lat != 0D) {
            this.lon = other.lon;
            this.lat = other.lat;
        }
        if (other.direction != 0) {
            this.direction = other.direction;
        }
        if (other.mileageKm != 0D) {
            this.mileageKm = other.mileageKm;
        }
        this.resolved = this.resolved || other.resolved;
    }

    private static String prefer(String candidate, String current) {
        return candidate == null || candidate.isEmpty() ? current : candidate;
    }

    public static LocationInfo fromToll(RoadNetwork.TollStation t) {
        LocationInfo info = new LocationInfo();
        info.locationId = t.getCode();
        info.type = Type.TOLL;
        info.name = t.getName();
        info.lon = t.getLon();
        info.lat = t.getLat();
        info.sectionCode = t.getSectionCode();
        info.sectionName = t.getSectionName();
        info.roadCode = t.getRoadCode();
        info.roadName = t.getRoadName();
        info.orgCode = t.getOrgCode();
        info.orgName = t.getOrgName();
        info.tollCode = t.getCode();
        info.tollName = t.getName();
        info.pileNo = t.getPileNo();
        info.mileageKm = t.getMileageKm();
        info.resolved = true;
        return info;
    }

    public static LocationInfo fromService(RoadNetwork.ServiceArea s) {
        LocationInfo info = new LocationInfo();
        info.locationId = s.getCode();
        info.type = Type.SERVICE;
        info.name = s.getName();
        info.lon = s.getLon();
        info.lat = s.getLat();
        info.roadCode = s.getRoadCode();
        info.roadName = s.getRoadName();
        info.orgCode = s.getOrgCode();
        info.orgName = s.getOrgName();
        info.pileNo = s.getPileNo();
        info.mileageKm = s.getMileageKm();
        info.resolved = true;
        return info;
    }

    public String getLocationId() {
        return locationId;
    }

    public void setLocationId(String locationId) {
        this.locationId = locationId;
    }

    public Type getType() {
        return type;
    }

    public void setType(Type type) {
        this.type = type;
    }

    public String getName() {
        return name;
    }

    public void setName(String name) {
        this.name = name;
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

    public String getSectionCode() {
        return sectionCode;
    }

    public void setSectionCode(String sectionCode) {
        this.sectionCode = sectionCode;
    }

    public String getSectionName() {
        return sectionName;
    }

    public void setSectionName(String sectionName) {
        this.sectionName = sectionName;
    }

    public String getRoadCode() {
        return roadCode;
    }

    public void setRoadCode(String roadCode) {
        this.roadCode = roadCode;
    }

    public String getRoadName() {
        return roadName;
    }

    public void setRoadName(String roadName) {
        this.roadName = roadName;
    }

    public String getOrgCode() {
        return orgCode;
    }

    public void setOrgCode(String orgCode) {
        this.orgCode = orgCode;
    }

    public String getOrgName() {
        return orgName;
    }

    public void setOrgName(String orgName) {
        this.orgName = orgName;
    }

    public String getTollCode() {
        return tollCode;
    }

    public void setTollCode(String tollCode) {
        this.tollCode = tollCode;
    }

    public String getTollName() {
        return tollName;
    }

    public void setTollName(String tollName) {
        this.tollName = tollName;
    }

    public String getPileNo() {
        return pileNo;
    }

    public void setPileNo(String pileNo) {
        this.pileNo = pileNo;
    }

    public boolean isResolved() {
        return resolved;
    }

    public void setResolved(boolean resolved) {
        this.resolved = resolved;
    }

    public int getDirection() {
        return direction;
    }

    public void setDirection(int direction) {
        this.direction = direction;
    }

    public double getMileageKm() {
        return mileageKm;
    }

    public void setMileageKm(double mileageKm) {
        this.mileageKm = mileageKm;
    }
}
