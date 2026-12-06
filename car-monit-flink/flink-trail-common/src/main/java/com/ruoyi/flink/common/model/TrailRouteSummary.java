/*
 * @description 轨迹途经摘要：把有序轨迹点折算成「门架序列 / 路段序列」。
 *              ES 不存 trailpoints（单条几十 KB，存进去索引会爆），但前端要按
 *              「路段名称 / 门架名称」模糊查轨迹；没有这两个数组，zdata_trail_fitting
 *              里根本没有可过滤的维度列（该表只有出入口站点），查询会退化成全表扫。
 *              唯一实现放在 common，Flink sink 与变更模拟器共用——两边各写一份必然漂移，
 *              症状是「模拟变更过的轨迹按路段查不到」，极难定位。
 * @author deepseek-v4.1-flash
 * @date 2026-12-06
 */
package com.ruoyi.flink.common.model;

import com.ruoyi.flink.common.dict.Dictionary;

import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;

/**
 * 轨迹途经摘要（不可变）。
 */
public final class TrailRouteSummary {

    /**
     * 单个数组的条数上限。一条跨省长途可能经过上百个门架，
     * 全量写进 ES 会让文档从 1 KB 涨到 10 KB，且前端下拉框也不可能展示上百项；
     * 超过上限时保留**前 N 项**（按行驶顺序）并置 route_truncated=true，
     * 让查询方能识别「这条轨迹的途经列表是不完整的」，而不是误以为车只走了这些路。
     */
    public static final int MAX_ENTRIES = 64;

    private static final TrailRouteSummary EMPTY = new TrailRouteSummary(
            Collections.<String>emptyList(), Collections.<String>emptyList(),
            Collections.<String>emptyList(), Collections.<String>emptyList(), false);

    private final List<String> gantries;
    private final List<String> sections;
    private final List<String> roads;
    private final List<String> orgs;
    private final boolean truncated;

    private TrailRouteSummary(List<String> gantries, List<String> sections, List<String> roads,
                              List<String> orgs, boolean truncated) {
        this.gantries = Collections.unmodifiableList(gantries);
        this.sections = Collections.unmodifiableList(sections);
        this.roads = Collections.unmodifiableList(roads);
        this.orgs = Collections.unmodifiableList(orgs);
        this.truncated = truncated;
    }

    public static TrailRouteSummary empty() {
        return EMPTY;
    }

    /**
     * 由有序轨迹点折算。
     *
     * @param points     按采集时间升序的轨迹点
     * @param dictionary 位置字典；为 null 时只能退化为空摘要（不阻断主链路）
     */
    public static TrailRouteSummary of(List<TrailPoint> points, Dictionary dictionary) {
        if (points == null || points.isEmpty() || dictionary == null) {
            return EMPTY;
        }
        Set<String> gantryNames = new LinkedHashSet<String>();
        Set<String> sectionNames = new LinkedHashSet<String>();
        Set<String> roadNames = new LinkedHashSet<String>();
        Set<String> orgNames = new LinkedHashSet<String>();
        boolean truncated = false;

        for (TrailPoint point : points) {
            LocationInfo info = dictionary.resolveByLocationId(point.getLocationId());
            if (info == null) {
                // 字典未解析的点：locationId 可能是裸 IP 或空，退回用 locationCode 再试一次
                info = dictionary.resolve(point.getLocationCode());
            }
            if (info == null) {
                continue;
            }
            String sectionName = info.getSectionName();
            if (sectionName != null && !sectionName.isEmpty() && sectionNames.size() < MAX_ENTRIES) {
                sectionNames.add(sectionName);
            } else if (sectionName != null && !sectionName.isEmpty() && !sectionNames.contains(sectionName)) {
                truncated = true;
            }
            // 只有门架/省界断面进「门架序列」：收费站与服务区是独立设施，
            // 混进来会让「按门架名称查轨迹」出现按收费站命中的结果，语义就脏了。
            // 前端通用查询的五个维度里，轨迹表没有 org/road 列，只能从途经设施派生；
            // 少了这两项，按管理中心/路段名称查轨迹会命中 0 条（参数传了但没人用）。
            String roadName = info.getRoadName();
            if (roadName != null && !roadName.isEmpty() && !roadNames.contains(roadName)
                    && roadNames.size() < MAX_ENTRIES) {
                roadNames.add(roadName);
            } else if (roadName != null && !roadName.isEmpty() && !roadNames.contains(roadName)) {
                // 与 sections/gantries 同构：数组已满且出现新值时必须置 truncated，
                // 否则前端会误以为途经路线只有前 64 项。独立审核 A-B1。
                truncated = true;
            }
            String orgName = info.getOrgName();
            if (orgName != null && !orgName.isEmpty() && !orgNames.contains(orgName)
                    && orgNames.size() < MAX_ENTRIES) {
                orgNames.add(orgName);
            } else if (orgName != null && !orgName.isEmpty() && !orgNames.contains(orgName)) {
                truncated = true;
            }
            if (info.getType() == LocationInfo.Type.GANTRY || info.getType() == LocationInfo.Type.BORDER) {
                String name = info.getName();
                if (name == null || name.isEmpty()) {
                    continue;
                }
                if (gantryNames.size() < MAX_ENTRIES) {
                    gantryNames.add(name);
                } else if (!gantryNames.contains(name)) {
                    truncated = true;
                }
            }
        }
        if (gantryNames.isEmpty() && sectionNames.isEmpty() && roadNames.isEmpty() && orgNames.isEmpty()) {
            return EMPTY;
        }
        return new TrailRouteSummary(new ArrayList<String>(gantryNames), new ArrayList<String>(sectionNames),
                new ArrayList<String>(roadNames), new ArrayList<String>(orgNames), truncated);
    }

    public List<String> gantries() {
        return gantries;
    }

    public List<String> sections() {
        return sections;
    }

    public List<String> roads() {
        return roads;
    }

    public List<String> orgs() {
        return orgs;
    }

    public boolean truncated() {
        return truncated;
    }

    public boolean isEmpty() {
        return gantries.isEmpty() && sections.isEmpty() && roads.isEmpty() && orgs.isEmpty();
    }
}
