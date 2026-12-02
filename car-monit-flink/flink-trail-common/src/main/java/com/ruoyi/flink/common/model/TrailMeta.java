/*
 * @description 单车牌轨迹状态。Flink keyed state 中保存的元数据部分（轨迹点单独放在 ListState，
 *              避免每来一个点就把整条轨迹重新序列化）。字段设计覆盖：
 *              轨迹身份（cid）、边界（起止时间/出入口）、完整性、发布水位（幂等 upsert 依据）。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.model;

import java.io.Serializable;
import java.time.Instant;
import java.util.LinkedHashSet;
import java.util.Set;

/**
 * 当前轨迹的元数据。
 */
public class TrailMeta implements Serializable {

    private static final long serialVersionUID = 1L;

    /** 轨迹唯一标识（写入 zdata_trail_fitting.cid），由「车牌 + 首点 UUID」稳定生成。 */
    private String cid;
    private String plateKey;
    private String plateNumber;
    private String firstPointUuid;

    private Instant startTime;
    private Instant lastPointTime;
    private long lastUpdateProcessingTime;

    private EnterExitInfo entry;
    private EnterExitInfo exit;

    private int pointCount;
    /** 0=不完整，1=完整（出入口证据齐全）。 */
    private int trailType;
    private boolean closed;
    private Instant closedAt;

    /** 上次成功发布到 GaussDB 的时间（处理时间）。 */
    private long publishedAt;
    private int publishedPointCount;
    /** 上次发布使用的分区键时间，用于跨天修订时删除旧分区行。 */
    private Instant publishedExtime;

    /** 下一次需要注册的 processing-time 定时器时间，避免重复注册导致 timer 膨胀。 */
    private long nextTimerAt;

    /** 质量标记，只进日志/指标，不写入表结构（表没有对应列）。 */
    private Set<String> qualityFlags = new LinkedHashSet<String>();

    /** 状态版本号，便于将来做状态 schema 迁移。 */
    private int stateSchemaVersion = 1;

    public TrailMeta copy() {
        TrailMeta meta = new TrailMeta();
        meta.cid = cid;
        meta.plateKey = plateKey;
        meta.plateNumber = plateNumber;
        meta.firstPointUuid = firstPointUuid;
        meta.startTime = startTime;
        meta.lastPointTime = lastPointTime;
        meta.lastUpdateProcessingTime = lastUpdateProcessingTime;
        meta.entry = entry == null ? null : entry.copy();
        meta.exit = exit == null ? null : exit.copy();
        meta.pointCount = pointCount;
        meta.trailType = trailType;
        meta.closed = closed;
        meta.closedAt = closedAt;
        meta.publishedAt = publishedAt;
        meta.publishedPointCount = publishedPointCount;
        meta.publishedExtime = publishedExtime;
        meta.nextTimerAt = nextTimerAt;
        meta.qualityFlags = new LinkedHashSet<String>(qualityFlags);
        meta.stateSchemaVersion = stateSchemaVersion;
        return meta;
    }

    /** 轨迹结束时间：有出口用出口时间，否则用最后一点时间，保证分区键非空。 */
    public Instant effectiveExitTime() {
        if (exit != null && exit.getTime() != null) {
            return exit.getTime();
        }
        return lastPointTime;
    }

    /**
     * 根据出入口证据推导轨迹类型。默认采用「跨省全程」口径：
     * 1 = 出入口齐全且两端均在本省（路段行程），其余为 0。
     *
     * @see TrailTypePolicy
     */
    public int evaluateTrailType() {
        return evaluateTrailType(TrailTypePolicy.CROSS_PROVINCE, "36");
    }

    /**
     * 按指定策略推导轨迹类型。
     *
     * @param policy       判定策略，见 {@link TrailTypePolicy}
     * @param homeProvince 本省两位省码，空字符串表示跳过省域判断
     */
    public int evaluateTrailType(String policy, String homeProvince) {
        return TrailTypePolicy.evaluate(entry, exit, policy, homeProvince);
    }

    public String getCid() {
        return cid;
    }

    public void setCid(String cid) {
        this.cid = cid;
    }

    public String getPlateKey() {
        return plateKey;
    }

    public void setPlateKey(String plateKey) {
        this.plateKey = plateKey;
    }

    public String getPlateNumber() {
        return plateNumber;
    }

    public void setPlateNumber(String plateNumber) {
        this.plateNumber = plateNumber;
    }

    public String getFirstPointUuid() {
        return firstPointUuid;
    }

    public void setFirstPointUuid(String firstPointUuid) {
        this.firstPointUuid = firstPointUuid;
    }

    public Instant getStartTime() {
        return startTime;
    }

    public void setStartTime(Instant startTime) {
        this.startTime = startTime;
    }

    public Instant getLastPointTime() {
        return lastPointTime;
    }

    public void setLastPointTime(Instant lastPointTime) {
        this.lastPointTime = lastPointTime;
    }

    public long getLastUpdateProcessingTime() {
        return lastUpdateProcessingTime;
    }

    public void setLastUpdateProcessingTime(long lastUpdateProcessingTime) {
        this.lastUpdateProcessingTime = lastUpdateProcessingTime;
    }

    public EnterExitInfo getEntry() {
        return entry;
    }

    public void setEntry(EnterExitInfo entry) {
        this.entry = entry;
    }

    public EnterExitInfo getExit() {
        return exit;
    }

    public void setExit(EnterExitInfo exit) {
        this.exit = exit;
    }

    public int getPointCount() {
        return pointCount;
    }

    public void setPointCount(int pointCount) {
        this.pointCount = pointCount;
    }

    public int getTrailType() {
        return trailType;
    }

    public void setTrailType(int trailType) {
        this.trailType = trailType;
    }

    public boolean isClosed() {
        return closed;
    }

    public void setClosed(boolean closed) {
        this.closed = closed;
    }

    public Instant getClosedAt() {
        return closedAt;
    }

    public void setClosedAt(Instant closedAt) {
        this.closedAt = closedAt;
    }

    public long getPublishedAt() {
        return publishedAt;
    }

    public void setPublishedAt(long publishedAt) {
        this.publishedAt = publishedAt;
    }

    public int getPublishedPointCount() {
        return publishedPointCount;
    }

    public void setPublishedPointCount(int publishedPointCount) {
        this.publishedPointCount = publishedPointCount;
    }

    public Instant getPublishedExtime() {
        return publishedExtime;
    }

    public void setPublishedExtime(Instant publishedExtime) {
        this.publishedExtime = publishedExtime;
    }

    public long getNextTimerAt() {
        return nextTimerAt;
    }

    public void setNextTimerAt(long nextTimerAt) {
        this.nextTimerAt = nextTimerAt;
    }

    public Set<String> getQualityFlags() {
        return qualityFlags;
    }

    public void setQualityFlags(Set<String> qualityFlags) {
        this.qualityFlags = qualityFlags;
    }

    public int getStateSchemaVersion() {
        return stateSchemaVersion;
    }

    public void setStateSchemaVersion(int stateSchemaVersion) {
        this.stateSchemaVersion = stateSchemaVersion;
    }
}
