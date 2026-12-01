package com.ruoyi.base.flink.normalize;

import java.util.Locale;

/** 车牌标准化：去空白、去间隔符、统一大写。 */
public final class PlateNormalizer {

    private PlateNormalizer() {
    }

    public static String normalize(String raw) {
        if (raw == null) {
            return "";
        }
        String value = raw.replace(" ", "")
                .replace("\t", "")
                .replace("·", "")
                .replace("-", "")
                .replace("_", "");
        return value.toUpperCase(Locale.ROOT);
    }
}
