package com.ruoyi.base.auth;

/**
 * UUM 校验入口：把 Portal 的 opaque token 换成身份。
 *
 * <p>实现<b>必须 fail-closed</b>：任何失败都抛
 * {@link AuthErrorCode#AUTHZ_UPSTREAM_UNAVAILABLE}（503），不得返回空身份、不得返回缓存旧值。
 */
public interface UumClient {

    UumIdentity resolve(String opaqueToken);
}
