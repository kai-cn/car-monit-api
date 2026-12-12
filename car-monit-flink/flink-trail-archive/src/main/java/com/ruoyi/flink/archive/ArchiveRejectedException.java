package com.ruoyi.flink.archive;

/**
 * 归档拒绝：一条事件无法进入 Bronze，必须进 DLQ。
 *
 * <p>{@code code} 用契约规则码（S001/S003/E00x/H002/DQ-00x），不要自造码——
 * 对账与告警按码聚合，自造码会让两侧统计对不上。
 *
 * @author A-流
 * @since T-05
 */
public class ArchiveRejectedException extends RuntimeException {

    private static final long serialVersionUID = 1L;

    private final String code;

    private final String reason;

    /**
     * @param code   规则码
     * @param reason 可读原因
     */
    public ArchiveRejectedException(String code, String reason) {
        super(code + ": " + reason);
        this.code = code;
        this.reason = reason;
    }

    public String code() {
        return code;
    }

    public String reason() {
        return reason;
    }
}
