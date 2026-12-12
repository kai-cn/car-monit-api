package com.ruoyi.base.service.v3.es.cutover;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 别名切换：<b>先过门禁，再一次请求切完</b>。
 *
 * <p>"一次请求"是硬要求。分两次（先 remove 再 add）会出现一个真空窗口：
 * 读别名指向不存在的索引，这期间的查询全部 404 或空结果。
 * 一次 {@code POST /_aliases} 带 remove+add 两个动作，ES 内部按原子语义处理。
 *
 * <p>门禁不通过时<b>一个请求都不发</b>，别名保持原样——这比"切了再切回来"安全得多：
 * 回滚本身也有真空窗口。
 */
public class CutoverService {

    private static final Logger log = LoggerFactory.getLogger(CutoverService.class);

    /** 真正执行切换的出口。抽出来是为了让测试能数"发了几次请求"。 */
    public interface AliasSwapper {
        void swap(Map<String, Object> body);
    }

    /**
     * @param activated 是否真的切了
     * @param problems  未切换的原因（空表示已切换）
     */
    public record Result(boolean activated, String alias, String target, List<String> problems) {
    }

    private final ActivationGate gate;
    private final AliasSwapper swapper;

    public CutoverService(ActivationGate gate, AliasSwapper swapper) {
        this.gate = gate;
        this.swapper = swapper;
    }

    public Result activate(String alias, String target, ReadinessReport report) {
        List<String> problems = gate.evaluate(report, alias, target, Instant.now());
        if (!problems.isEmpty()) {
            log.warn("[ES切换] 拒绝 activate alias={} target={}：{}", alias, target, problems);
            return new Result(false, alias, target, problems);
        }
        // 旧索引用报告的 alias_before 推出来，不用另传的 source：Python 侧没有这个字段，
        // 靠"没传就只 add"会留下两个索引同时挂别名，查询结果翻倍。
        Map<String, Object> body = plan(alias, target, report.effectiveSource());
        swapper.swap(body);
        log.info("[ES切换] 已切换 alias={} {} -> {}，attested_by={}",
                alias, report.effectiveSource(), target, report.attestedBy());
        return new Result(true, alias, target, List.of());
    }

    /**
     * 构造单次 {@code _aliases} 请求体。
     *
     * <p>{@code remove} 必须带 index：只写 {@code {"remove":{"alias":"x"}}} 在 ES 7+ 是合法的
     * （移除该别名的全部指向），但会连带移除别的索引——所以这里显式指定源索引。
     */
    static Map<String, Object> plan(String alias, String target, String source) {
        List<Map<String, Object>> actions = new ArrayList<Map<String, Object>>();
        if (source != null && !source.isBlank() && !source.equals(target)) {
            Map<String, Object> remove = new LinkedHashMap<String, Object>();
            remove.put("index", source);
            remove.put("alias", alias);
            actions.add(Map.of("remove", remove));
        }
        Map<String, Object> add = new LinkedHashMap<String, Object>();
        add.put("index", target);
        add.put("alias", alias);
        actions.add(Map.of("add", add));

        Map<String, Object> body = new LinkedHashMap<String, Object>();
        body.put("actions", actions);
        return body;
    }

    /** 断言请求体是"一次切完"的形态，供测试与自检使用。 */
    @SuppressWarnings("unchecked")
    public static boolean isAtomicSwap(Map<String, Object> body) {
        Object actions = body.get("actions");
        if (!(actions instanceof List<?> list) || list.size() > 2 || list.isEmpty()) {
            return false;
        }
        boolean hasAdd = false;
        for (Object item : list) {
            if (item instanceof Map<?, ?> map) {
                hasAdd |= map.containsKey("add");
            }
        }
        return hasAdd;
    }
}
