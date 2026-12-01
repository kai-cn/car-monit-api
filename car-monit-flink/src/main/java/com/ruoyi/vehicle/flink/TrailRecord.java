package com.ruoyi.vehicle.flink;
import java.io.Serializable;import java.util.ArrayList;import java.util.List;
/** Legacy latest-row columns plus immutable version metadata. */
public class TrailRecord implements Serializable{
 private static final long serialVersionUID=2L;public String cid,trajectoryId,versionUuid,supersedesVersionUuid,versionReason,sourceWatermark,jobVersion,contentHash;
 public Integer enaxlecount,envehicleclass,envehicletype,exvehicleclass,exvehicletype,trailtype=1,pointCount;
 public String entime,entolllaneid,entollstationid,entollstationname,envehicleid,extime,extolllaneid,extollstationid,extollstationname,exvehicleid;
 public Long enweight,exweight;public List<String>trailpoints=new ArrayList<String>();public String plateKey;public long versionNo,dictionaryVersion;
}