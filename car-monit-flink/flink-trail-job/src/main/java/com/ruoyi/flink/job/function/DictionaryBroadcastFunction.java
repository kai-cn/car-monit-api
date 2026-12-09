/*
 * @description 字典广播解析算子。采用「启动快照 + 广播增量」双层结构：
 *              - 启动快照在 open() 中加载，保证广播元素到达前的前若干条流水也能解析；
 *              - 广播状态承载运行期字典变更，只接受更高版本，防止乱序回退。
 *              未解析的位置不丢点：保留原始 locationCode，标记 LOCATION_UNRESOLVED，
 *              后续字典补齐后可通过回放重算。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.job.function;

import org.apache.flink.api.common.functions.OpenContext;
import com.ruoyi.flink.common.config.PipelineOptions;
import com.ruoyi.flink.common.dict.Dictionary;
import com.ruoyi.flink.common.dict.DictionaryLoader;
import com.ruoyi.flink.common.model.LocationInfo;
import com.ruoyi.flink.common.model.StandardEvent;
import com.ruoyi.flink.job.TrailPipelineJob;
import org.apache.flink.api.common.state.BroadcastState;
import org.apache.flink.api.common.state.ReadOnlyBroadcastState;
import org.apache.flink.streaming.api.functions.co.BroadcastProcessFunction;
import org.apache.flink.util.Collector;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * 位置字典解析。
 */
public class DictionaryBroadcastFunction extends BroadcastProcessFunction<StandardEvent, Dictionary, StandardEvent> {

    private static final long serialVersionUID = 1L;
    private static final Logger LOG = LoggerFactory.getLogger(DictionaryBroadcastFunction.class);
    private static final String KEY = "current";

    private final PipelineOptions options;
    private final Dictionary bootstrap;
    private transient Dictionary local;
    private transient long unresolved;
    private transient long resolved;

    public DictionaryBroadcastFunction(PipelineOptions options, Dictionary bootstrap) {
        this.options = options;
        this.bootstrap = bootstrap;
    }

    @Override
    public void open(OpenContext parameters) {
        local = bootstrap != null ? bootstrap : DictionaryLoader.load(options);
        LOG.info("字典解析算子启动: subtask={}, 字典条目={}", getRuntimeContext().getTaskInfo().getIndexOfThisSubtask(), local.size());
    }

    @Override
    public void processBroadcastElement(Dictionary value, Context ctx, Collector<StandardEvent> out) throws Exception {
        if (value == null) {
            return;
        }
        BroadcastState<String, Dictionary> state = ctx.getBroadcastState(TrailPipelineJob.DICTIONARY_STATE);
        Dictionary current = state.get(KEY);
        if (current != null && value.getVersion() < current.getVersion()) {
            LOG.warn("忽略旧版本字典: incoming={}, current={}", value.getVersion(), current.getVersion());
            return;
        }
        state.put(KEY, value);
        local = value;
        LOG.info("字典已更新: version={}, size={}", value.getVersion(), value.size());
    }

    @Override
    public void processElement(StandardEvent event, ReadOnlyContext ctx, Collector<StandardEvent> out) throws Exception {
        Dictionary dictionary = local;
        ReadOnlyBroadcastState<String, Dictionary> state = ctx.getBroadcastState(TrailPipelineJob.DICTIONARY_STATE);
        Dictionary broadcast = state.get(KEY);
        if (broadcast != null && (dictionary == null || broadcast.getVersion() >= dictionary.getVersion())) {
            dictionary = broadcast;
        }

        String locationCode = event.getLocationCode();
        if (locationCode == null || locationCode.trim().isEmpty()) {
            // 契约要求 locationCode 必填；缺失时用来源+唯一键兜底，保证下游解析不中断
            locationCode = event.getStateType().code().toLowerCase() + ":" + event.getPointUuid();
            event.setLocationCode(locationCode);
            event.getQualityFlags().add("LOCATION_MISSING");
        }
        LocationInfo info = dictionary == null ? null : dictionary.resolve(locationCode);
        if (info == null && event.getLocationId() == null) {
            String stripped = stripPrefix(locationCode);
            event.setLocationId(stripped);
            event.getQualityFlags().add("LOCATION_UNRESOLVED");
            unresolved++;
            if (unresolved % 10000 == 1) {
                LOG.warn("位置未解析累计 {} 条，示例 locationCode={}", unresolved, locationCode);
            }
        } else if (info != null) {
            event.setLocationId(info.getLocationId());
            event.setSectionCode(info.getSectionCode());
            event.setOrgCode(info.getOrgCode());
            event.setPileNo(info.getPileNo());
            // 字典坐标优先于设备上报坐标：设备坐标存在偏移/漂移，字典是标定值
            event.setLon(info.getLon());
            event.setLat(info.getLat());
            resolved++;
        }
        out.collect(event);
    }

    private String stripPrefix(String locationCode) {
        if (locationCode == null) {
            return null;
        }
        int idx = locationCode.indexOf(':');
        return idx >= 0 ? locationCode.substring(idx + 1) : locationCode;
    }
}
