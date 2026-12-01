package com.ruoyi.base.flink.util;

import org.apache.flink.util.OutputTag;

/** 侧输出标签。 */
public final class SideOutputTags {

    public static final OutputTag<String> PARSE_ERROR = new OutputTag<String>("trail-parse-error") {
        private static final long serialVersionUID = 1L;
    };

    private SideOutputTags() {
    }
}
