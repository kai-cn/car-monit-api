package com.ruoyi.base.flink.parse;

import com.ruoyi.base.flink.config.TrailJobConfig;
import com.ruoyi.base.flink.mapping.SourceMappingRegistry;
import com.ruoyi.base.flink.model.DlqRecord;
import com.ruoyi.base.flink.model.StandardTrafficEvent;
import com.ruoyi.base.flink.util.FlinkOutputTags;
import org.apache.flink.configuration.Configuration;
import org.apache.flink.metrics.Counter;
import org.apache.flink.streaming.api.functions.ProcessFunction;
import org.apache.flink.util.Collector;
import lombok.extern.slf4j.Slf4j;

/**
 * Kafka 原始消息 -> 标准事件；解析失败写 parse DLQ。
 */
@Slf4j
public class TrafficEventParseFunction extends ProcessFunction<String, StandardTrafficEvent> {

    private static final long serialVersionUID = 1L;

    private final TrailJobConfig config;

    private transient TrafficMessageParser parser;
    private transient Counter parsedCounter;
    private transient Counter parseErrorCounter;

    public TrafficEventParseFunction(TrailJobConfig config) {
        this.config = config;
    }

    @Override
    public void open(Configuration parameters) throws Exception {
        SourceMappingRegistry registry = SourceMappingRegistry.defaults(config.isServiceAreaSourceEnabled());
        registry.validateEnabledMappings();
        parser = new TrafficMessageParser(registry, config.isIncludePlateColorInKey(),
                config.getMaxFutureSkewMs());
        parsedCounter = getRuntimeContext().getMetricGroup().counter("events_parsed_total");
        parseErrorCounter = getRuntimeContext().getMetricGroup().counter("events_parse_error_total");
    }

    @Override
    public void processElement(String raw, Context ctx, Collector<StandardTrafficEvent> out) {
        TrafficMessageParser.ParsedMessage parsed = parser.parse(raw, System.currentTimeMillis());
        if (parsed.isSuccess()) {
            parsedCounter.inc();
            out.collect(parsed.getEvent());
            return;
        }
        parseErrorCounter.inc();
        DlqRecord record = new DlqRecord(DlqRecord.TYPE_PARSE, parsed.getErrorCode(), parsed.getErrorReason());
        record.setRawMessage(raw);
        ctx.output(FlinkOutputTags.PARSE_ERROR, record);
        log.debug("[解析] 失败 code={}, reason={}", parsed.getErrorCode(), parsed.getErrorReason());
    }
}
