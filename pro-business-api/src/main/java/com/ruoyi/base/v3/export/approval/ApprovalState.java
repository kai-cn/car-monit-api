package com.ruoyi.base.v3.export.approval;

/**
 * 审批单在 Backend 侧的实时状态。
 *
 * <p>{@code orgScopes} 由 Backend 给，不由令牌自述：令牌是"我申请了这张单"的凭据，
 * 审批范围是"这张单批了什么"的事实。两者不一致时以 Backend 为准——
 * 否则一张被降级审批的单（比如只批了 2 个机构）能靠改 token 拿到全省。
 *
 * @param approvalId 审批单号
 * @param status     状态：{@code APPROVED} 才放行，其余一律拒
 * @param orgScopes  审批覆盖的机构范围
 * @param consumed   是否已被消费（一次性审批）
 */
public record ApprovalState(String approvalId, String status, java.util.Set<String> orgScopes, boolean consumed) {

    public static final String APPROVED = "APPROVED";

    public boolean approved() {
        return APPROVED.equalsIgnoreCase(status) && !consumed;
    }
}
