package com.ruoyi.base.rollout;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import org.springframework.core.env.Environment;

/**
 * 六域灰度开关（T-21）。
 *
 * <p>为什么要有"域"这一层：整站级开关只有开/关两档，出问题时只能全站回退；
 * 按域切开后，"收费口径不对"只需要关收费域，门架流量照常。
 *
 * <p>三个档位：
 * <ul>
 *   <li>{@link Mode#OFF}：域关闭，请求直接 503（<b>默认</b>）。</li>
 *   <li>{@link Mode#SHADOW}：读新链路，同时与旧链路比对（影子期）。</li>
 *   <li>{@link Mode#ON}：读新链路，不再比对（稳态）。</li>
 * </ul>
 *
 * <p>默认 OFF 而不是 ON：新开关上线时必须"不改变现状"。默认 ON 的开关等于
 * 一次静默的流量切换，出事时没人能说清"什么时候开始用新链路的"。
 *
 * <p>域清单与 {@code 16-灰度Runbook与六域开关.md} 一一对应，由
 * {@code tools/unified-platform/runbook_check.py} 在 CI 校验；改这里不改文档会红。
 */
public final class DomainSwitches {

    /** 六个业务域；顺序即灰度顺序（先简单后复杂）。 */
    public static final List<String> DOMAINS = List.of(
            "gantry", "toll", "boundary", "service_area", "incident", "equipment");

    private final Map<String, Mode> modes;

    private DomainSwitches(Map<String, Mode> modes) {
        this.modes = Map.copyOf(modes);
    }

    public enum Mode {
        OFF,
        SHADOW,
        ON;

        /** 大小写不敏感；非法值一律 OFF（fail-closed），并在调用处记录。 */
        public static Mode parse(String raw) {
            if (raw == null) {
                return OFF;
            }
            return switch (raw.trim().toLowerCase(Locale.ROOT)) {
                case "on", "true", "1" -> ON;
                case "shadow" -> SHADOW;
                default -> OFF;
            };
        }
    }

    /** 从配置读取：{@code traffic.rollout.<domain>=off|shadow|on}，缺省 OFF。 */
    public static DomainSwitches from(Environment environment) {
        Map<String, Mode> parsed = new LinkedHashMap<String, Mode>();
        for (String domain : DOMAINS) {
            String raw = environment == null ? null : environment.getProperty("traffic.rollout." + domain);
            parsed.put(domain, Mode.parse(raw));
        }
        return new DomainSwitches(parsed);
    }

    /** 全开：仅供测试与"开关未接入"的旧路径，生产不要用。 */
    public static DomainSwitches allOn() {
        Map<String, Mode> all = new LinkedHashMap<String, Mode>();
        DOMAINS.forEach(d -> all.put(d, Mode.ON));
        return new DomainSwitches(all);
    }

    public static DomainSwitches allOff() {
        Map<String, Mode> all = new LinkedHashMap<String, Mode>();
        DOMAINS.forEach(d -> all.put(d, Mode.OFF));
        return new DomainSwitches(all);
    }

    /** 未知域返回 OFF：拼错的域名不该意外打开一个域。 */
    public Mode mode(String domain) {
        return modes.getOrDefault(domain, Mode.OFF);
    }

    /** 该域是否允许对外提供数据。 */
    public boolean readable(String domain) {
        return mode(domain) != Mode.OFF;
    }

    /** 该域是否处于影子期（读新链路 + 比对旧链路）。 */
    public boolean shadow(String domain) {
        return mode(domain) == Mode.SHADOW;
    }

    /**
     * 指标组 → 域。{@code highway.overview} 归属 {@code gantry}：
     * 它的主指标是门架流量，收费金额只是同屏展示的一个字段。
     */
    public static String domainOf(String metricGroup) {
        if (metricGroup == null || metricGroup.isBlank()) {
            return "";
        }
        return switch (metricGroup) {
            case "highway.overview", "traffic.flow", "traffic.rank" -> "gantry";
            case "toll.summary" -> "toll";
            case "boundary.summary" -> "boundary";
            case "service_area.summary" -> "service_area";
            case "traffic.incidents" -> "incident";
            case "equipment.availability" -> "equipment";
            default -> "";
        };
    }

    public Map<String, Mode> snapshot() {
        return modes;
    }
}
