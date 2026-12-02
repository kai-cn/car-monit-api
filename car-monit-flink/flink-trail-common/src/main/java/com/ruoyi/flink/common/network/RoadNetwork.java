/*
 * @description 路网静态字典模型。设备 IP/门架编码只能解析成「某条路上的某个断面」，
 *              而轨迹点要能在地图上绘制、要能按路段/管理中心查询，必须携带经纬度、桩号、路段编码。
 *              该类是模拟器、Flink 字典、验证工具共用的唯一路网事实。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.network;

import com.fasterxml.jackson.annotation.JsonIgnoreProperties;

import java.io.InputStream;
import java.io.Serializable;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 高速公路路网快照（可 JSON 序列化）。
 *
 * <p>生产环境的权威字典是 GaussDB 的 {@code ods_szdn_gantry / ods_szdn_toll / ods_szdn_service}
 * 等基础表；本文件是「同构快照」，用于离线联调、CI 与字典降级，字段语义与基础表保持一致。</p>
 */
@JsonIgnoreProperties(ignoreUnknown = true)
public class RoadNetwork implements Serializable {

    private static final long serialVersionUID = 1L;

    private int version = 1;
    private String province = "江西";
    private List<Road> roads = new ArrayList<Road>();
    private List<Gantry> gantries = new ArrayList<Gantry>();
    private List<TollStation> tolls = new ArrayList<TollStation>();
    private List<ServiceArea> services = new ArrayList<ServiceArea>();

    public static RoadNetwork fromJson(InputStream in) {
        try {
            return com.ruoyi.flink.common.util.Json.mapper().readValue(in, RoadNetwork.class);
        } catch (Exception e) {
            throw new IllegalStateException("路网字典解析失败", e);
        }
    }

    public static RoadNetwork fromJson(String json) {
        try {
            return com.ruoyi.flink.common.util.Json.mapper().readValue(json, RoadNetwork.class);
        } catch (Exception e) {
            throw new IllegalStateException("路网字典解析失败", e);
        }
    }

    /** 门架按编码索引，供字典解析使用。 */
    public Map<String, Gantry> gantryByCode() {
        Map<String, Gantry> map = new LinkedHashMap<String, Gantry>();
        for (Gantry g : gantries) {
            map.put(g.getCode(), g);
        }
        return map;
    }

    /** 门架按设备 IP 索引（IoTDA 上报的 locationCode 常为 gantryip:x.x.x.x）。 */
    public Map<String, Gantry> gantryByIp() {
        Map<String, Gantry> map = new LinkedHashMap<String, Gantry>();
        for (Gantry g : gantries) {
            if (g.getIp() != null) {
                map.put(g.getIp(), g);
            }
        }
        return map;
    }

    public Map<String, TollStation> tollByCode() {
        Map<String, TollStation> map = new LinkedHashMap<String, TollStation>();
        for (TollStation t : tolls) {
            map.put(t.getCode(), t);
        }
        return map;
    }

    public Map<String, TollStation> tollByIp() {
        Map<String, TollStation> map = new LinkedHashMap<String, TollStation>();
        for (TollStation t : tolls) {
            if (t.getIp() != null) {
                map.put(t.getIp(), t);
            }
        }
        return map;
    }

    public Map<String, ServiceArea> serviceByCode() {
        Map<String, ServiceArea> map = new LinkedHashMap<String, ServiceArea>();
        for (ServiceArea s : services) {
            map.put(s.getCode(), s);
        }
        return map;
    }

    public Road road(String roadCode) {
        for (Road r : roads) {
            if (r.getCode().equals(roadCode)) {
                return r;
            }
        }
        return null;
    }

    public List<Gantry> gantriesOf(String roadCode) {
        List<Gantry> list = new ArrayList<Gantry>();
        for (Gantry g : gantries) {
            if (g.getRoadCode().equals(roadCode)) {
                list.add(g);
            }
        }
        return list;
    }

    public int getVersion() {
        return version;
    }

    public void setVersion(int version) {
        this.version = version;
    }

    public String getProvince() {
        return province;
    }

    public void setProvince(String province) {
        this.province = province;
    }

    public List<Road> getRoads() {
        return roads;
    }

    public void setRoads(List<Road> roads) {
        this.roads = roads;
    }

    public List<Gantry> getGantries() {
        return gantries;
    }

    public void setGantries(List<Gantry> gantries) {
        this.gantries = gantries;
    }

    public List<TollStation> getTolls() {
        return tolls;
    }

    public void setTolls(List<TollStation> tolls) {
        this.tolls = tolls;
    }

    public List<ServiceArea> getServices() {
        return services;
    }

    public void setServices(List<ServiceArea> services) {
        this.services = services;
    }

    /**
     * 路线（如 G35 济广高速）。
     */
    @JsonIgnoreProperties(ignoreUnknown = true)
    public static class Road implements Serializable {
        private static final long serialVersionUID = 1L;
        private String code;
        private String name;
        private List<Section> sections = new ArrayList<Section>();

        public String getCode() {
            return code;
        }

        public void setCode(String code) {
            this.code = code;
        }

        public String getName() {
            return name;
        }

        public void setName(String name) {
            this.name = name;
        }

        public List<Section> getSections() {
            return sections;
        }

        public void setSections(List<Section> sections) {
            this.sections = sections;
        }
    }

    /**
     * 路段（管理中心下的收费路段单元）。
     */
    @JsonIgnoreProperties(ignoreUnknown = true)
    public static class Section implements Serializable {
        private static final long serialVersionUID = 1L;
        private String code;
        private String name;
        private String orgCode;
        private String orgName;

        public String getCode() {
            return code;
        }

        public void setCode(String code) {
            this.code = code;
        }

        public String getName() {
            return name;
        }

        public void setName(String name) {
            this.name = name;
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
    }

    /**
     * 门架断面。{@code seq} 是同一路线上的物理顺序，轨迹生成与合理性校验都依赖它。
     */
    @JsonIgnoreProperties(ignoreUnknown = true)
    public static class Gantry implements Serializable {
        private static final long serialVersionUID = 1L;
        private String code;
        private String name;
        private String roadCode;
        private String roadName;
        private String sectionCode;
        private String sectionName;
        private String orgCode;
        private String orgName;
        private String tollCode;
        private String tollName;
        private String hexCode;
        private int direction;
        private String pileNo;
        private double lon;
        private double lat;
        private String ip;
        private double mileageKm;
        private int seq;
        private boolean border;
        private String borderName;

        public String getCode() {
            return code;
        }

        public void setCode(String code) {
            this.code = code;
        }

        public String getName() {
            return name;
        }

        public void setName(String name) {
            this.name = name;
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

        public String getHexCode() {
            return hexCode;
        }

        public void setHexCode(String hexCode) {
            this.hexCode = hexCode;
        }

        public int getDirection() {
            return direction;
        }

        public void setDirection(int direction) {
            this.direction = direction;
        }

        public String getPileNo() {
            return pileNo;
        }

        public void setPileNo(String pileNo) {
            this.pileNo = pileNo;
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

        public String getIp() {
            return ip;
        }

        public void setIp(String ip) {
            this.ip = ip;
        }

        public double getMileageKm() {
            return mileageKm;
        }

        public void setMileageKm(double mileageKm) {
            this.mileageKm = mileageKm;
        }

        public int getSeq() {
            return seq;
        }

        public void setSeq(int seq) {
            this.seq = seq;
        }

        public boolean isBorder() {
            return border;
        }

        public void setBorder(boolean border) {
            this.border = border;
        }

        public String getBorderName() {
            return borderName;
        }

        public void setBorderName(String borderName) {
            this.borderName = borderName;
        }
    }

    /**
     * 收费站。
     */
    @JsonIgnoreProperties(ignoreUnknown = true)
    public static class TollStation implements Serializable {
        private static final long serialVersionUID = 1L;
        private String code;
        private String name;
        private String roadCode;
        private String roadName;
        private String sectionCode;
        private String sectionName;
        private String orgCode;
        private String orgName;
        private String pileNo;
        private double lon;
        private double lat;
        private String ip;
        private double mileageKm;
        private int seq;

        public String getCode() {
            return code;
        }

        public void setCode(String code) {
            this.code = code;
        }

        public String getName() {
            return name;
        }

        public void setName(String name) {
            this.name = name;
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

        public String getPileNo() {
            return pileNo;
        }

        public void setPileNo(String pileNo) {
            this.pileNo = pileNo;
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

        public String getIp() {
            return ip;
        }

        public void setIp(String ip) {
            this.ip = ip;
        }

        public double getMileageKm() {
            return mileageKm;
        }

        public void setMileageKm(double mileageKm) {
            this.mileageKm = mileageKm;
        }

        public int getSeq() {
            return seq;
        }

        public void setSeq(int seq) {
            this.seq = seq;
        }
    }

    /**
     * 服务区。
     */
    @JsonIgnoreProperties(ignoreUnknown = true)
    public static class ServiceArea implements Serializable {
        private static final long serialVersionUID = 1L;
        private String code;
        private String name;
        private String roadCode;
        private String roadName;
        private String orgCode;
        private String orgName;
        private String pileNo;
        private double lon;
        private double lat;
        private String ip;
        private double mileageKm;
        private int seq;

        public String getCode() {
            return code;
        }

        public void setCode(String code) {
            this.code = code;
        }

        public String getName() {
            return name;
        }

        public void setName(String name) {
            this.name = name;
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

        public String getPileNo() {
            return pileNo;
        }

        public void setPileNo(String pileNo) {
            this.pileNo = pileNo;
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

        public String getIp() {
            return ip;
        }

        public void setIp(String ip) {
            this.ip = ip;
        }

        public double getMileageKm() {
            return mileageKm;
        }

        public void setMileageKm(double mileageKm) {
            this.mileageKm = mileageKm;
        }

        public int getSeq() {
            return seq;
        }

        public void setSeq(int seq) {
            this.seq = seq;
        }
    }
}
