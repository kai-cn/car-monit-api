package com.ruoyi.base.auth;

import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.springframework.security.authentication.UsernamePasswordAuthenticationToken;
import org.springframework.security.core.GrantedAuthority;
import org.springframework.security.core.authority.SimpleGrantedAuthority;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.security.web.authentication.WebAuthenticationDetailsSource;
import org.springframework.web.filter.OncePerRequestFilter;

import java.io.IOException;
import java.util.ArrayList;
import java.util.List;

/**
 * 从 {@code Authorization: Bearer <jwt>} 建立 SecurityContext。
 *
 * <p>三条行为约定：
 * <ol>
 *   <li>没有 Bearer 头就<b>什么都不做</b>，交给后面的授权规则决定 401 还是放行——
 *       这里直接 401 会把 {@code /actuator/health} 也打死；</li>
 *   <li>带了 Bearer 但验签不过，<b>立刻 401</b>，不继续往下走。带着坏 token 继续，
 *       后续逻辑就可能在没有身份的情况下跑出数据；</li>
 *   <li><b>不认 {@code X-Internal-Token}</b>。共享令牌是机器身份，不是用户身份，
 *       让它建立 SecurityContext 等于给了运维脚本一个万能账号。</li>
 * </ol>
 */
public class JwtAuthenticationFilter extends OncePerRequestFilter {

    public static final String BEARER_PREFIX = "Bearer ";

    private final JwtVerifier verifier;
    private final AuthProperties properties;

    public JwtAuthenticationFilter(JwtVerifier verifier, AuthProperties properties) {
        this.verifier = verifier;
        this.properties = properties;
    }

    @Override
    protected void doFilterInternal(HttpServletRequest request, HttpServletResponse response, FilterChain chain)
            throws ServletException, IOException {
        if (!properties.isEnabled()) {
            chain.doFilter(request, response);
            return;
        }
        String header = request.getHeader("Authorization");
        if (header == null || !header.startsWith(BEARER_PREFIX)) {
            chain.doFilter(request, response);
            return;
        }
        String token = header.substring(BEARER_PREFIX.length()).trim();
        try {
            PortalPrincipal principal = verifier.verify(token);
            UsernamePasswordAuthenticationToken authentication =
                    new UsernamePasswordAuthenticationToken(principal, null, authorities(principal));
            authentication.setDetails(new WebAuthenticationDetailsSource().buildDetails(request));
            SecurityContextHolder.getContext().setAuthentication(authentication);
        } catch (AuthException e) {
            SecurityContextHolder.clearContext();
            AuthErrorWriter.write(request, response, e);
            return;
        }
        chain.doFilter(request, response);
    }

    private static List<GrantedAuthority> authorities(PortalPrincipal principal) {
        List<GrantedAuthority> authorities = new ArrayList<GrantedAuthority>();
        for (String scope : principal.scopes()) {
            authorities.add(new SimpleGrantedAuthority("SCOPE_" + scope));
        }
        return authorities;
    }
}
