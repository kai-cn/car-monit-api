package com.ruoyi.base.service.v3.es.cutover;

/**
 * 切换审计：谁、在什么时候、把哪个别名从哪个索引切到了哪个索引、为什么。
 *
 * <p>切换是"几分钟动作、几小时后果"的操作。没有审计，事后只能看到
 * "别名现在指向 v2"，看不出是计划内切换还是某人手工回滚过——
 * 而这两种情况在复盘时的处置完全不同。
 */
@FunctionalInterface
public interface CutoverAudit {

    /**
     * @param event    ACTIVATE / ROLLBACK
     * @param alias    别名
     * @param from     切换前索引（可能为空）
     * @param to       切换后索引
     * @param operator 操作人（来自鉴权主体或变更单）
     * @param reason   原因/变更单号；回滚时必填
     */
    void record(String event, String alias, String from, String to, String operator, String reason);

    static CutoverAudit noop() {
        return (event, alias, from, to, operator, reason) -> {
        };
    }
}
