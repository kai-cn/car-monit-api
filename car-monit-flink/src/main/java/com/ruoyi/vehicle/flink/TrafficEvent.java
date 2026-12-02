package com.ruoyi.vehicle.flink;
import java.io.Serializable;import java.util.HashMap;import java.util.Map;
/** Canonical IoTDA/Kafka event. Raw JSON is retained only until the independent raw sink. */
public class TrafficEvent implements Serializable{
 private static final long serialVersionUID=1L;public String schemaVersion="1";public String operationType="INSERT",eventId,pointUuid,stateType,sourceSystem,sourceTable,sourceKey,deviceId,plateRaw,plateKey,locationCode,locationId,eventTime,ingestTime,rawPayload,qualityFlags="";
 public Boolean directionIn;public Map<String,Object>payload=new HashMap<String,Object>();public long eventTimeMillis;
 public TrafficEvent(){}public String getPlateKey(){return plateKey;}public long getEventTimeMillis(){return eventTimeMillis;}
}