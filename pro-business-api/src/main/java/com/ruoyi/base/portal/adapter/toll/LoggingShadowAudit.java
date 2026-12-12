package com.ruoyi.base.portal.adapter.toll;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * 结构化日志审计：一行一条，字段顺序固定，便于日志平台按 {@code PORTAL_SHADOW} 建索引。
 *
 * <p>不打印查询体与机构列表：机构码属于业务敏感信息，日志里只需要能定位到"哪组、哪个字段、差多少"。
 */
public class LoggingShadowAudit implements ShadowAudit {

    private static final Logger log = LoggerFactory.getLogger(LoggingShadowAudit.class);

    @Override
    public void record(ShadowComparison c) {
        log.info("PORTAL_SHADOW group={} field={} gold={} legacy={} diff={} tol={} verdict={}",
                c.group(), c.field(), c.gold(), c.legacy(), c.diff(), c.tolerance(), c.verdict());
    }
}
