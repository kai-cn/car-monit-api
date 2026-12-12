package com.ruoyi.base.v3.export.approval;

import com.ruoyi.base.auth.AuthProperties;
import com.ruoyi.base.auth.JwtVerifier;
import org.springframework.boot.autoconfigure.condition.ConditionalOnWebApplication;
import org.springframework.boot.context.properties.EnableConfigurationProperties;
import org.springframework.boot.web.servlet.FilterRegistrationBean;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.core.Ordered;

import java.net.http.HttpClient;

/**
 * 导出审批装配。
 *
 * <p>用 {@link FilterRegistrationBean} 按路径注册，而不是把过滤器做成 {@code @Component}：
 * 后者会被 Boot 自动注册到 {@code /*}，结果是连健康检查都要审批令牌。
 */
@Configuration
@EnableConfigurationProperties(ApprovalProperties.class)
@ConditionalOnWebApplication(type = ConditionalOnWebApplication.Type.SERVLET)
public class ExportApprovalConfig {

    @Bean
    public ApprovalIntrospector approvalIntrospector(AuthProperties authProperties,
                                                     ApprovalProperties approvalProperties) {
        HttpClient http = HttpClient.newBuilder()
                .connectTimeout(approvalProperties.getTimeout())
                .build();
        return new HttpApprovalIntrospector(authProperties.getApprovalIntrospectionUrl(),
                approvalProperties.getTimeout(), http);
    }

    @Bean
    public FilterRegistrationBean<ExportApprovalFilter> exportApprovalFilterRegistration(
            JwtVerifier verifier,
            ApprovalIntrospector introspector,
            AuthProperties authProperties,
            ApprovalProperties approvalProperties) {
        FilterRegistrationBean<ExportApprovalFilter> registration =
                new FilterRegistrationBean<ExportApprovalFilter>(
                        new ExportApprovalFilter(verifier, introspector, authProperties, approvalProperties));
        registration.setName("exportApprovalFilter");
        registration.setUrlPatterns(approvalProperties.getProtectedPaths());
        // 排在业务过滤器之前：审批不过的请求不该进入导出任务的任何逻辑
        registration.setOrder(Ordered.LOWEST_PRECEDENCE - 100);
        return registration;
    }
}
