/**
 * 身份桥：BFF RS256 JWT 签发与 API 侧验签、org scope 求交。
 *
 * <p><b>归属</b>：A-身份 / T-02、T-03。详见 {@code docs/unified-platform/write-domains.md}。
 *
 * <p><b>链路</b>：{@code UUM opaque token → BFF 校验 → UUM 全量 org-scopes
 * → 签 RS256 JWT（exp≤300s）→ API JWKS 验签 → org scope 求交}。
 *
 * <p><b>三条铁律</b>：
 * <ol>
 *   <li><b>fail-closed</b>：UUM 不可用时即使缓存未过期也必须 503，不得放行</li>
 *   <li>{@code orgScopes=[]} → 403；{@code orgCodes} 越界 → 403</li>
 *   <li>共享 {@code X-Internal-Token} 不得当作用户身份（它只能重跑已存在的运维任务）</li>
 * </ol>
 *
 * <p><b>历史包袱</b>：{@code pro-base-common} 里有一个整个文件被注释掉的
 * {@code SecurityInterceptor}，配套 {@code @PermissionAnon}/{@code @ValidHeader}
 * 注解从未被任何 Controller 使用。那是死骨架，<b>不要试图"修好它"</b>——
 * 按 ADR-009 用 Spring Security 的 {@code SecurityFilterChain} 重新实现，
 * 死代码单独提交删除并在 PR 说明里写清楚。
 *
 * @author A-身份
 * @since T-00（骨架）；T-02 实现
 */
package com.ruoyi.base.auth;
