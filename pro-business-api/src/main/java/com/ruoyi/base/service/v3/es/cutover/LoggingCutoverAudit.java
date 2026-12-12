package com.ruoyi.base.service.v3.es.cutover;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/** 切换审计的日志实现：一行一条，字段固定，便于按 {@code ES_CUTOVER} 建索引。 */
public class LoggingCutoverAudit implements CutoverAudit {

    private static final Logger log = LoggerFactory.getLogger(LoggingCutoverAudit.class);

    @Override
    public void record(String event, String alias, String from, String to, String operator, String reason) {
        log.info("ES_CUTOVER event={} alias={} from={} to={} operator={} reason={}",
                event, alias, from, to, operator, reason);
    }
}
