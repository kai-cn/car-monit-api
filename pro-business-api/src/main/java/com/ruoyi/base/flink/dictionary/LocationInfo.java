package com.ruoyi.base.flink.dictionary;

import lombok.Data;

import java.io.Serializable;

/**
 * 位置字典条目：设备 IP/设施编码 -> 设施标准编码及维度信息。
 *
 * <p>数据来源：Redis {@code dev_post}（zdata_location_dict）、
 * {@code gantry_ip}（门架 IP 表）、{@code station_ip}（收费站 IP 表）。</p>
 */
@Data
public class LocationInfo implements Serializable {

    private static final long serialVersionUID = 1L;

    /** 字典键，如 gantryip:36.103.130.67 / gantry:G005... */
    private String key;
    /** gantry / station / service / toll ... */
    private String type;
    private String name;
    /** 设施标准编码 */
    private String standardCode;
    private String roadCode;
    private String roadName;
    private String sectionCode;
    private String sectionName;
    private String tollCode;
    private String tollName;
    private String orgCode;
    private String orgName;
    private String pileNo;
    private String direction;
    private String lon;
    private String lat;

    public void mergeFrom(LocationInfo other) {
        if (other == null) {
            return;
        }
        type = prefer(type, other.type);
        name = prefer(name, other.name);
        standardCode = prefer(standardCode, other.standardCode);
        roadCode = prefer(roadCode, other.roadCode);
        roadName = prefer(roadName, other.roadName);
        sectionCode = prefer(sectionCode, other.sectionCode);
        sectionName = prefer(sectionName, other.sectionName);
        tollCode = prefer(tollCode, other.tollCode);
        tollName = prefer(tollName, other.tollName);
        orgCode = prefer(orgCode, other.orgCode);
        orgName = prefer(orgName, other.orgName);
        pileNo = prefer(pileNo, other.pileNo);
        direction = prefer(direction, other.direction);
        lon = prefer(lon, other.lon);
        lat = prefer(lat, other.lat);
    }

    private String prefer(String current, String candidate) {
        return current != null && !current.isEmpty() ? current : candidate;
    }
}
