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
    private final AliasInspector inspector;
    private final CutoverAudit audit;

    /** 兼容旧装配：只有 activate 可用，rollback 会拒绝（没有探测能力就不该动回滚）。 */
    public CutoverService(ActivationGate gate, AliasSwapper swapper) {
        this(gate, swapper, null, CutoverAudit.noop());
    }

    public CutoverService(ActivationGate gate, AliasSwapper swapper,
                          AliasInspector inspector, CutoverAudit audit) {
        this.gate = gate;
        this.swapper = swapper;
        this.inspector = inspector;
        this.audit = audit == null ? CutoverAudit.noop() : audit;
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
        audit.record("ACTIVATE", alias, report.effectiveSource(), target,
                report.attestedBy(), "readiness ok, mapping_version=" + report.mappingVersion());
        return new Result(true, alias, target, List.of());
    }

    /**
     * 回滚：把别名切回旧索引，<b>同样是一次 {@code _aliases}</b>。
     *
     * <p>与 activate 的区别是门禁不同——回滚不要求 readiness 报告（出事时来不及重跑），
     * 但要求三件事：<b>原因必填</b>、<b>现状可确认</b>、<b>旧索引还在</b>。
     * 第三件是 7 天保留期的存在意义：超过保留期就只能重建，回滚不是万能按钮。
     *
     * <p>拒绝时一个请求都不发，别名保持原样——"回滚失败"本身也会造成真空窗口。
     *
     * @param alias    别名
     * @param toIndex  要切回的旧索引（不能靠猜：v1/v2/v3 命名规则将来会变）
     * @param reason   回滚原因/故障单号，必填
     * @param operator 操作人
     */
    public Result rollback(String alias, String toIndex, String reason, String operator) {
        List<String> problems = new ArrayList<String>();
        if (alias == null || alias.isBlank()) {
            problems.add("alias 必填");
        }
        if (toIndex == null || toIndex.isBlank()) {
            problems.add("回滚目标索引必填（不接受按命名规则猜）");
        }
        if (reason == null || reason.isBlank()) {
            problems.add("回滚原因必填（变更单/故障单号）");
        }
        if (inspector == null) {
            problems.add("未配置别名探测能力，拒绝回滚");
        }
        if (!problems.isEmpty()) {
            log.warn("[ES切换] 拒绝 rollback alias={} to={}：{}", alias, toIndex, problems);
            return new Result(false, alias, toIndex, problems);
        }

        List<String> current = inspector.indicesOf(alias);
        if (current.isEmpty()) {
            problems.add("别名 " + alias + " 当前未指向任何索引，无法确认回滚起点");
        } else if (current.size() > 1) {
            // 多指向意味着此前有人手工改过，回滚目标不确定，必须人工介入
            problems.add("别名 " + alias + " 当前指向多个索引 " + current + "，需人工确认后再回滚");
        }
        if (!problems.isEmpty()) {
            log.warn("[ES切换] 拒绝 rollback alias={}：{}", alias, problems);
            return new Result(false, alias, toIndex, problems);
        }

        String from = current.get(0);
        if (from.equals(toIndex)) {
            // 幂等：已经在旧索引上，不重复发请求（重发一次就是多一次真空窗口）
            log.info("[ES切换] 别名 {} 已指向 {}，回滚无需执行", alias, toIndex);
            return new Result(false, alias, toIndex, List.of("别名已指向目标索引，无需回滚"));
        }
        if (!inspector.exists(toIndex)) {
            problems.add("旧索引 " + toIndex + " 已不存在（可能超过 7 天保留期），回滚不可用，请走重建");
            log.warn("[ES切换] 拒绝 rollback alias={} to={}：{}", alias, toIndex, problems);
            return new Result(false, alias, toIndex, problems);
        }

        swapper.swap(plan(alias, toIndex, from));
        log.warn("[ES切换] 已回滚 alias={} {} -> {}，operator={} reason={}",
                alias, from, toIndex, operator, reason);
        audit.record("ROLLBACK", alias, from, toIndex,
                operator == null || operator.isBlank() ? "unknown" : operator, reason);
        return new Result(true, alias, toIndex, List.of());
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
