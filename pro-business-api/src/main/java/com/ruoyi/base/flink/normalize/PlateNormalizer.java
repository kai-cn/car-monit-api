package com.ruoyi.base.flink.normalize;

import lombok.Data;

import java.util.Locale;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * 车牌规范化：全角转半角、去分隔符、拆分颜色码、生成聚合键。
 *
 * <p>与 API 侧 {@code com.ruoyi.base.service.v3.plate.PlateNumberParser} 保持同一口径：
 * 收费车牌 {@code 赣B21E85_0} -> core=赣B21E85、color=0；0 是合法颜色码。</p>
 */
public final class PlateNormalizer {

    private static final Pattern CORE_PATTERN = Pattern.compile(
            "^[京津沪渝冀豫云辽黑湘皖鲁新苏浙赣鄂桂甘晋蒙陕吉闽贵粤青藏川宁琼使领]"
                    + "[A-Z][A-Z0-9]{5,6}$");

    private static final Pattern COLOR_CODE_PATTERN = Pattern.compile("^(.*)_([0-9]{1,3})$");

    private PlateNormalizer() {
    }

    @Data
    public static class Result {
        private String plateRaw;
        private String plateCore;
        private Integer plateColorCode;
        private String plateKey;
        private boolean coreValid;
        private boolean parsed;
    }

    public static Result normalize(String raw, boolean includeColorInKey) {
        Result result = new Result();
        result.setPlateRaw(raw);
        String normalized = normalizeText(raw);
        if (normalized.isEmpty()) {
            result.setPlateCore("");
            result.setPlateKey("");
            result.setParsed(false);
            return result;
        }

        Matcher numeric = COLOR_CODE_PATTERN.matcher(normalized);
        if (numeric.matches()) {
            String core = numeric.group(1);
            int code;
            try {
                code = Integer.parseInt(numeric.group(2));
            } catch (NumberFormatException e) {
                code = -1;
            }
            result.setPlateCore(core);
            result.setPlateColorCode(code);
            result.setCoreValid(isCoreValid(core));
            result.setParsed(true);
            result.setPlateKey(buildKey(core, code, includeColorInKey));
            return result;
        }

        String stripped = stripKnownColorWord(normalized);
        if (!stripped.equals(normalized)) {
            result.setPlateCore(stripped);
            result.setPlateColorCode(colorCodeOfWord(normalized.substring(stripped.length())));
            result.setCoreValid(isCoreValid(stripped));
            result.setParsed(true);
            result.setPlateKey(buildKey(stripped, result.getPlateColorCode(), includeColorInKey));
            return result;
        }

        result.setPlateCore(normalized);
        result.setPlateColorCode(null);
        result.setCoreValid(isCoreValid(normalized));
        result.setParsed(true);
        result.setPlateKey(buildKey(normalized, null, includeColorInKey));
        return result;
    }

    public static String normalizeText(String raw) {
        if (raw == null) {
            return "";
        }
        String trimmed = raw.trim();
        StringBuilder sb = new StringBuilder(trimmed.length());
        for (int i = 0; i < trimmed.length(); i++) {
            char c = trimmed.charAt(i);
            if (c == '\u3000') {
                continue;
            }
            if (c >= '\uFF01' && c <= '\uFF5E') {
                c = (char) (c - 0xFEE0);
            }
            if (c == ' ' || c == '\t' || c == '.' || c == '·' || c == '-' || c == '—') {
                continue;
            }
            sb.append(c);
        }
        return sb.toString().toUpperCase(Locale.ROOT);
    }

    public static boolean isCoreValid(String core) {
        return core != null && !core.isEmpty() && CORE_PATTERN.matcher(core).matches();
    }

    private static String buildKey(String core, Integer colorCode, boolean includeColor) {
        if (includeColor && colorCode != null) {
            return core + "_" + colorCode;
        }
        return core;
    }

    private static String stripKnownColorWord(String plate) {
        String[] words = {"黄绿双拼", "渐变绿", "黄绿", "蓝色", "黄色", "黑色", "白色", "绿色", "蓝", "黄", "黑", "白", "绿"};
        for (String word : words) {
            if (plate.endsWith(word) && plate.length() > word.length()) {
                return plate.substring(0, plate.length() - word.length());
            }
        }
        return plate;
    }

    private static Integer colorCodeOfWord(String word) {
        if (word == null) {
            return null;
        }
        switch (word) {
            case "蓝":
            case "蓝色":
                return 0;
            case "黄":
            case "黄色":
                return 1;
            case "黑":
            case "黑色":
                return 3;
            case "白":
            case "白色":
            case "渐变绿":
                return 6;
            case "绿":
            case "绿色":
                return 5;
            case "黄绿":
            case "黄绿双拼":
                return 93;
            default:
                return null;
        }
    }
}
