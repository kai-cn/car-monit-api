package com.ruoyi.base.portal;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

import jakarta.servlet.http.HttpServletRequest;
import java.time.Instant;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.springframework.http.HttpStatus;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.MvcResult;
import org.springframework.test.web.servlet.setup.MockMvcBuilders;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.server.ResponseStatusException;

/**
 * 冻结端点的 6 个元数据头。
 *
 * <p>第一断言是 <b>body 字节级不变</b>：Backend 直接反序列化裸 VO，
 * 多一个字段它就解析失败。元数据只能走 Header，这条底线用测试钉住。
 */
class BigscreenHeaderFilterTest {

    private static final String FROZEN_BODY = "[{\"name\":\"G3601\",\"flow\":120}]";

    private final MockMvc mvc = MockMvcBuilders
            .standaloneSetup(new FrozenController())
            .addFilter(new BigscreenHeaderFilter("ONLINE_DB", "L2", "v1.0.0"))
            .build();

    @Test
    @DisplayName("成功响应：body 不变，6 个头齐全")
    void headersAddedWithoutTouchingBody() throws Exception {
        MvcResult result = mvc.perform(get("/api/v1/bigscreen/stats/escape"))
                .andExpect(status().isOk())
                .andReturn();

        assertThat(result.getResponse().getContentAsString()).isEqualTo(FROZEN_BODY);
        assertThat(result.getResponse().getHeader(BigscreenHeaderFilter.HDR_SOURCE)).isEqualTo("ONLINE_DB");
        assertThat(result.getResponse().getHeader(BigscreenHeaderFilter.HDR_DEGRADE)).isEqualTo("L2");
        assertThat(result.getResponse().getHeader(BigscreenHeaderFilter.HDR_CACHE)).isEqualTo("MISS");
        assertThat(result.getResponse().getHeader(BigscreenHeaderFilter.HDR_METRIC_VERSION)).isEqualTo("v1.0.0");
        assertThat(Instant.parse(result.getResponse().getHeader(BigscreenHeaderFilter.HDR_AS_OF))).isNotNull();
        assertThat(Integer.parseInt(result.getResponse().getHeader(BigscreenHeaderFilter.HDR_AGE_MS)))
                .isGreaterThanOrEqualTo(0);
    }

    @Test
    @DisplayName("服务端给了真实元数据就用真实值，不用默认值")
    void attributesOverrideDefaults() throws Exception {
        MvcResult result = mvc.perform(get("/api/v1/bigscreen/stats/escape").param("meta", "1"))
                .andExpect(status().isOk())
                .andReturn();

        assertThat(result.getResponse().getHeader(BigscreenHeaderFilter.HDR_SOURCE)).isEqualTo("GOLD_DWS");
        assertThat(result.getResponse().getHeader(BigscreenHeaderFilter.HDR_DEGRADE)).isEqualTo("L0");
        assertThat(result.getResponse().getHeader(BigscreenHeaderFilter.HDR_CACHE)).isEqualTo("HIT");
        // age 是"现在 - asOf"，两次取时钟之间可能跨 1ms；断言"是一个很小的非负数"，
        // 而不是死等 0——写死 0 会让这条用例在负载高的机器上随机红。
        assertThat(Integer.parseInt(result.getResponse().getHeader(BigscreenHeaderFilter.HDR_AGE_MS)))
                .isBetween(0, 1_000);
    }

    @Test
    @DisplayName("错误响应不补元数据（错误体自带语义，混进来只会让人误判有数据）")
    void errorResponsesGetNoMetadata() throws Exception {
        MvcResult result = mvc.perform(get("/api/v1/bigscreen/stats/escape").param("fail", "1"))
                .andExpect(status().isBadRequest())
                .andReturn();

        assertThat(result.getResponse().getHeader(BigscreenHeaderFilter.HDR_SOURCE)).isNull();
        assertThat(result.getResponse().getHeader(BigscreenHeaderFilter.HDR_AS_OF)).isNull();
    }

    @RestController
    static class FrozenController {

        @GetMapping("/api/v1/bigscreen/stats/escape")
        String escape(HttpServletRequest request) {
            if ("1".equals(request.getParameter("fail"))) {
                throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "bad");
            }
            if ("1".equals(request.getParameter("meta"))) {
                request.setAttribute(BigscreenHeaderFilter.ATTR_SOURCE, "GOLD_DWS");
                request.setAttribute(BigscreenHeaderFilter.ATTR_DEGRADE, "L0");
                request.setAttribute(BigscreenHeaderFilter.ATTR_CACHE, "HIT");
                request.setAttribute(BigscreenHeaderFilter.ATTR_AS_OF, Instant.now());
            }
            return FROZEN_BODY;
        }
    }
}
