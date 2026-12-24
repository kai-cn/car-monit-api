package com.ruoyi.base.auth;

import org.springframework.boot.autoconfigure.condition.ConditionalOnWebApplication;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.http.HttpMethod;
import org.springframework.security.config.annotation.web.builders.HttpSecurity;
import org.springframework.security.config.annotation.web.configuration.EnableWebSecurity;
import org.springframework.security.config.http.SessionCreationPolicy;
import org.springframework.security.web.AuthenticationEntryPoint;
import org.springframework.security.web.SecurityFilterChain;
import org.springframework.security.web.access.AccessDeniedHandler;
import org.springframework.security.web.authentication.UsernamePasswordAuthenticationFilter;

import java.util.List;

/**
 * 鉴权装配（ADR-009：用 {@code SecurityFilterChain}，不复活被注释掉的 {@code SecurityInterceptor}）。
 *
 * <p>边界划法：<b>只有"给用户看"的路径要用户身份</b>。
 * <ul>
 *   <li>{@code /base/**}、{@code /api/v1/portal/**} → 必须 Bearer JWT；</li>
 *   <li>{@code /api/v3/**}、{@code /api/v1/large/export/**}、{@code /api/v1/bigscreen/**}、
 *       {@code /api/v1/internal/**} → 仍是内部端点，由 {@code InternalEndpointGuardConfig}
 *       的 {@code X-Internal-Token} 把关。backend 机器查询统一走 {@code /api/v1/internal/**}
 *       门面，不借用用户 JWT，也不放宽 {@code /base/**}。<b>本类不动它的语义</b>——那是 backend 直连的生命线，
 *       顺手改成 JWT 会让 backend 全线 401。</li>
 * </ul>
 *
 * <p>导出审批（T-03）不在这里做：它只作用于"新建/下载用户导出"这几个动作，
 * 用独立过滤器 {@code ExportApprovalFilter} 挂在这些路径上，避免把
 * "内部重跑已存在任务"也一起挡掉。
 */
@Configuration
@EnableWebSecurity
@ConditionalOnWebApplication(type = ConditionalOnWebApplication.Type.SERVLET)
public class SecurityConfig {

    @Bean
    public JwtAuthenticationFilter jwtAuthenticationFilter(JwtVerifier verifier, AuthProperties properties) {
        return new JwtAuthenticationFilter(verifier, properties);
    }

    @Bean
    public SecurityFilterChain apiSecurityFilterChain(HttpSecurity http,
                                                      JwtAuthenticationFilter jwtFilter,
                                                      AuthProperties properties) throws Exception {
        List<String> protectedPaths = properties.getProtectedPaths();

        http
                // 纯 token 鉴权，没有会话也就没有 CSRF 面
                .csrf(csrf -> csrf.disable())
                .formLogin(form -> form.disable())
                .httpBasic(basic -> basic.disable())
                .logout(logout -> logout.disable())
                .sessionManagement(session -> session.sessionCreationPolicy(SessionCreationPolicy.STATELESS))
                .authorizeHttpRequests(auth -> {
                    auth.requestMatchers(HttpMethod.OPTIONS, "/**").permitAll();
                    if (properties.isEnabled() && !protectedPaths.isEmpty()) {
                        auth.requestMatchers(protectedPaths.toArray(new String[0])).authenticated();
                    }
                    auth.anyRequest().permitAll();
                })
                .exceptionHandling(handling -> handling
                        .authenticationEntryPoint(entryPoint())
                        .accessDeniedHandler(accessDeniedHandler()))
                .addFilterBefore(jwtFilter, UsernamePasswordAuthenticationFilter.class);

        return http.build();
    }

    /** 未带/无效身份访问受保护路径：401 + ErrorBody（不是 Spring 默认的空 body）。 */
    private AuthenticationEntryPoint entryPoint() {
        return (request, response, exception) -> AuthErrorWriter.write(request, response,
                AuthException.unauthenticated("需要有效的 Portal 访问令牌"));
    }

    /** 已认证但 scope 不够：403 + ErrorBody。 */
    private AccessDeniedHandler accessDeniedHandler() {
        return (request, response, exception) -> AuthErrorWriter.write(request, response,
                AuthException.forbidden("当前账号无权访问该资源"));
    }
}
