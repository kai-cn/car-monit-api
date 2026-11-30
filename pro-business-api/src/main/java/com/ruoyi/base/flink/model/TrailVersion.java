package com.ruoyi.base.flink.model;

import lombok.Data;

import java.io.Serializable;
import java.util.ArrayList;
import java.util.List;

/**
 * 轨迹版本：每次轨迹内容变化发布一个新版本。
 *
 * <p>版本模型（解决“补点生成新 UUID”与“同 UUID 多版本”的语义冲突）：</p>
 * <ul>
 *   <li>{@code trajectoryId}：同一次行程稳定不变；</li>
 *   <li>{@code versionUuid}：每个版本唯一，重放同一版本不会产生新行；</li>
 *   <li>{@code versionNo}：同一 trajectoryId 单调递增；</li>
 *   <li>{@code supersedesVersionUuid}：直接前驱版本。</li>
 * </ul>
 */
@Data
public class TrailVersion implements Serializable {

    private static final long serialVersionUID = 1L;

    public static final String REASON_INITIAL = "INITIAL";
    public static final String REASON_APPEND = "APPEND";
    public static final String REASON_LATE_EVENT = "LATE_EVENT";
    public static final String REASON_CORRECTION = "CORRECTION";
    public static final String REASON_GAP_CLOSE = "GAP_CLOSE";
    public static final String REASON_IDLE_CLOSE = "IDLE_CLOSE";
    public static final String REASON_FLUSH = "FLUSH";

    private String trajectoryId;
    private String versionUuid;
    private long versionNo;
    private String supersedesVersionUuid;

    private String plateKey;

    /** 0=不完整，1=完整 */
    private int type;

    private int pointCount;

    private long enterTime;
    private long exitTime;

    private List<TrailPoint> points = new ArrayList<>();

    /** INITIAL / APPEND / LATE_EVENT / CORRECTION / GAP_CLOSE / FLUSH */
    private String versionReason;

    private long createdAt;
    private boolean closed;

    /** 轨迹点位集合（text[]）写入用，避免每个 sink 重复序列化 */
    public List<String> pointJsonList() {
        List<String> result = new ArrayList<>(points.size());
        for (TrailPoint point : points) {
            result.add(com.ruoyi.base.flink.util.TrailJsonCodec.pointToJson(point));
        }
        return result;
    }
}
