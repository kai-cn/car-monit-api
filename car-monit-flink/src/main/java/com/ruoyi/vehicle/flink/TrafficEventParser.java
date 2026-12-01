package com.ruoyi.vehicle.flink;
import com.fasterxml.jackson.databind.JsonNode;import com.fasterxml.jackson.databind.ObjectMapper;import java.time.*;import java.time.format.DateTimeParseException;import java.util.Iterator;import java.util.Map;
public final class TrafficEventParser{
 private static final ObjectMapper JSON=new ObjectMapper();private TrafficEventParser(){}
 public static TrafficEvent parse(String message){try{
  JsonNode root=JSON.readTree(message);if(root==null||!root.isObject())return null;JsonNode data=root.has("payload")&&root.get("payload").isObject()?root.get("payload").deepCopy():root.deepCopy();
  if(data.has("after")&&data.get("after").isObject())data=data.get("after");if(data.has("data")&&data.get("data").isObject())data=data.get("data");
  TrafficEvent e=new TrafficEvent();e.rawPayload=message;e.stateType=text(root,"stateType",text(data,"stateType",first(data,"datasource","dataSource","sourceType")));
  if(e.stateType.startsWith("ZdTrails:"))e.stateType=e.stateType.substring(9);e.sourceSystem=text(root,"sourceSystem",text(data,"sourceSystem","IOTDA"));
  e.sourceTable=text(root,"sourceTable",tableFor(e.stateType));e.sourceKey=first(data,"big_id","bigId","datauuid","guid","id","passid","cid");
  e.pointUuid=text(root,"pointUuid",first(data,"pointUuid","datauuid","guid"));if(blank(e.pointUuid))e.pointUuid=e.sourceSystem+":"+e.stateType+":"+(blank(e.sourceKey)?sha256(message):e.sourceKey);
  e.eventId=text(root,"eventId",e.pointUuid);e.deviceId=text(root,"deviceId",first(data,"deviceid","deviceId","device_ip","deviceip"));
  e.plateRaw=text(root,"plateRaw",first(data,"platenumber","vehicleplate","identifyvehicleid","envehicleid","exvehicleid","tailplatenumber","plateNo"));
  e.plateKey=text(root,"plateKey",normalizePlate(e.plateRaw));e.locationCode=text(root,"locationCode",first(data,"locationCode","deviceip","deviceIp","gantryip"));
  e.locationId=text(root,"locationId",first(data,"locationId","gantrycode","entollstationid","extollstationid","stationid"));
  e.eventTime=text(root,"eventTime",text(root,"captureTime",eventTimeFrom(data,e.stateType)));e.eventTimeMillis=parseTime(e.eventTime);
  if(e.eventTimeMillis<=0||blank(e.plateKey)||blank(e.stateType))return null;e.ingestTime=text(root,"ingestTime",Instant.now().toString());
  if("FeeStationEnter".equals(e.stateType))e.direction=Boolean.TRUE;else if("FeeStationExit".equals(e.stateType))e.direction=Boolean.FALSE;else e.direction=null;
  if(data.isObject()){Iterator<Map.Entry<String,JsonNode>>it=data.fields();while(it.hasNext()){Map.Entry<String,JsonNode>x=it.next();e.payload.put(x.getKey(),JSON.convertValue(x.getValue(),Object.class));}}return e;
 }catch(Exception ex){return null;}}
 private static String eventTimeFrom(JsonNode d,String t){if("BorderWeighingCapture".equals(t))return first(d,"checkTime","checktime","checkTimeUnix");if("ProvCapture".equals(t))return first(d,"headcapturetime","sidecapturetime","tailcapturetime");if("FeeStationEnter".equals(t))return first(d,"entime");if("FeeStationExit".equals(t))return first(d,"extime");if("FeeRecord".equals(t))return first(d,"transtime");return first(d,"snapshottime","captureTime","eventTime","transtime","entime","extime");}
 private static String tableFor(String t){if("GantryCapture".equals(t))return "ods_rt_szdn_snapshot_flow_addcode";if("ProvCapture".equals(t))return "ods_rt_szdn_snapshot_flow_provcapture_addcode";if("StationCapture".equals(t))return "ods_rt_szdn_snapshot_flow_stationcapture_addcode";if("BorderWeighingCapture".equals(t))return "ods_szdn_province_border_vehicle_weight_newstructure";if("FeeRecord".equals(t))return "ods_lwzxsfsj_fee_records_01";if("FeeStationEnter".equals(t))return "ods_lwzxsfsj_fee_station_enter_01";if("FeeStationExit".equals(t))return "ods_lwzxsfsj_fee_station_exit_01";if("ServiceAreaCapture".equals(t))return "UNMAPPED_SERVICE_AREA_SOURCE";return "UNKNOWN";}
 private static String first(JsonNode n,String...ks){for(String k:ks){String v=text(n,k,null);if(!blank(v))return v;}return null;}
 private static String text(JsonNode n,String k,String d){JsonNode v=n.get(k);return v==null||v.isNull()?d:(v.isValueNode()?v.asText():d);}
 private static boolean blank(String s){return s==null||s.trim().isEmpty()||"null".equalsIgnoreCase(s);}
 private static String normalizePlate(String s){if(blank(s))return null;String v=s.trim().toUpperCase();int p=v.lastIndexOf('_');if(p>0&&p<v.length()-1&&v.substring(p+1).matches("-?\\d+"))v=v.substring(0,p);return v;}
 private static long parseTime(String s){if(blank(s))return -1L;try{return Instant.parse(s).toEpochMilli();}catch(DateTimeParseException ignored){}try{return OffsetDateTime.parse(s).toInstant().toEpochMilli();}catch(DateTimeParseException ignored){}try{return LocalDateTime.parse(s.replace(' ','T')).atZone(ZoneId.of("Asia/Shanghai")).toInstant().toEpochMilli();}catch(Exception ignored){}try{long n=Long.parseLong(s);return n>0&&s.length()<=10?n*1000L:n;}catch(Exception ignored){}return -1L;}
 private static String sha256(String s){try{byte[]b=java.security.MessageDigest.getInstance("SHA-256").digest(s.getBytes("UTF-8"));StringBuilder x=new StringBuilder();for(byte z:b)x.append(String.format("%02x",z));return x.toString();}catch(Exception e){throw new IllegalStateException(e);}}
}