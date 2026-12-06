/*
 * @description 位置字典解析器。Flink 的 Broadcast State 里存的就是本类实例。
 *              解析失败不能丢弃流水：保留原始 locationCode、标记 resolved=false，
 *              轨迹仍然成立，只是缺经纬度，后续字典补齐后可重算。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.dict;

import com.ruoyi.flink.common.model.LocationInfo;
import com.ruoyi.flink.common.network.RoadNetwork;

import java.io.Serializable;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * 只读位置字典（序列化后随广播流传给每个 subtask）。
 */
public class Dictionary implements Serializable {

    private static final long serialVersionUID = 1L;

    private long version;
    private final Map<String, LocationInfo> byLocationCode = new LinkedHashMap<String, LocationInfo>();
    private final Map<String, LocationInfo> byGantryCode = new LinkedHashMap<String, LocationInfo>();
    private final Map<String, LocationInfo> byGantryIp = new LinkedHashMap<String, LocationInfo>();
    private final Map<String, LocationInfo> byTollCode = new LinkedHashMap<String, LocationInfo>();
    private final Map<String, LocationInfo> byTollIp = new LinkedHashMap<String, LocationInfo>();
    private final Map<String, LocationInfo> byServiceCode = new LinkedHashMap<String, LocationInfo>();
    private final Map<String, LocationInfo> byServiceIp = new LinkedHashMap<String, LocationInfo>();

    public Dictionary(long version) {
        this.version = version;
    }

    /**
     * 从路网快照构建字典。locationCode 同时注册「编码形态」和「IP 形态」，
     * 因为不同厂商设备上报的 locationCode 不一致（华为门架抓拍报 IP，收费流水报门架编码）。
     */
    public static Dictionary fromNetwork(RoadNetwork network) {
        Dictionary dict = new Dictionary(network.getVersion());
        for (RoadNetwork.Gantry g : network.getGantries()) {
            LocationInfo info = LocationInfo.fromGantry(g);
            dict.byGantryCode.put(g.getCode(), info);
            dict.byLocationCode.put("gantry:" + g.getCode(), info);
            dict.byLocationCode.put(g.getCode(), info);
            if (g.getIp() != null) {
                dict.byGantryIp.put(g.getIp(), info);
                dict.byLocationCode.put("gantryip:" + g.getIp(), info);
            }
        }
        for (RoadNetwork.TollStation t : network.getTolls()) {
            LocationInfo info = LocationInfo.fromToll(t);
            dict.byTollCode.put(t.getCode(), info);
            dict.byLocationCode.put("toll:" + t.getCode(), info);
            dict.byLocationCode.put(t.getCode(), info);
            if (t.getIp() != null) {
                dict.byTollIp.put(t.getIp(), info);
                dict.byLocationCode.put("tollip:" + t.getIp(), info);
            }
        }
        for (RoadNetwork.ServiceArea s : network.getServices()) {
            LocationInfo info = LocationInfo.fromService(s);
            dict.byServiceCode.put(s.getCode(), info);
            dict.byLocationCode.put("service:" + s.getCode(), info);
            dict.byLocationCode.put(s.getCode(), info);
            if (s.getIp() != null) {
                dict.byServiceIp.put(s.getIp(), info);
                dict.byLocationCode.put("serviceip:" + s.getIp(), info);
            }
        }
        return dict;
    }

    /**
     * 解析 locationCode。
     *
     * @param locationCode 原始编码，支持 {@code gantry:xxx}、{@code gantryip:x.x.x.x}、
     *                     {@code toll:xxx}、{@code tollip:x.x.x.x}、{@code service:xxx} 以及裸编码
     * @return 命中返回字典项；未命中返回 {@code null}，由调用方保留原码
     */
    public LocationInfo resolve(String locationCode) {
        if (locationCode == null || locationCode.isEmpty()) {
            return null;
        }
        LocationInfo direct = byLocationCode.get(locationCode);
        if (direct != null) {
            return direct;
        }
        int idx = locationCode.indexOf(':');
        if (idx < 0) {
            return null;
        }
        String prefix = locationCode.substring(0, idx);
        String value = locationCode.substring(idx + 1);
        if ("gantry".equals(prefix)) {
            return byGantryCode.get(value);
        }
        if ("gantryip".equals(prefix)) {
            return byGantryIp.get(value);
        }
        if ("toll".equals(prefix)) {
            return byTollCode.get(value);
        }
        if ("tollip".equals(prefix)) {
            return byTollIp.get(value);
        }
        if ("service".equals(prefix)) {
            return byServiceCode.get(value);
        }
        if ("serviceip".equals(prefix)) {
            return byServiceIp.get(value);
        }
        if ("border".equals(prefix)) {
            return byGantryCode.get(value);
        }
        return null;
    }

    /**
     * 按设施编码解析（轨迹点里存的是 locationId，不是 locationCode）。
     * <p>顺序不能反：门架与收费站编码可能同形，先门架后收费站能保证「门架序列」不被收费站污染。</p>
     */
    public LocationInfo resolveByLocationId(String locationId) {
        if (locationId == null || locationId.isEmpty()) {
            return null;
        }
        LocationInfo info = byLocationCode.get(locationId);
        if (info != null) {
            return info;
        }
        info = byGantryCode.get(locationId);
        if (info != null) {
            return info;
        }
        info = byTollCode.get(locationId);
        if (info != null) {
            return info;
        }
        return byServiceCode.get(locationId);
    }

    /** 注册单个门架（数据库字典增量装载使用）。 */
    public void registerGantry(RoadNetwork.Gantry g, LocationInfo info) {
        byGantryCode.put(g.getCode(), info);
        byLocationCode.put("gantry:" + g.getCode(), info);
        byLocationCode.put(g.getCode(), info);
        if (g.getIp() != null && !g.getIp().isEmpty()) {
            byGantryIp.put(g.getIp(), info);
            byLocationCode.put("gantryip:" + g.getIp(), info);
        }
    }

    /** 注册单个收费站。 */
    public void registerToll(RoadNetwork.TollStation t, LocationInfo info) {
        byTollCode.put(t.getCode(), info);
        byLocationCode.put("toll:" + t.getCode(), info);
        byLocationCode.put(t.getCode(), info);
        if (t.getIp() != null && !t.getIp().isEmpty()) {
            byTollIp.put(t.getIp(), info);
            byLocationCode.put("tollip:" + t.getIp(), info);
        }
    }

    /** 注册单个服务区。 */
    public void registerService(RoadNetwork.ServiceArea s, LocationInfo info) {
        byServiceCode.put(s.getCode(), info);
        byLocationCode.put("service:" + s.getCode(), info);
        byLocationCode.put(s.getCode(), info);
        if (s.getIp() != null && !s.getIp().isEmpty()) {
            byServiceIp.put(s.getIp(), info);
            byLocationCode.put("serviceip:" + s.getIp(), info);
        }
    }

    /** 用另一份字典覆盖当前字典的同名条目（数据库优先于本地快照）。 */
    /**
     * 按字段合并另一份字典（对方有值的字段覆盖，缺值字段保留原值）。
     * <p>与 {@link #putAll} 的区别：putAll 是整项替换，用于「同一份快照的全量覆盖」；
     * overlayAll 用于「数据库增量补全快照」，避免维表缺行时把已有名称清空。</p>
     */
    public void overlayAll(Dictionary other) {
        overlay(byLocationCode, other.byLocationCode);
        overlay(byGantryCode, other.byGantryCode);
        overlay(byGantryIp, other.byGantryIp);
        overlay(byTollCode, other.byTollCode);
        overlay(byTollIp, other.byTollIp);
        overlay(byServiceCode, other.byServiceCode);
        overlay(byServiceIp, other.byServiceIp);
        this.version = Math.max(this.version, other.version);
    }

    private static void overlay(Map<String, LocationInfo> base, Map<String, LocationInfo> extra) {
        for (Map.Entry<String, LocationInfo> entry : extra.entrySet()) {
            LocationInfo current = base.get(entry.getKey());
            if (current == null) {
                base.put(entry.getKey(), entry.getValue());
            } else {
                current.overlayFrom(entry.getValue());
            }
        }
    }

    public void putAll(Dictionary other) {
        byLocationCode.putAll(other.byLocationCode);
        byGantryCode.putAll(other.byGantryCode);
        byGantryIp.putAll(other.byGantryIp);
        byTollCode.putAll(other.byTollCode);
        byTollIp.putAll(other.byTollIp);
        byServiceCode.putAll(other.byServiceCode);
        byServiceIp.putAll(other.byServiceIp);
        this.version = Math.max(this.version, other.version);
    }

    public long getVersion() {
        return version;
    }

    public void setVersion(long version) {
        this.version = version;
    }

    public int size() {
        return byLocationCode.size();
    }
}
