/*
 * @description 收费站编码工具。现网收费站/门架编码（如 G1517360580030）第 6~7 位为省级行政区代码
 *              （36 = 江西），用于判定一次行程是否完全发生在省内。编码格式来自现网样本，
 *              不是国标推断：G1517360580030 / G0045360150030 / G6011360600010 均满足。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.model;

/**
 * 收费站/门架编码解析。
 */
public final class StationCode {

    private StationCode() {
    }

    /**
     * 提取省级行政区代码。
     *
     * @param stationId 收费站或门架编码，例如 {@code G1517360580030}
     * @return 两位省码（如 {@code 36}）；编码缺失或长度不足时返回 {@code null}
     */
    public static String provinceCode(String stationId) {
        if (stationId == null) {
            return null;
        }
        String value = stationId.trim();
        if (value.length() < 7) {
            return null;
        }
        String code = value.substring(5, 7);
        for (int i = 0; i < code.length(); i++) {
            if (!Character.isDigit(code.charAt(i))) {
                return null;
            }
        }
        return code;
    }

    /**
     * 判断是否为门架类虚拟站点。现网把省界门架也写进入口/出口站字段，
     * 名称形如「赣皖界塔岭站-溪头互通门架2」。
     */
    public static boolean isGantryStation(String stationName) {
        return stationName != null && stationName.contains("门架");
    }
}
