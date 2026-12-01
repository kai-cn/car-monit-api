package com.ruoyi.base.flink.parse;

import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.base.flink.model.TrafficEvent;
import com.ruoyi.base.flink.util.SideOutputTags;
import lombok.extern.slf4j.Slf4j;
import org.apache.flink.streaming.api.functions.ProcessFunction;
import org.apache.flink.util.Collector;

/** Kafka 原始消息解析，失败进入侧输出 DLQ。 */
@Slf4j
public class ParseFunction extends ProcessFunction<String, TrafficEvent> {

    private static final long serialVersionUID = 1L;
    private static final int MAX_RAW = 2000;

    @Override
    public void processElement(String message, Context ctx, Collector<TrafficEvent> out) {
        try {
            out.collect(TrafficMessageParser.parse(message));
        } catch (Exception e) {
            JSONObject dlq = new JSONObject();
            dlq.put("error", e.getMessage());
            dlq.put("raw", message != null && message.length() > MAX_RAW
                    ? message.substring(0, MAX_RAW) : message);
            ctx.output(SideOutputTags.PARSE_ERROR, dlq.toJSONString());
            log.warn("[解析] 消息进入 DLQ: {}", e.getMessage());
        }
    }
}
