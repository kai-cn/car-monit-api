package com.ruoyi.base.flink.dedup;

import com.ruoyi.base.flink.config.TrailJobConfig;
import com.ruoyi.base.flink.model.TrafficEvent;
import org.apache.flink.api.common.state.MapState;
import org.apache.flink.api.common.state.MapStateDescriptor;
import org.apache.flink.api.common.state.StateTtlConfig;
import org.apache.flink.api.common.time.Time;
import org.apache.flink.api.common.typeinfo.Types;
import org.apache.flink.configuration.Configuration;
import org.apache.flink.streaming.api.functions.KeyedProcessFunction;
import org.apache.flink.util.Collector;

import java.util.Map;

/**
 * 按车牌去重。key 为车牌，状态中保存 pointUuid -> 指纹；
 * 相同指纹视为重复，不同指纹视为上游修正，继续下发。
 */
public class PlateDeduplicateFunction extends KeyedProcessFunction<String, TrafficEvent, TrafficEvent> {

    private static final long serialVersionUID = 1L;

    private final TrailJobConfig config;
    private transient MapState<String, String> seen;

    public PlateDeduplicateFunction(TrailJobConfig config) {
        this.config = config;
    }

    @Override
    public void open(Configuration parameters) {
        MapStateDescriptor<String, String> descriptor =
                new MapStateDescriptor<>("trail-seen-points", Types.STRING, Types.STRING);
        StateTtlConfig ttl = StateTtlConfig
                .newBuilder(Time.milliseconds(config.getStateTtlMs()))
                .setUpdateType(StateTtlConfig.UpdateType.OnCreateAndWrite)
                .setStateVisibility(StateTtlConfig.StateVisibility.NeverReturnExpired)
                .cleanupIncrementally(100, false)
                .build();
        descriptor.enableTimeToLive(ttl);
        seen = getRuntimeContext().getMapState(descriptor);
    }

    @Override
    public void processElement(TrafficEvent event, Context ctx, Collector<TrafficEvent> out) throws Exception {
        String uuid = event.getPointUuid();
        if (uuid == null || uuid.isEmpty()) {
            out.collect(event);
            return;
        }
        String fingerprint = event.fingerprint();
        String previous = seen.get(uuid);
        if (previous != null && previous.equals(fingerprint)) {
            return;
        }
        seen.put(uuid, fingerprint);
        out.collect(event);
    }

    /** 便于单元测试观察状态。 */
    Map<String, String> snapshot() throws Exception {
        java.util.HashMap<String, String> map = new java.util.HashMap<>();
        for (Map.Entry<String, String> entry : seen.entries()) {
            map.put(entry.getKey(), entry.getValue());
        }
        return map;
    }
}
