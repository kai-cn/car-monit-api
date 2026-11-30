package com.ruoyi.base.flink.dictionary;

import lombok.Data;

import java.io.Serializable;

@Data
public class LocationInfo implements Serializable {
    private static final long serialVersionUID = 1L;

    private String key;
    private String type;
    private String name;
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
