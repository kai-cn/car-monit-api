package com.ruoyi.base.auth;

import org.springframework.boot.context.properties.EnableConfigurationProperties;
import org.springframework.context.annotation.Configuration;

/**
 * 鉴权配置绑定。
 *
 * <p>单独一个类、<b>不带 web 条件</b>：{@link HttpJwksProvider}、{@link HttpUumClient}
 * 是普通 {@code @Component}，在没有 Servlet 容器的场景（离线任务、上下文冒烟测试）里
 * 也会被创建。把绑定挂在 {@link SecurityConfig} 上，那些场景就会因为缺
 * {@code AuthProperties} 直接起不来——这类失败信息看起来像"鉴权坏了"，
 * 实际是"配置类被条件挡住了"，很容易查错方向。
 */
@Configuration
@EnableConfigurationProperties(AuthProperties.class)
public class AuthConfig {
}
