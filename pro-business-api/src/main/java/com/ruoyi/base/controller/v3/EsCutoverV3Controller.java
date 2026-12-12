package com.ruoyi.base.controller.v3;

import com.ruoyi.base.service.v3.es.cutover.CutoverService;
import com.ruoyi.base.service.v3.es.cutover.ReadinessReport;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * ES 别名切换（五步门禁的 activate 步）。
 *
 * <p>与 {@code POST /api/v3/es/activate} 不是一回事：那个切的是<b>查询引擎</b>
 * （legacy/es 的路由），这个切的是<b>读别名指向哪个索引</b>（v1 → v2 的数据版本）。
 * 混用一个端点会出现"引擎切到 es 了，但别名还指着旧索引"这种半切换状态。
 *
 * <p>请求必须带 readiness 报告；不合格返回 409 且<b>别名不动</b>。
 */
@RestController
@RequestMapping("/api/v3/es/cutover")
public class EsCutoverV3Controller {

    private static final Logger log = LoggerFactory.getLogger(EsCutoverV3Controller.class);

    private final CutoverService cutoverService;

    public EsCutoverV3Controller(CutoverService cutoverService) {
        this.cutoverService = cutoverService;
    }

    /**
     * @param request {@code {alias, target, report}}；report 由
     *                {@code es_cutover.py readiness} 生成，原样贴进来
     */
    @PostMapping("/activate")
    public ResponseEntity<Map<String, Object>> activate(@RequestBody CutoverRequest request) {
        if (request == null || request.alias() == null || request.alias().isBlank()
                || request.target() == null || request.target().isBlank()) {
            Map<String, Object> body = new LinkedHashMap<String, Object>();
            body.put("activated", false);
            body.put("message", "alias 与 target 必填");
            return ResponseEntity.badRequest().body(body);
        }

        CutoverService.Result result = cutoverService.activate(
                request.alias(), request.target(), request.report());

        Map<String, Object> body = new LinkedHashMap<String, Object>();
        body.put("activated", result.activated());
        body.put("alias", result.alias());
        body.put("target", result.target());
        body.put("problems", result.problems());
        if (result.activated()) {
            return ResponseEntity.ok(body);
        }
        log.warn("[ES切换] 拒绝 activate alias={} target={}", request.alias(), request.target());
        return ResponseEntity.status(409).body(body);
    }

    /**
     * 回滚：把别名切回旧索引。
     *
     * <p>不要求 readiness 报告（出事时来不及重跑），但要求原因必填、旧索引仍在。
     * 拒绝时返回 409 且别名不动。
     */
    @PostMapping("/rollback")
    public ResponseEntity<Map<String, Object>> rollback(@RequestBody RollbackRequest request) {
        if (request == null || request.alias() == null || request.alias().isBlank()) {
            Map<String, Object> body = new LinkedHashMap<String, Object>();
            body.put("rolledBack", false);
            body.put("message", "alias 必填");
            return ResponseEntity.badRequest().body(body);
        }

        CutoverService.Result result = cutoverService.rollback(
                request.alias(), request.toIndex(), request.reason(), request.operator());

        Map<String, Object> body = new LinkedHashMap<String, Object>();
        body.put("rolledBack", result.activated());
        body.put("alias", result.alias());
        body.put("toIndex", result.target());
        body.put("problems", result.problems());
        if (result.activated()) {
            return ResponseEntity.ok(body);
        }
        log.warn("[ES切换] 拒绝 rollback alias={} to={}", request.alias(), request.toIndex());
        return ResponseEntity.status(409).body(body);
    }

    /** 请求体。{@code report} 允许缺省——缺省必然被门禁拒，这是刻意的（见 ActivationGate 第 1 条）。 */
    public record CutoverRequest(String alias, String target, ReadinessReport report) {
    }

    /** 回滚请求体：目标索引显式传入，不按命名规则猜。 */
    public record RollbackRequest(String alias, String toIndex, String reason, String operator) {
    }
}
