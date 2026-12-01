package com.ruoyi.base.flink.model;

import lombok.Data;

import java.io.Serializable;
import java.util.HashMap;
import java.util.Map;

/** Redis 位置字典条目。 */
@Data
public class LocationInfo implements Serializable {

    private static final long serialVersionUID = 1L;

    /** 字典 key，例如 gantryip:36.1.1.1 / gantry:G001 / station:T001。 */
    private String key;
    private String rawCode;
    private String standardCode;
    /** gantry / station / section */
    private String type;
    private String name;
    private String roadCode;
    private String sectionCode;
    private String orgCode;
    private String pileNo;
    private String longitude;
    private String latitude;

    public static LocationInfo fromMap(Map<String, Object> map) {
        LocationInfo info = new LocationInfo();
        info.setKey(str(map, "rawCode"));
        info.setRawCode(str(map, "rawCode"));
        info.setStandardCode(first(str(map, "standardCode"), str(map, "code")));
        info.setType(str(map, "type"));
        info.setName(first(str(map, "name"), str(map, "gantryName"), str(map, "tollName")));
        info.setRoadCode(first(str(map, "roadcode"), str(map, "roadCode")));
        info.setSectionCode(first(str(map, "sectioncode"), str(map, "sectionCode")));
        info.setOrgCode(first(str(map, "orgcode"), str(map, "orgCode")));
        info.setPileNo(str(map, "pileNo"));
        info.setLongitude(first(str(map, "longitude"), str(map, "lon")));
        info.setLatitude(first(str(map, "latitude"), str(map, "lat")));
        return info;
    }

    /** 统一成字典内部结构，便于序列化。 */
    public Map<String, Object> toMap() {
        Map<String, Object> map = new HashMap<>();
        map.put("key", key);
        map.put("rawCode", rawCode);
        map.put("standardCode", standardCode);
        map.put("type", type);
        map.put("name", name);
        map.put("roadcode", roadCode);
        map.put("sectioncode", sectionCode);
        map.put("orgcode", orgCode);
        map.put("pileNo", pileNo);
        map.put("longitude", longitude);
        map.put("latitude", latitude);
        return map;
    }

    private static String str(Map<String, Object> map, String key) {
        Object value = map.get(key);
        return value == null ? null : String.valueOf(value);
    }

    private static String first(String... values) {
        for (String value : values) {
            if (value != null && !value.isEmpty()) {
                return value;
            }
        }
        return null;
    }
}
