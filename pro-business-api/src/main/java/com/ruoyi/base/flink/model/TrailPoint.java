package com.ruoyi.base.flink.model;

import lombok.Data;

import java.io.Serializable;
import java.util.HashMap;
import java.util.Map;

/**
 * 轨迹点：写入 Redis/GaussDB 的最小 JSON 单元。
 *
 * <p>输出格式与 {@code zdata_trail_fitting.trailpoints} 现有样本一致：
 * captureTime 使用 {@code yyyy-MM-dd'T'HH:mm:ss.SSS+08:00}，stateType 带
 * {@code ZdTrails:} 前缀。</p>
 */
@Data
public class TrailPoint implements Serializable {

    private static final long serialVersionUID = 1L;

    private String pointUuid;
    private String stateType;
    private long captureTime;
    private Boolean direction;
    private String locationCode;
    private String locationId;
    private String plateNumber;
    private String roadCode;
    private String sectionCode;
    private String orgCode;
    private String pileNo;
    private String lon;
    private String lat;

    /** 其它来源白名单字段（如收费站、车道、重量、车型） */
    private Map<String, String> attributes = new HashMap<>();

    /** 同一时间点的稳定排序权重 */
    private int sortPriority;

    public String attribute(String key) {
        return attributes == null ? null : attributes.get(key);
    }
}
