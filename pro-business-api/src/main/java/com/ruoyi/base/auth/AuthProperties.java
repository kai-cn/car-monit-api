package com.ruoyi.base.auth;

import org.springframework.boot.context.properties.ConfigurationProperties;

import java.time.Duration;
import java.util.List;

/**
 * 身份桥配置（{@code traffic.auth.*}）。
 *
 * <p>默认值按"最小可用、出错即拒"取：{@code enabled=true}、{@code max-ttl=300s}、
 * {@code jwks-url} 为空时<b>一律 401</b>（没有公钥就验不了签，验不了签就不能放行）。
 */
@ConfigurationProperties(prefix = "traffic.auth")
public class AuthProperties {

    /** 总开关。关掉只用于本地单机联调；生产关掉等于回到无鉴权。 */
    private boolean enabled = true;

    /** 期望的签发方。 */
    private String issuer = "car-monit-bff";

    /** 期望的受众，防止 Portal 的 token 被别的服务拿去用。 */
    private String audience = "car-monit-api";

    /** 令牌最大有效期：BFF 应签 300s，API 侧再卡一道，防止签出 30 天的"长期通行证"。 */
    private Duration maxTtl = Duration.ofSeconds(300);

    /** 时钟偏移容忍。给 30s 是为了容器间 NTP 抖动，不是给人补过期的机会。 */
    private Duration clockSkew = Duration.ofSeconds(30);

    /** BFF 的 JWKS 地址。 */
    private String jwksUrl = "";

    /** JWKS 缓存时长。 */
    private Duration jwksCacheTtl = Duration.ofMinutes(5);

    /** 拉 JWKS 的超时；超时即 503，不拿旧 key 硬撑。 */
    private Duration jwksTimeout = Duration.ofSeconds(2);

    /** UUM 校验地址（opaque token → 身份）。 */
    private String uumUrl = "";

    /** UUM 超时。 */
    private Duration uumTimeout = Duration.ofSeconds(2);

    /** UUM 身份缓存时长（仅用于降延迟，不能用来扛故障）。 */
    private Duration uumCacheTtl = Duration.ofSeconds(60);

    /** UUM 健康探针间隔。探针存在的唯一目的：缓存还热着的时候也能发现 UUM 已经挂了。 */
    private Duration uumProbeInterval = Duration.ofSeconds(10);

    /**
     * 需要用户身份的路径（Ant 风格）。默认只保护 {@code /base/**} 与 {@code /api/v1/portal/**}：
     * 其余路径仍走 {@code InternalEndpointGuardConfig} 的内部令牌语义，
     * 一次性把所有接口都改成 JWT 会把 backend 直连的内部调用全部打断。
     */
    private List<String> protectedPaths = List.of("/base/**", "/api/v1/portal/**");

    /** 导出审批 introspection 地址。 */
    private String approvalIntrospectionUrl = "";

    /** 审批令牌最大有效期：业务规定 ≤600s。 */
    private Duration approvalMaxTtl = Duration.ofSeconds(600);

    public boolean isEnabled() {
        return enabled;
    }

    public void setEnabled(boolean enabled) {
        this.enabled = enabled;
    }

    public String getIssuer() {
        return issuer;
    }

    public void setIssuer(String issuer) {
        this.issuer = issuer;
    }

    public String getAudience() {
        return audience;
    }

    public void setAudience(String audience) {
        this.audience = audience;
    }

    public Duration getMaxTtl() {
        return maxTtl;
    }

    public void setMaxTtl(Duration maxTtl) {
        this.maxTtl = maxTtl;
    }

    public Duration getClockSkew() {
        return clockSkew;
    }

    public void setClockSkew(Duration clockSkew) {
        this.clockSkew = clockSkew;
    }

    public String getJwksUrl() {
        return jwksUrl;
    }

    public void setJwksUrl(String jwksUrl) {
        this.jwksUrl = jwksUrl;
    }

    public Duration getJwksCacheTtl() {
        return jwksCacheTtl;
    }

    public void setJwksCacheTtl(Duration jwksCacheTtl) {
        this.jwksCacheTtl = jwksCacheTtl;
    }

    public Duration getJwksTimeout() {
        return jwksTimeout;
    }

    public void setJwksTimeout(Duration jwksTimeout) {
        this.jwksTimeout = jwksTimeout;
    }

    public String getUumUrl() {
        return uumUrl;
    }

    public void setUumUrl(String uumUrl) {
        this.uumUrl = uumUrl;
    }

    public Duration getUumTimeout() {
        return uumTimeout;
    }

    public void setUumTimeout(Duration uumTimeout) {
        this.uumTimeout = uumTimeout;
    }

    public Duration getUumCacheTtl() {
        return uumCacheTtl;
    }

    public void setUumCacheTtl(Duration uumCacheTtl) {
        this.uumCacheTtl = uumCacheTtl;
    }

    public Duration getUumProbeInterval() {
        return uumProbeInterval;
    }

    public void setUumProbeInterval(Duration uumProbeInterval) {
        this.uumProbeInterval = uumProbeInterval;
    }

    public List<String> getProtectedPaths() {
        return protectedPaths;
    }

    public void setProtectedPaths(List<String> protectedPaths) {
        this.protectedPaths = protectedPaths == null ? List.of() : List.copyOf(protectedPaths);
    }

    public String getApprovalIntrospectionUrl() {
        return approvalIntrospectionUrl;
    }

    public void setApprovalIntrospectionUrl(String approvalIntrospectionUrl) {
        this.approvalIntrospectionUrl = approvalIntrospectionUrl;
    }

    public Duration getApprovalMaxTtl() {
        return approvalMaxTtl;
    }

    public void setApprovalMaxTtl(Duration approvalMaxTtl) {
        this.approvalMaxTtl = approvalMaxTtl;
    }
}
