package com.ruoyi.base.flink.dedup;

import com.ruoyi.base.flink.model.DlqRecord;
import com.ruoyi.base.flink.model.StandardTrafficEvent;
import com.ruoyi.base.flink.model.TrafficOperation;
import com.ruoyi.base.flink.util.FlinkOutputTags;
import com.ruoyi.base.flink.util.TrailJsonCodec;
import org.apache.flink.api.common.state.StateTtlConfig;
import org.apache.flink.api.common.state.ValueState;
import org.apache.flink.api.common.state.ValueStateDescriptor;
import org.apache.flink.api.common.time.Time;
import org.apache.flink.api.common.typeinfo.TypeInformation;
import org.apache.flink.configuration.Configuration;
import org.apache.flink.metrics.Counter;
import org.apache.flink.streaming.api.functions.KeyedProcessFunction;
import org.apache.flink.util.Collector;
import lombok.extern.slf4j.Slf4j;

/**
 * 去重算子：keyBy(pointUuid)，ValueState 保存事件指纹。
 *
 * <ul>
 *   <li>同 ID 同内容：重复投递，丢弃；</li>
 *   <li>同 ID 不同内容：duplicate-conflict DLQ，不覆盖已有轨迹点；</li>
 *   <li>UPDATE/DELETE：属于修正流程，直接放行交由聚合算子处理。</li>
 * </ul>
 */
@Slf4j
public class DedupProcessFunction
        extends KeyedProcessFunction<String, StandardTrafficEvent, StandardTrafficEvent> {

    private static final long serialVersionUID = 1L;

    private final long ttlMs;

    private transient ValueState<String> fingerprintState;
    private transient Counter duplicateCounter;
    private transient Counter conflictCounter;
    private transient Counter passedCounter;

    public DedupProcessFunction(long ttlMs) {
        this.ttlMs = ttlMs;
    }

    @Override
    public void open(Configuration parameters) throws Exception {
        StateTtlConfig ttl = StateTtlConfig.newBuilder(Time.milliseconds(ttlMs))
                .setUpdateType(StateTtlConfig.UpdateType.OnCreateAndWrite)
                .setStateVisibility(StateTtlConfig.StateVisibility.NeverReturnExpired)
                .cleanupInRocksdbCompactFilter(10_000L)
                .build();
        ValueStateDescriptor<String> descriptor =
                new ValueStateDescriptor<>("event-fingerprint", TypeInformation.of(String.class));
        descriptor.enableTimeToLive(ttl);
        fingerprintState = getRuntimeContext().getState(descriptor);
        duplicateCounter = getRuntimeContext().getMetricGroup().counter("dedup_duplicate_total");
        conflictCounter = getRuntimeContext().getMetricGroup().counter("dedup_conflict_total");
        passedCounter = getRuntimeContext().getMetricGroup().counter("dedup_passed_total");
    }

    @Override
    public void processElement(StandardTrafficEvent event, Context ctx,
                               Collector<StandardTrafficEvent> out) throws Exception {
        TrafficOperation operation = event.getOperation();
        if (operation == TrafficOperation.UPDATE || operation == TrafficOperation.DELETE) {
            // 修正事件必须放行；聚合算子按 pointUuid 幂等更新/撤销
            passedCounter.inc();
            out.collect(event);
            return;
        }

        String fingerprint = TrailJsonCodec.eventFingerprint(event);
        String previous = fingerprintState.value();
        if (previous == null) {
            fingerprintState.update(fingerprint);
            passedCounter.inc();
            out.collect(event);
            return;
        }
        if (previous.equals(fingerprint)) {
            duplicateCounter.inc();
            log.debug("[去重] 丢弃重复事件 pointUuid={}", event.getPointUuid());
            return;
        }

        conflictCounter.inc();
        DlqRecord record = new DlqRecord(DlqRecord.TYPE_CONFLICT, "DUPLICATE_CONFLICT",
                "同一 pointUuid 出现不同内容，保留先到事件");
        record.setEventId(event.getEventId());
        record.setPointUuid(event.getPointUuid());
        record.setStateType(event.getStateType());
        record.setPlateKey(event.getPlateKey());
        record.setRawMessage(event.getRawMessage());
        ctx.output(FlinkOutputTags.DEDUP_CONFLICT, record);
    }
}
