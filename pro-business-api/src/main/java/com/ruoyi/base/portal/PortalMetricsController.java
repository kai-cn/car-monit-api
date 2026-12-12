package com.ruoyi.base.portal;

import jakarta.servlet.http.HttpServletRequest;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.Map;

/**
 * Portal 指标与查询接口（10 个端点，见 {@link PortalEndpoint}）。
 *
 * <p><b>一个 handler 服务十个路径</b>，路径由 {@link PortalEndpoint#fromPath} 反查。
 * 十个几乎相同的 {@code @PostMapping} 方法带来的唯一好处是"每个端点能写不同注解"，
 * 而这里的差异全在 {@link PortalQueryValidator.Kind} 上——把它放在枚举里，
 * 增删端点时不会出现"加了路径忘了加校验"。
 *
 * <p>旧 {@code /api/v1/bigscreen/stats/*} <b>一行没动</b>：那边 body 冻结，
 * 元数据只走 Header，由 {@link BigscreenHeaderFilter} 补。
 */
@RestController
@RequestMapping("/api/v1/portal")
public class PortalMetricsController {

    private final PortalMetricsService service;

    public PortalMetricsController(PortalMetricsService service) {
        this.service = service;
    }

    @PostMapping({"/metrics/**", "/events/search", "/vehicles/trajectory"})
    public ResponseEntity<Map<String, Object>> query(@RequestBody(required = false) MetricsQuery body,
                                                     HttpServletRequest request) {
        PortalEndpoint endpoint = PortalEndpoint.fromPath(requestPath(request));
        if (endpoint == null) {
            throw new PortalException(PortalErrorCode.NOT_FOUND,
                    "未知的 Portal 端点：" + requestPath(request));
        }
        return ResponseEntity.ok(service.query(endpoint.metricGroup(), body, endpoint.kind(), request));
    }

    /** 去掉 context-path，只留契约里的路径。 */
    private static String requestPath(HttpServletRequest request) {
        String uri = request.getRequestURI();
        String context = request.getContextPath();
        if (context != null && !context.isEmpty() && uri.startsWith(context)) {
            return uri.substring(context.length());
        }
        return uri;
    }
}
