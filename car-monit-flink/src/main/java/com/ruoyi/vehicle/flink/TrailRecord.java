package com.ruoyi.vehicle.flink;

import java.io.Serializable;
import java.util.ArrayList;
import java.util.List;

/** Exactly mirrors the business columns of jl_data01.zdata_trail_fitting. */
public class TrailRecord implements Serializable {
    private static final long serialVersionUID = 1L;
    public String cid;
    public Integer enaxlecount;
    public String entime;
    public String entolllaneid;
    public String entollstationid;
    public String entollstationname;
    public Integer envehicleclass;
    public String envehicleid;
    public Integer envehicletype;
    public Long enweight;
    public String extime;
    public String extolllaneid;
    public String extollstationid;
    public String extollstationname;
    public Integer exvehicleclass;
    public String exvehicleid;
    public Integer exvehicletype;
    public Long exweight;
    public List<String> trailpoints = new ArrayList<String>();
    public Integer trailtype = 1;
    public String plateKey;
    public long versionNo;
}