/*
 * @description 车牌规范化。多源流水里同一辆车可能以「赣B21E85」「赣B21E85_0」「赣b21e85」三种形态出现，
 *              直接按原始字符串分组会把同一辆车拆成多条轨迹。本类负责把车牌拆成
 *              「车牌核心 + 颜色码」并生成稳定的分组键，颜色码是否参与分组由配置决定。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.plate;

import java.util.Arrays;
import java.util.HashSet;
import java.util.Set;

/**
 * 车牌规范化器（无状态、线程安全）。
 */
public final class PlateNormalizer {

    /** 省级简称，含使/领/警/学/挂等特殊用途车牌首字。 */
    private static final Set<Character> PROVINCES = new HashSet<Character>(Arrays.asList(
            '京', '津', '沪', '渝', '冀', '豫', '云', '辽', '黑', '湘', '皖', '鲁', '新', '苏', '浙', '赣',
            '鄂', '桂', '甘', '晋', '蒙', '陕', '吉', '闽', '贵', '粤', '青', '藏', '川', '宁', '琼',
            '使', '领', '警', '学', '挂', '港', '澳', '试', '超'));

    /** 无法用于聚合的占位车牌。 */
    private static final Set<String> PLACEHOLDERS = new HashSet<String>(Arrays.asList(
            "", "无牌", "无牌照", "未识别", "未知", "其他", "不详", "null", "NULL", "-", "/", "0"));

    private final boolean keyWithColor;

    /**
     * @param keyWithColor 分组键是否拼接颜色码。false 表示同号牌不同颜色视为同一辆车（推荐，
     *                     因为抓拍颜色识别错误率高于车牌字符识别率，颜色参与分组会人为拆车）
     */
    public PlateNormalizer(boolean keyWithColor) {
        this.keyWithColor = keyWithColor;
    }

    /**
     * 解析车牌。
     *
     * @param raw 原始车牌，允许 {@code 赣B21E85_0}、{@code 赣B21E85-0}、全角字符、首尾空白
     * @return 解析结果；{@code valid=false} 时 {@code core} 可能为空，调用方应写入 DLQ
     */
    public Plate parse(String raw) {
        if (raw == null) {
            return Plate.invalid(raw);
        }
        String text = normalizeChars(raw);
        if (text.isEmpty() || PLACEHOLDERS.contains(text)) {
            return Plate.invalid(raw);
        }

        String core = text;
        String colorCode = null;

        // 收费流水车牌形如「赣B21E85_0」，下划线后是颜色码；颜色码 0 是合法值，不能当空值处理
        int sep = indexOfSeparator(text);
        if (sep > 0 && sep < text.length() - 1) {
            String suffix = text.substring(sep + 1);
            if (suffix.matches("\\d{1,2}")) {
                core = text.substring(0, sep);
                colorCode = suffix;
            }
        }

        core = core.replace(" ", "");
        boolean valid = isValidCore(core);
        String key = keyWithColor && colorCode != null ? core + "_" + colorCode : core;
        return new Plate(raw, core, colorCode, key, valid);
    }

    /**
     * 判断车牌核心是否合法。除标准民用车牌外，放行警用、学车、挂车、港澳出入境等特殊车牌，
     * 这些车辆同样会产生高速流水，不能因正则不匹配被丢弃。
     */
    public static boolean isValidCore(String core) {
        if (core == null || core.length() < 6 || core.length() > 8) {
            return false;
        }
        char province = core.charAt(0);
        if (!PROVINCES.contains(province)) {
            return false;
        }
        if (core.length() >= 2) {
            char second = core.charAt(1);
            if (!(second >= 'A' && second <= 'Z')) {
                return false;
            }
        }
        for (int i = 2; i < core.length(); i++) {
            char c = core.charAt(i);
            boolean ok = (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '警' || c == '学'
                    || c == '挂' || c == '港' || c == '澳' || c == '试' || c == '超';
            if (!ok) {
                return false;
            }
        }
        return true;
    }

    private static int indexOfSeparator(String text) {
        int underscore = text.indexOf('_');
        if (underscore > 0) {
            return underscore;
        }
        return text.indexOf('-');
    }

    /** 全角转半角、去首尾空白、字母大写。 */
    private static String normalizeChars(String raw) {
        StringBuilder sb = new StringBuilder(raw.length());
        for (int i = 0; i < raw.length(); i++) {
            char c = raw.charAt(i);
            if (c == '\u3000') {
                continue;
            }
            if (c >= '\uFF01' && c <= '\uFF5E') {
                c = (char) (c - 0xFEE0);
            }
            if (Character.isWhitespace(c)) {
                continue;
            }
            sb.append(Character.toUpperCase(c));
        }
        return sb.toString().trim();
    }

    /**
     * 车牌解析结果。
     */
    public static final class Plate {
        private final String raw;
        private final String core;
        private final String colorCode;
        private final String key;
        private final boolean valid;

        Plate(String raw, String core, String colorCode, String key, boolean valid) {
            this.raw = raw;
            this.core = core;
            this.colorCode = colorCode;
            this.key = key;
            this.valid = valid;
        }

        static Plate invalid(String raw) {
            return new Plate(raw, null, null, null, false);
        }

        public String raw() {
            return raw;
        }

        public String core() {
            return core;
        }

        public String colorCode() {
            return colorCode;
        }

        public String key() {
            return key;
        }

        public boolean valid() {
            return valid;
        }
    }
}
