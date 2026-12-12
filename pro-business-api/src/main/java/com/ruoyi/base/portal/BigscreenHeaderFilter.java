package com.ruoyi.base.portal;

import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.springframework.web.filter.OncePerRequestFilter;

import java.io.IOException;
import java.time.Instant;

/**
 * 给冻结的 {@code /api/v1/bigscreen/stats/*} 补 6 个元数据响应头。
 *
 * <p><b>body 一个字节都不动</b>：Backend 直接反序列化裸 {@code List}/{@code VO}，
 * 往里加字段会让它当场解析失败。元数据只能走 Header。
 *
 * <p>默认值的选择是刻意的：bigscreen 当前读的是在线库，而在线库在降级阶梯里是 L2
 * （Gold 不可用时的回退），所以默认 {@code X-Degrade: L2}。
 * 报 L0 会好看得多，但那是在告诉前端"这是最优数据"——而它并不是。
 * 服务端若知道自己实际走了哪一档，可以往 request attribute 里写，这里优先取。
 */
public class BigscreenHeaderFilter extends OncePerRequestFilter {

    public static final String HDR_SOURCE = "X-Data-Source";
    public static final String HDR_AS_OF = "X-As-Of";
    public static final String HDR_AGE_MS = "X-Age-Ms";
    public static final String HDR_DEGRADE = "X-Degrade";
    public static final String HDR_CACHE = "X-Cache";
    public static final String HDR_METRIC_VERSION = "X-Metric-Version";

    /** 服务端可写这些 attribute 覆盖默认值。 */
    public static final String ATTR_SOURCE = "traffic.meta.source";
    public static final String ATTR_AS_OF = "traffic.meta.asOf";
    public static final String ATTR_DEGRADE = "traffic.meta.degrade";
    public static final String ATTR_CACHE = "traffic.meta.cache";

    private final String defaultSource;
    private final String defaultDegrade;
    private final String metricVersion;

    public BigscreenHeaderFilter(String defaultSource, String defaultDegrade, String metricVersion) {
        this.defaultSource = defaultSource;
        this.defaultDegrade = defaultDegrade;
        this.metricVersion = metricVersion;
    }

    @Override
    protected void doFilterInternal(HttpServletRequest request, HttpServletResponse response, FilterChain chain)
            throws ServletException, IOException {
        chain.doFilter(request, response);

        // 只有成功的 JSON 响应才补元数据；错误响应已有自己的错误体，别混进元数据
        if (response.getStatus() >= 400 || response.isCommitted()) {
            return;
        }
        Instant asOf = request.getAttribute(ATTR_AS_OF) instanceof Instant instant ? instant : Instant.now();
        Object source = request.getAttribute(ATTR_SOURCE);
        Object degrade = request.getAttribute(ATTR_DEGRADE);
        Object cache = request.getAttribute(ATTR_CACHE);

        response.setHeader(HDR_SOURCE, source == null ? defaultSource : String.valueOf(source));
        response.setHeader(HDR_AS_OF, asOf.toString());
        response.setHeader(HDR_AGE_MS, String.valueOf(Math.max(0,
                java.time.Duration.between(asOf, Instant.now()).toMillis())));
        response.setHeader(HDR_DEGRADE, degrade == null ? defaultDegrade : String.valueOf(degrade));
        response.setHeader(HDR_CACHE, cache == null ? "MISS" : String.valueOf(cache));
        response.setHeader(HDR_METRIC_VERSION, metricVersion);
    }
}
