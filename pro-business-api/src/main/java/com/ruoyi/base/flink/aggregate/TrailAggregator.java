package com.ruoyi.base.flink.aggregate;

import com.ruoyi.base.flink.config.TrailJobConfig;
import com.ruoyi.base.flink.model.LocationInfo;
import com.ruoyi.base.flink.model.TrafficEvent;
import com.ruoyi.base.flink.model.TrailPoint;
import com.ruoyi.base.flink.model.TrailVersion;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;

/** 纯逻辑轨迹聚合器，可在 Flink 外独立单测。 */
public class TrailAggregator {

    public static final long TRAIL_SPLIT_MS = 7L * 24 * 3600 * 1000;
    public static final String REASON_APPEND = "APPEND";
    public static final String REASON_CORRECTION = "CORRECTION";
    public static final String REASON_IDLE_CLOSE = "IDLE_CLOSE";

    private final TrailJobConfig config;

    public TrailAggregator(TrailJobConfig config) {
        this.config = config;
    }

    public TrailVersion append(TrailState state, TrafficEvent event, LocationInfo info,
                               long dictionaryVersion, long watermark) {
        if (state == null) {
            throw new IllegalArgumentException("state 不能为空");
        }
        boolean needNewTrail = state.getTrajectoryId() == null || state.isEmpty()
                || (state.getLastEventTime() > 0 && event.getCaptureTime() - state.getLastEventTime() > TRAIL_SPLIT_MS)
                || state.getPoints().size() >= config.getMaxPointsPerTrail();
        if (needNewTrail) {
            state.reset(md5(event.getPlateKey() + "|" + event.getPointUuid()), event.getPlateKey());
        }
        TrailState.PointRecord record = toRecord(event, info);
        boolean correction = false;
        TrailState.PointRecord existing = state.find(event.getPointUuid());
        if (existing != null) {
            if (existing.getFingerprint().equals(record.getFingerprint())) {
                return null;
            }
            correction = true;
            state.replace(event.getPointUuid(), record);
        } else {
            state.add(record);
        }
        state.setDictionaryVersion(dictionaryVersion);
        return buildVersion(state, correction ? REASON_CORRECTION : REASON_APPEND, watermark);
    }

    public TrailVersion close(TrailState state, long watermark) {
        if (state == null || state.isEmpty()) {
            return null;
        }
        return buildVersion(state, REASON_IDLE_CLOSE, watermark);
    }

    private TrailVersion buildVersion(TrailState state, String reason, long watermark) {
        state.setVersionNo(state.getVersionNo() + 1);
        String versionUuid = md5(state.getTrajectoryId() + "|" + state.getVersionNo());
        TrailVersion version = new TrailVersion();
        version.setTrajectoryId(state.getTrajectoryId());
        version.setVersionUuid(versionUuid);
        version.setVersionNo(state.getVersionNo());
        version.setSupersedesVersionUuid(state.getLastVersionUuid());
        version.setPlateKey(state.getPlateKey());
        version.setTrailType(state.getTrailType());
        version.setPoints(new ArrayList<>(state.pointJsonList()));
        version.setEnterTime(state.getEnterTime());
        version.setExitTime(state.getExitTime());
        version.setVersionReason(reason);
        version.setSourceWatermark(watermark);
        version.setJobVersion(config.getJobVersion());
        version.setDictionaryVersion(state.getDictionaryVersion());
        version.setCreatedAt(System.currentTimeMillis());
        state.setLastVersionUuid(versionUuid);
        return version;
    }

    private TrailState.PointRecord toRecord(TrafficEvent event, LocationInfo info) {
        TrailPoint point = TrailPoint.of(event, info);
        TrailState.PointRecord record = new TrailState.PointRecord();
        record.setPointUuid(event.getPointUuid());
        record.setTime(event.getCaptureTime());
        record.setStateType(point.getStateType());
        record.setJson(point.toJsonString());
        record.setFingerprint(event.fingerprint());
        return record;
    }

    public static String md5(String value) {
        try {
            MessageDigest digest = MessageDigest.getInstance("MD5");
            byte[] bytes = digest.digest(value.getBytes(StandardCharsets.UTF_8));
            StringBuilder builder = new StringBuilder(bytes.length * 2);
            for (byte b : bytes) {
                builder.append(String.format("%02x", b));
            }
            return builder.toString();
        } catch (Exception e) {
            throw new IllegalStateException("MD5 计算失败", e);
        }
    }
}
