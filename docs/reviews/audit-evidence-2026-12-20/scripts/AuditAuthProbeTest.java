package com.ruoyi;

/*
 * 复现 E-5：/api/v1/large/** 鉴权真空 + /api/v1/large/export/submit 绕过审批。
 *
 * 审查时以临时测试文件方式加入 pro-business-api 运行，跑完已删除；
 * 为可复现保留在此。使用前置：
 *   1) pro-business-api/pom.xml 增加 test 依赖
 *      org.springframework.boot:spring-boot-webmvc-test（Boot 4 的 @AutoConfigureMockMvc 在此包）
 *   2) mvn -B -pl pro-business-api -am -Dtest=AuditAuthProbeTest -DfailIfNoTests=false test
 *
 * 期望输出：
 *   [PROBE] GET  /api/v1/portal/**            -> 401   （对照：JWT 生效）
 *   [PROBE] GET  /api/v1/large/snapshot       -> 400   （未被鉴权拦截，进入控制器）
 *   [PROBE] POST /api/v1/large/export/submit  -> 400   （带内部令牌、无审批令牌）
 *   [PROBE] POST /api/v3/export/full          -> 403   （对照：审批过滤器生效）
 */

import org.junit.jupiter.api.Test;
import org.mockito.Mockito;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Primary;
import org.springframework.http.MediaType;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.MvcResult;

import javax.sql.DataSource;

import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

@SpringBootTest(
        webEnvironment = SpringBootTest.WebEnvironment.MOCK,
        properties = {
                "spring.kafka.bootstrap-servers=127.0.0.1:9092",
                "traffic.security.internal-token=probe-token",
                "traffic.auth.enabled=true",
                "traffic.auth.jwks-url=",
                "spring.autoconfigure.exclude="
                        + "com.baomidou.dynamic.datasource.spring.boot.autoconfigure.DynamicDataSourceAutoConfiguration,"
                        + "org.springframework.boot.jdbc.autoconfigure.DataSourceAutoConfiguration,"
                        + "org.springframework.boot.jdbc.autoconfigure.DataSourceInitializationAutoConfiguration,"
                        + "org.springframework.boot.data.redis.autoconfigure.RedisAutoConfiguration,"
                        + "org.springframework.boot.data.redis.autoconfigure.RedisRepositoriesAutoConfiguration,"
                        + "com.dtflys.forest.autoconfigure.ForestAutoConfiguration"
        })
@AutoConfigureMockMvc
class AuditAuthProbeTest {

    private static final String EXTERNAL_IP = "203.0.113.9";

    @TestConfiguration
    static class StubDataSourceConfig {
        @Bean
        @Primary
        DataSource dataSource() {
            return Mockito.mock(DataSource.class);
        }
    }

    @Autowired
    private MockMvc mvc;

    private MvcResult call(org.springframework.test.web.servlet.RequestBuilder rb) throws Exception {
        return mvc.perform(rb).andReturn();
    }

    @Test
    void probe() throws Exception {
        MvcResult portal = call(get("/api/v1/portal/metrics/list")
                .with(req -> { req.setRemoteAddr(EXTERNAL_IP); return req; }));
        System.out.println("[PROBE] GET /api/v1/portal/** -> " + portal.getResponse().getStatus());

        MvcResult large = call(get("/api/v1/large/snapshot")
                .with(req -> { req.setRemoteAddr(EXTERNAL_IP); return req; }));
        System.out.println("[PROBE] GET /api/v1/large/snapshot -> " + large.getResponse().getStatus());

        MvcResult submit = call(post("/api/v1/large/export/submit")
                .header("X-Internal-Token", "probe-token")
                .contentType(MediaType.APPLICATION_JSON)
                .content("{}")
                .with(req -> { req.setRemoteAddr(EXTERNAL_IP); return req; }));
        System.out.println("[PROBE] POST /api/v1/large/export/submit (internal token, no approval) -> "
                + submit.getResponse().getStatus());

        MvcResult full = call(post("/api/v3/export/full")
                .header("X-Internal-Token", "probe-token")
                .contentType(MediaType.APPLICATION_JSON)
                .content("{}")
                .with(req -> { req.setRemoteAddr(EXTERNAL_IP); return req; }));
        System.out.println("[PROBE] POST /api/v3/export/full (internal token, no approval) -> "
                + full.getResponse().getStatus());

        status().isUnauthorized().match(portal);
        if (large.getResponse().getStatus() == 401 || large.getResponse().getStatus() == 403) {
            throw new AssertionError("/api/v1/large/snapshot 被拦截，结论不成立");
        }
        if (submit.getResponse().getStatus() == 403 || submit.getResponse().getStatus() == 401) {
            throw new AssertionError("export/submit 被审批/鉴权拦截，结论不成立");
        }
        status().isForbidden().match(full);
    }
}
