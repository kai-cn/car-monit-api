package com.ruoyi.base.flink.dedup;

import com.ruoyi.base.flink.model.DlqRecord;
import com.ruoyi.base.flink.model.StandardTrafficEvent;
import com.ruoyi.base.flink.model.TrafficOperation;
import com.ruoyi.base.flink.util.FlinkOutputTags;
import com.ruoyi.base.flink.util.TrailJsonCodec;
import lombok.extern.slf4j.Slf4j;
import org.apache.flink.api.common.state.MapState;
import org.apache.flink.api.common.state.MapStateDescriptor;
import org.apache.flink.api.common.state.StateTtlConfig;
import org.apache.flink.api.common.time.Time;
import org.apache.flink.api.common.typeinfo.Types;
import org.apache.flink.configuration.Configuration;
import org.apache.flink.metrics.Counter;
import org.apache.flink.streaming.api.functions.KeyedProcessFunction;
import org.apache.flink.util.Collector;

/**
 * 去重算子：按 **plateKey** 分组，在车牌内用 pointUuid 去重。
 *
 * <p>不能按 pointUuid 分组：同一车牌的不同流水点会被哈希到不同并行子任务，
 * 再 keyBy(plateKey) 时到达顺序不稳定，会导致轨迹首点/版本 UUID 在重放时变化。
 * 按车牌分组可以保持 Kafka 单车牌流水顺序。</p>
 *
 * <ul>
 *   <li>同 pointUuid 同内容：重复投递，丢弃；</li>
 *   <li>同 pointUuid 不同内容：duplicate-conflict DLQ，不覆盖已有轨迹点；</li>
 *   <li>UPDATE：更新指纹并放行，由聚合算子 upsert；</li>
 *   <li>DELETE：移除指纹并放行，允许后续正确 INSERT 重新补点。</li>
 * </ul>
 */
@Slf4j
public class DedupProcessFunction
        extends KeyedProcessFunction<String, StandardTrafficEvent, StandardTrafficEvent> {

    private static final long serialVersionUID = 1L;

    private final long ttlMs;

    private transient MapState<String, String> fingerprints;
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
        MapStateDescriptor<String, String> descriptor =
                new MapStateDescriptor<>("point-fingerprints", Types.STRING, Types.STRING);
        descriptor.enableTimeToLive(ttl);
        fingerprints = getRuntimeContext().getMapState(descriptor);
        duplicateCounter = getRuntimeContext().getMetricGroup().counter("dedup_duplicate_total");
        conflictCounter = getRuntimeContext().getMetricGroup().counter("dedup_conflict_total");
        passedCounter = getRuntimeContext().getMetricGroup().counter("dedup_passed_total");
    }

    @Override
    public void processElement(StandardTrafficEvent event, Context ctx,
                               Collector<StandardTrafficEvent> out) throws Exception {
        if (event == null || event.getPointUuid() == null) {
            return;
        }
        String pointUuid = event.getPointUuid();
        String fingerprint = TrailJsonCodec.eventFingerprint(event);
        TrafficOperation operation = event.getOperation();

        if (operation == TrafficOperation.DELETE) {
            fingerprints.remove(pointUuid);
            passedCounter.inc();
            out.collect(event);
            return;
        }
        if (operation == TrafficOperation.UPDATE) {
            fingerprints.put(pointUuid, fingerprint);
            passedCounter.inc();
            out.collect(event);
            return;
        }

        String previous = fingerprints.get(pointUuid);
        if (previous == null) {
            fingerprints.put(pointUuid, fingerprint);
            passedCounter.inc();
            out.collect(event);
            return;
        }
        if (previous.equals(fingerprint)) {
            duplicateCounter.inc();
            log.debug("[去重] 丢弃重复事件 pointUuid={}", pointUuid);
            return;
        }

        conflictCounter.inc();
        DlqRecord record = new DlqRecord(DlqRecord.TYPE_CONFLICT, "DUPLICATE_CONFLICT",
                "同一 pointUuid 出现不同内容，保留先到事件");
        record.setEventId(event.getEventId());
        record.setPointUuid(pointUuid);
        record.setStateType(event.getStateType());
        record.setPlateKey(event.getPlateKey());
        record.setRawMessage(event.getRawMessage());
        ctx.output(FlinkOutputTags.DEDUP_CONFLICT, record);
    }
}
