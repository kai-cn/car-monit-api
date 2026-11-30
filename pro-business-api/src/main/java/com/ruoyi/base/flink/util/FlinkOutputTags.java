package com.ruoyi.base.flink.util;

import com.ruoyi.base.flink.model.DlqRecord;
import org.apache.flink.api.common.typeinfo.TypeInformation;
import org.apache.flink.util.OutputTag;

/**
 * 侧输出统一标签：解析/校验/冲突/溢出/迟到。
 */
public final class FlinkOutputTags {

    public static final OutputTag<DlqRecord> PARSE_ERROR =
            new OutputTag<>("parse-error", TypeInformation.of(DlqRecord.class));

    public static final OutputTag<DlqRecord> INVALID_EVENT =
            new OutputTag<>("invalid-event", TypeInformation.of(DlqRecord.class));

    public static final OutputTag<DlqRecord> DEDUP_CONFLICT =
            new OutputTag<>("dedup-conflict", TypeInformation.of(DlqRecord.class));

    public static final OutputTag<DlqRecord> PENDING_OVERFLOW =
            new OutputTag<>("pending-overflow", TypeInformation.of(DlqRecord.class));

    public static final OutputTag<DlqRecord> LATE_EVENT =
            new OutputTag<>("late-event", TypeInformation.of(DlqRecord.class));

    private FlinkOutputTags() {
    }
}
