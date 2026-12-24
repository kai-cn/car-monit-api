package com.ruoyi.base.auth;

import static org.assertj.core.api.Assertions.assertThat;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

import java.security.KeyPair;
import java.util.List;

import com.ruoyi.base.config.InternalEndpointGuardConfig;
import com.ruoyi.base.controller.InternalTrafficQueryController;
import com.ruoyi.base.controller.OdsRtSzdnSnapshotFlowAddcodeController;
import com.ruoyi.base.controller.OdsSzdnGantryController;
import com.ruoyi.base.controller.SysUtilController;
import com.ruoyi.base.domain.CarParaVO;
import com.ruoyi.base.domain.OdsRtSzdnSnapshotFlowAddcode;
import com.ruoyi.common.core.page.TableDataInfo;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.security.web.FilterChainProxy;
import org.springframework.test.context.TestPropertySource;
import org.springframework.test.context.junit.jupiter.web.SpringJUnitWebConfig;
import org.springframework.test.context.web.WebAppConfiguration;
import org.springframework.test.util.ReflectionTestUtils;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.setup.MockMvcBuilders;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.context.WebApplicationContext;
import org.springframework.web.servlet.config.annotation.EnableWebMvc;

/**
 * 机器内部门面与用户 JWT 边界测试：
 * 1) /base/** 仍然只认 Portal JWT，X-Internal-Token 不能当用户身份；
 * 2) /api/v1/internal/** 只认有效 X-Internal-Token（用户 JWT 也不能替代）；
 * 3) 门面本身的方法把参数原样委托给既有业务 Controller（不重复实现业务逻辑）；
 * 4) /api/v1/bigscreen/** 按 SecurityConfig 注释纳入内部令牌守卫。
 */
@SpringJUnitWebConfig(classes = {SecurityConfig.class, AuthConfig.class, InternalTrafficAuthzTest.ProbeConfig.class})
@WebAppConfiguration
@TestPropertySource(properties = {
        "traffic.auth.enabled=true",
        "traffic.auth.protected-paths=/base/**,/api/v1/portal/**"
})
class InternalTrafficAuthzTest {

    private static final String KID = "bff-test";
    private static final KeyPair PAIR = TestJwt.keyPair();
    private static final String INTERNAL_TOKEN = "machine-test-token-0123456789";

    @Autowired
    private WebApplicationContext context;

    @Autowired
    private FilterChainProxy springSecurityFilterChain;

    private MockMvc mvc;

    @BeforeEach
    void setUp() {
        mvc = MockMvcBuilders.webAppContextSetup(context)
                .addFilters(springSecurityFilterChain)
                .build();
        SecurityContextHolder.clearContext();
    }

    @Test
    @DisplayName("/base/** 语义不变：只带 X-Internal-Token 仍 401")
    void baseStillRejectsInternalToken() throws Exception {
        mvc.perform(get("/base/sysutil/carTrackQueryByCarNo")
                        .header("X-Internal-Token", INTERNAL_TOKEN))
                .andExpect(status().isUnauthorized());
    }

    @Test
    @DisplayName("/api/v1/internal/** 守卫：无令牌/错令牌 403，有效令牌放行")
    void internalGuardEnforcesTokenOnInternalPaths() throws Exception {
        mvc.perform(get("/api/v1/internal/ping")).andExpect(status().isForbidden());
        mvc.perform(get("/api/v1/internal/ping").header("X-Internal-Token", "wrong"))
                .andExpect(status().isForbidden());
        mvc.perform(get("/api/v1/internal/ping").header("X-Internal-Token", INTERNAL_TOKEN))
                .andExpect(status().isOk());
        mvc.perform(get("/public/ping")).andExpect(status().isOk());
    }

    @Test
    @DisplayName("内部门面路径：用户 JWT 不能替代机器令牌")
    void userJwtDoesNotBypassMachineGuard() throws Exception {
        String jwt = TestJwt.token(PAIR, KID).sign();
        mvc.perform(get("/api/v1/internal/ping")
                        .header("Authorization", "Bearer " + jwt))
                .andExpect(status().isForbidden());
        mvc.perform(get("/api/v1/internal/ping")
                        .header("Authorization", "Bearer " + jwt)
                        .header("X-Internal-Token", INTERNAL_TOKEN))
                .andExpect(status().isOk());
    }

    @Test
    @DisplayName("/api/v1/bigscreen/** 纳入内部令牌守卫")
    void bigscreenGuardedByInternalToken() throws Exception {
        mvc.perform(get("/api/v1/bigscreen/ping")).andExpect(status().isForbidden());
        mvc.perform(get("/api/v1/bigscreen/ping")
                        .header("X-Internal-Token", INTERNAL_TOKEN))
                .andExpect(status().isOk());
    }

    @Test
    @DisplayName("InternalTrafficQueryController 门面委托与只读映射检查")
    void facadeDelegatesWithoutSpringAutowiring() throws Exception {
        InternalTrafficQueryController facade = new InternalTrafficQueryController();
        SysUtilController sysUtil = mock(SysUtilController.class);
        OdsRtSzdnSnapshotFlowAddcodeController snapshot = mock(OdsRtSzdnSnapshotFlowAddcodeController.class);
        OdsSzdnGantryController gantry = mock(OdsSzdnGantryController.class);
        ReflectionTestUtils.setField(facade, "sysUtilController", sysUtil);
        ReflectionTestUtils.setField(facade, "snapshotController", snapshot);
        ReflectionTestUtils.setField(facade, "gantryController", gantry);

        TableDataInfo expected = new TableDataInfo();
        when(sysUtil.carTrackQueryByCarNo(any(CarParaVO.class))).thenReturn(expected);
        CarParaVO query = new CarParaVO();
        query.setCarNo("赣A12345");
        assertThat(facade.carTrackByCarNo(query)).isSameAs(expected);
        verify(sysUtil).carTrackQueryByCarNo(query);

        when(snapshot.getEarliestSnapshottime()).thenReturn(1766572800000L);
        assertThat(facade.snapshotEarliestTime()).isEqualTo(1766572800000L);

        when(snapshot.list(any(OdsRtSzdnSnapshotFlowAddcode.class))).thenReturn(expected);
        assertThat(facade.snapshotList(new OdsRtSzdnSnapshotFlowAddcode())).isSameAs(expected);

        when(gantry.getListAll()).thenReturn(List.of());
        assertThat(facade.gantryListAll()).isNotNull();

        long writeMappings = java.util.Arrays.stream(InternalTrafficQueryController.class.getDeclaredMethods())
                .map(m -> m.getAnnotation(org.springframework.web.bind.annotation.GetMapping.class))
                .filter(java.util.Objects::nonNull)
                .flatMap(a -> java.util.Arrays.stream(a.value()))
                .filter(p -> p.contains("saveRedis") || p.contains("syncTrack") || p.contains("syncSuspiciousCar")
                        || p.contains("changeTrailInfo"))
                .count();
        assertThat(writeMappings).isZero();
    }

    @Configuration
    @EnableWebMvc
    static class ProbeConfig {

        @Bean
        JwksProvider jwksProvider() {
            return new StaticJwksProvider(KID, PAIR.getPublic());
        }

        @Bean
        JwtVerifier jwtVerifier(JwksProvider jwksProvider, AuthProperties properties) {
            return new Rs256JwtVerifier(jwksProvider, properties);
        }

        @Bean
        AuthExceptionHandler authExceptionHandler() {
            return new AuthExceptionHandler();
        }

        @Bean
        InternalEndpointGuardConfig internalEndpointGuardConfig() {
            return new InternalEndpointGuardConfig(INTERNAL_TOKEN);
        }

        @Bean
        ProbeController probeController() {
            return new ProbeController();
        }
    }

    @RestController
    static class ProbeController {
        @GetMapping({"/api/v1/internal/ping", "/base/sysutil/carTrackQueryByCarNo",
                "/api/v1/bigscreen/ping", "/api/v3/ping", "/public/ping"})
        String ok() {
            return "ok";
        }
    }
}
