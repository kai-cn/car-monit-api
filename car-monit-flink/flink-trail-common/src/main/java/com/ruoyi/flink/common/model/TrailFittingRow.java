/*
 * @description zdata_trail_fitting 行模型。字段与表结构一一对应（20 列），
 *              额外携带 previousExtime 仅用于跨天修订时删除旧分区行，不落库。
 *              轨迹点以 text[] 写入：每个数组元素是一条 JSON 字符串，不能把整个 JSON 数组塞进一个元素。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.model;

import java.io.Serializable;
import java.time.Instant;

/**
 * 车辆出入口拟合轨迹行。
 */
public class TrailFittingRow implements Serializable {

    private static final long serialVersionUID = 1L;

    private String cid;
    private Integer enaxlecount;
    private Instant entime;
    private String entolllaneid;
    private String entollstationid;
    private String entollstationname;
    private Integer envehicleclass;
    private String envehicleid;
    private Integer envehicletype;
    private Integer enweight;
    private Instant extime;
    private String extolllaneid;
    private String extollstationid;
    private String extollstationname;
    private Integer exvehicleclass;
    private String exvehicleid;
    private Integer exvehicletype;
    private Integer exweight;
    private String[] trailpoints;
    private Integer trailtype;

    /** 上一次发布时使用的 extime，用于删除跨天分区中的旧行。 */
    private transient Instant previousExtime;

    public String getCid() {
        return cid;
    }

    public void setCid(String cid) {
        this.cid = cid;
    }

    public Integer getEnaxlecount() {
        return enaxlecount;
    }

    public void setEnaxlecount(Integer enaxlecount) {
        this.enaxlecount = enaxlecount;
    }

    public Instant getEntime() {
        return entime;
    }

    public void setEntime(Instant entime) {
        this.entime = entime;
    }

    public String getEntolllaneid() {
        return entolllaneid;
    }

    public void setEntolllaneid(String entolllaneid) {
        this.entolllaneid = entolllaneid;
    }

    public String getEntollstationid() {
        return entollstationid;
    }

    public void setEntollstationid(String entollstationid) {
        this.entollstationid = entollstationid;
    }

    public String getEntollstationname() {
        return entollstationname;
    }

    public void setEntollstationname(String entollstationname) {
        this.entollstationname = entollstationname;
    }

    public Integer getEnvehicleclass() {
        return envehicleclass;
    }

    public void setEnvehicleclass(Integer envehicleclass) {
        this.envehicleclass = envehicleclass;
    }

    public String getEnvehicleid() {
        return envehicleid;
    }

    public void setEnvehicleid(String envehicleid) {
        this.envehicleid = envehicleid;
    }

    public Integer getEnvehicletype() {
        return envehicletype;
    }

    public void setEnvehicletype(Integer envehicletype) {
        this.envehicletype = envehicletype;
    }

    public Integer getEnweight() {
        return enweight;
    }

    public void setEnweight(Integer enweight) {
        this.enweight = enweight;
    }

    public Instant getExtime() {
        return extime;
    }

    public void setExtime(Instant extime) {
        this.extime = extime;
    }

    public String getExtolllaneid() {
        return extolllaneid;
    }

    public void setExtolllaneid(String extolllaneid) {
        this.extolllaneid = extolllaneid;
    }

    public String getExtollstationid() {
        return extollstationid;
    }

    public void setExtollstationid(String extollstationid) {
        this.extollstationid = extollstationid;
    }

    public String getExtollstationname() {
        return extollstationname;
    }

    public void setExtollstationname(String extollstationname) {
        this.extollstationname = extollstationname;
    }

    public Integer getExvehicleclass() {
        return exvehicleclass;
    }

    public void setExvehicleclass(Integer exvehicleclass) {
        this.exvehicleclass = exvehicleclass;
    }

    public String getExvehicleid() {
        return exvehicleid;
    }

    public void setExvehicleid(String exvehicleid) {
        this.exvehicleid = exvehicleid;
    }

    public Integer getExvehicletype() {
        return exvehicletype;
    }

    public void setExvehicletype(Integer exvehicletype) {
        this.exvehicletype = exvehicletype;
    }

    public Integer getExweight() {
        return exweight;
    }

    public void setExweight(Integer exweight) {
        this.exweight = exweight;
    }

    public String[] getTrailpoints() {
        return trailpoints;
    }

    public void setTrailpoints(String[] trailpoints) {
        this.trailpoints = trailpoints;
    }

    public Integer getTrailtype() {
        return trailtype;
    }

    public void setTrailtype(Integer trailtype) {
        this.trailtype = trailtype;
    }

    public Instant getPreviousExtime() {
        return previousExtime;
    }

    public void setPreviousExtime(Instant previousExtime) {
        this.previousExtime = previousExtime;
    }
}
