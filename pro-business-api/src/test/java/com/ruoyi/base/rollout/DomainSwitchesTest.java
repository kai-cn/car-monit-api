package com.ruoyi.base.rollout;

import static org.assertj.core.api.Assertions.assertThat;

import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.springframework.mock.env.MockEnvironment;

/**
 * 六域开关的取值与失败姿态。
 *
 * <p>核心断言只有一条：<b>任何读不懂的配置都必须落到 OFF</b>。
 * 灰度开关是最容易被手工改错的一类配置（大小写、拼写、写成 true/false），
 * 一个"看不懂就默认开"的实现，等于把误配置直接变成流量切换。
 */
class DomainSwitchesTest {

    @Test
    @DisplayName("默认全 OFF：新开关上线不改变现状")
    void defaultsToOff() {
        DomainSwitches switches = DomainSwitches.from(new MockEnvironment());
        assertThat(DomainSwitches.DOMAINS).hasSize(6);
        assertThat(switches.snapshot().values()).containsOnly(DomainSwitches.Mode.OFF);
        assertThat(switches.readable("toll")).isFalse();
    }

    @Test
    @DisplayName("三档解析：off/shadow/on，大小写不敏感，true/1 视作 on")
    void parsesThreeModes() {
        MockEnvironment env = new MockEnvironment()
                .withProperty("traffic.rollout.toll", "SHADOW")
                .withProperty("traffic.rollout.gantry", "on")
                .withProperty("traffic.rollout.boundary", "1")
                .withProperty("traffic.rollout.service_area", "off")
                .withProperty("traffic.rollout.incident", "true")
                .withProperty("traffic.rollout.equipment", "garbage");
        DomainSwitches switches = DomainSwitches.from(env);

        assertThat(switches.mode("toll")).isEqualTo(DomainSwitches.Mode.SHADOW);
        assertThat(switches.shadow("toll")).isTrue();
        assertThat(switches.mode("gantry")).isEqualTo(DomainSwitches.Mode.ON);
        assertThat(switches.mode("boundary")).isEqualTo(DomainSwitches.Mode.ON);
        assertThat(switches.mode("service_area")).isEqualTo(DomainSwitches.Mode.OFF);
        assertThat(switches.mode("incident")).isEqualTo(DomainSwitches.Mode.ON);
        assertThat(switches.mode("equipment"))
                .as("非法值必须 fail-closed")
                .isEqualTo(DomainSwitches.Mode.OFF);
    }

    @Test
    @DisplayName("未知域一律 OFF：拼错域名不该意外打开一个域")
    void unknownDomainIsOff() {
        assertThat(DomainSwitches.allOn().mode("media")).isEqualTo(DomainSwitches.Mode.OFF);
        assertThat(DomainSwitches.allOn().readable("media")).isFalse();
    }

    @Test
    @DisplayName("指标组到域的映射：overview 归门架，收费单独一域")
    void domainMapping() {
        assertThat(DomainSwitches.domainOf("highway.overview")).isEqualTo("gantry");
        assertThat(DomainSwitches.domainOf("traffic.flow")).isEqualTo("gantry");
        assertThat(DomainSwitches.domainOf("toll.summary")).isEqualTo("toll");
        assertThat(DomainSwitches.domainOf("boundary.summary")).isEqualTo("boundary");
        assertThat(DomainSwitches.domainOf("service_area.summary")).isEqualTo("service_area");
        assertThat(DomainSwitches.domainOf("traffic.incidents")).isEqualTo("incident");
        assertThat(DomainSwitches.domainOf("equipment.availability")).isEqualTo("equipment");
        assertThat(DomainSwitches.domainOf("unknown.group")).isEmpty();
        assertThat(DomainSwitches.domainOf(null)).isEmpty();
    }

    @Test
    @DisplayName("allOff/allOn 是测试与旧路径用的显式构造，语义不重叠")
    void explicitConstructors() {
        assertThat(DomainSwitches.allOff().readable("toll")).isFalse();
        assertThat(DomainSwitches.allOn().readable("toll")).isTrue();
        assertThat(DomainSwitches.allOn().shadow("toll")).isFalse();
    }
}
