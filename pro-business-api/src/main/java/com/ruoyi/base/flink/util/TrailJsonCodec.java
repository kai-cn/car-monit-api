package com.ruoyi.base.flink.util;

import com.alibaba.fastjson2.JSON;
import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.base.flink.model.TrailVersion;

import java.time.Instant;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;

/** Redis/下游 Kafka 共用的轨迹 JSON 编解码。 */
public final class TrailJsonCodec {

    private static final ZoneId CST = ZoneId.of("Asia/Shanghai");
    private static final DateTimeFormatter SQL_TIME =
            DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss").withZone(CST);

    private TrailJsonCodec() {
    }

    public static String formatTime(long epochMillis) {
        return SQL_TIME.format(Instant.ofEpochMilli(epochMillis));
    }

    /** 兼容现有车辆监控前端的 TrailInfo/ZdataTrailTracks 结构。 */
    public static String trailInfoJson(TrailVersion version) {
        JSONObject tracks = new JSONObject();
        tracks.put("@type", "com.ruoyi.base.domain.ZdataTrailTracks");
        tracks.put("uuid", version.getTrajectoryId());
        tracks.put("type", version.getTrailType());
        tracks.put("pointCount", version.pointCount());
        tracks.put("plateKey", version.getPlateKey());
        tracks.put("enterTime", formatTime(version.getEnterTime()));
        tracks.put("exitTime", formatTime(version.getExitTime()));
        tracks.put("trailPoints", version.trailPointsJsonArray());

        JSONObject root = new JSONObject();
        root.put("@type", "com.ruoyi.base.domain.TrailInfo");
        root.put("trailUuid", version.getTrajectoryId());
        root.put("enterTime", formatTime(version.getEnterTime()));
        root.put("tracks", tracks);
        // CAS 与幂等控制字段
        root.put("trajectoryId", version.getTrajectoryId());
        root.put("versionNo", version.getVersionNo());
        root.put("versionUuid", version.getVersionUuid());
        root.put("updatedAt", version.getCreatedAt());
        return root.toJSONString();
    }

    public static String versionEventJson(TrailVersion version) {
        JSONObject json = new JSONObject();
        json.put("trajectoryId", version.getTrajectoryId());
        json.put("versionUuid", version.getVersionUuid());
        json.put("versionNo", version.getVersionNo());
        json.put("supersedesVersionUuid", version.getSupersedesVersionUuid());
        json.put("plateKey", version.getPlateKey());
        json.put("trailType", version.getTrailType());
        json.put("pointCount", version.pointCount());
        json.put("enterTime", formatTime(version.getEnterTime()));
        json.put("exitTime", formatTime(version.getExitTime()));
        json.put("versionReason", version.getVersionReason());
        json.put("createdAt", version.getCreatedAt());
        json.put("points", JSON.parseArray(version.trailPointsJsonArray()));
        return json.toJSONString();
    }
}
