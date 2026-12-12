package com.ruoyi.base.v3.export.approval;

import org.springframework.boot.context.properties.ConfigurationProperties;

import java.time.Duration;
import java.util.List;

/**
 * 导出审批配置（{@code traffic.auth.approval.*}）。
 *
 * <p>{@code enabled} 默认 <b>true</b>：安全开关的默认值必须是"关着门"，
 * 否则一次漏配就是全网可导出。灰度期需要临时放开时显式设 {@code false}，
 * 并在变更单里写明何时收回。
 */
@ConfigurationProperties(prefix = "traffic.auth.approval")
public class ApprovalProperties {

    /** 是否强制审批。 */
    private boolean enabled = true;

    /** 需要审批的路径（Ant 风格）。 */
    private List<String> protectedPaths = List.of(
            "/api/v3/export/full",
            "/api/v3/export/display",
            "/api/v1/large/export/download/*");

    /** 审批令牌必须携带的 scope。 */
    private String requiredScope = "lake:export";

    /** introspection 超时。 */
    private Duration timeout = Duration.ofSeconds(2);

    public boolean isEnabled() {
        return enabled;
    }

    public void setEnabled(boolean enabled) {
        this.enabled = enabled;
    }

    public List<String> getProtectedPaths() {
        return protectedPaths;
    }

    public void setProtectedPaths(List<String> protectedPaths) {
        this.protectedPaths = protectedPaths == null ? List.of() : List.copyOf(protectedPaths);
    }

    public String getRequiredScope() {
        return requiredScope;
    }

    public void setRequiredScope(String requiredScope) {
        this.requiredScope = requiredScope;
    }

    public Duration getTimeout() {
        return timeout;
    }

    public void setTimeout(Duration timeout) {
        this.timeout = timeout;
    }
}
