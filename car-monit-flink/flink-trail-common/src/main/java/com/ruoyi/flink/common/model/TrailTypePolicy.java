/*
 * @description 轨迹类型（zdata_trail_fitting.trailtype）判定策略。
 *
 *              背景：数据说明文档只写了「0=不完整，1=完整」，没有给出判定算法；而现网 API 的
 *              使用方式是「trailtype=0 → 跨省全程屏蔽」「trailtype=1 → 路段逃费」，
 *              且现网 682 行样本中 0/1 都包含「出入口站齐全」的正常行程。两种口径并不等价：
 *                - COMPLETENESS：1 = 出入口证据齐全（文档口径，最保守）；
 *                - CROSS_PROVINCE：1 = 出入口齐全且两端都在本省（API 口径，路段行程）。
 *              因此不能把规则写死在算子中，必须可配置，并在文档中记录差异。
 *
 *              默认取 CROSS_PROVINCE：它同时满足「跨省全程=0」和「不完整=0」，
 *              是两种口径的超集；若业务只认文档口径，把 --trail.type.policy 设为 completeness 即可。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.model;

/**
 * 轨迹类型判定策略。
 */
public final class TrailTypePolicy {

    /** 1 = 出入口证据齐全。 */
    public static final String COMPLETENESS = "completeness";
    /** 1 = 出入口齐全且两端均在本省（路段行程）；跨省/门架端点/不完整均为 0。 */
    public static final String CROSS_PROVINCE = "cross-province";

    private TrailTypePolicy() {
    }

    /**
     * 计算 trailtype。
     *
     * @param entry         入口信息，可为 null
     * @param exit          出口信息，可为 null
     * @param policy        策略名，见 {@link #COMPLETENESS} / {@link #CROSS_PROVINCE}
     * @param homeProvince  本省两位省码（默认 36）；为空时跳过省域判断
     * @return 1 或 0
     */
    public static int evaluate(EnterExitInfo entry, EnterExitInfo exit, String policy, String homeProvince) {
        boolean complete = isComplete(entry, exit);
        if (!complete) {
            return 0;
        }
        if (COMPLETENESS.equalsIgnoreCase(policy)) {
            return 1;
        }
        // 默认按跨省口径：门架类端点、省外端点都归为「跨省全程/不完整」
        if (StationCode.isGantryStation(entry.getStationName())
                || StationCode.isGantryStation(exit.getStationName())) {
            return 0;
        }
        String home = normalizeProvince(homeProvince);
        if (home == null) {
            return 1;
        }
        String entryProvince = StationCode.provinceCode(entry.getStationId());
        String exitProvince = StationCode.provinceCode(exit.getStationId());
        if (entryProvince == null || exitProvince == null) {
            // 编码无法解析时不能臆断为省内，按跨省处理更安全：宁可漏判路段，不可把跨省当路段
            return 0;
        }
        return home.equals(entryProvince) && home.equals(exitProvince) ? 1 : 0;
    }

    private static boolean isComplete(EnterExitInfo entry, EnterExitInfo exit) {
        if (entry == null || exit == null) {
            return false;
        }
        if (entry.getTime() == null || exit.getTime() == null) {
            return false;
        }
        if (entry.getStationId() == null || entry.getStationId().isEmpty()
                || exit.getStationId() == null || exit.getStationId().isEmpty()) {
            return false;
        }
        return !exit.getTime().isBefore(entry.getTime());
    }

    private static String normalizeProvince(String value) {
        if (value == null) {
            return null;
        }
        String trimmed = value.trim();
        return trimmed.isEmpty() ? null : trimmed;
    }
}
