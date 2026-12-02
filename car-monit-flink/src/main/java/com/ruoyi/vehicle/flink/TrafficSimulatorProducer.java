package com.ruoyi.vehicle.flink;
import com.fasterxml.jackson.databind.ObjectMapper;import org.apache.kafka.clients.producer.*;import org.apache.kafka.common.serialization.StringSerializer;import java.time.*;import java.util.*;
/** Deterministic route-shaped IoTDA simulator. A vehicle emits 20 events over a coherent 8-point route. */
public class TrafficSimulatorProducer{
 private static final ObjectMapper JSON=new ObjectMapper();
 private static final double[][]ROUTE={{118.028922,29.094453},{117.902588,29.104450},{117.784660,29.242621},{117.770189,29.254836},{117.650100,29.310200},{117.520400,29.390100},{117.390200,29.470300},{117.250100,29.550400}};
 private static final char[]ALPHABET="0123456789ABCDEFGHJKLMNPQRSTUVWXYZ".toCharArray();
 public static void main(String[]args)throws Exception{
  String brokers=env("KAFKA_BOOTSTRAP_SERVERS","localhost:9092"),topic=env("KAFKA_RAW_TOPIC","device-raw-data");int vehicles=Integer.parseInt(env("SIM_VEHICLES","1000")),loops=Integer.parseInt(env("SIM_LOOPS","1"));String runId=env("SIM_RUN_ID",UUID.randomUUID().toString());Instant baseTime=Instant.parse(env("SIM_BASE_TIME",Instant.now().toString()));
  Properties p=new Properties();p.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG,brokers);p.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG,StringSerializer.class.getName());p.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG,StringSerializer.class.getName());
  p.put(ProducerConfig.ACKS_CONFIG,"all");p.put(ProducerConfig.ENABLE_IDEMPOTENCE_CONFIG,"true");p.put(ProducerConfig.MAX_IN_FLIGHT_REQUESTS_PER_CONNECTION,"5");p.put(ProducerConfig.LINGER_MS_CONFIG,"10");p.put(ProducerConfig.BATCH_SIZE_CONFIG,"65536");
  KafkaProducer<String,String>producer=new KafkaProducer<String,String>(p);Random random=new Random(20261130L);long sent=0;
  try{for(int loop=0;loop<loops;loop++)for(int v=0;v<vehicles;v++){
   String plate=plate(loop*vehicles+v);Instant start=baseTime.minusSeconds(random.nextInt(3600));String trip="sim-"+runId+"-"+loop+"-"+v;
   send(producer,topic,plate,trip,"FeeStationEnter",start,0,random);sent++;
   for(int i=0;i<ROUTE.length;i++){
    Instant t=start.plusSeconds(120+i*420L);String type=i==2?"ProvCapture":i==5?"ServiceAreaCapture":"GantryCapture";
    send(producer,topic,plate,trip,type,t,i,random);sent++;send(producer,topic,plate,trip,"FeeRecord",t.plusSeconds(4),i,random);sent++;
    if(i==0){send(producer,topic,plate,trip,"BorderWeighingCapture",t.plusSeconds(8),i,random);sent++;}
    if(i==3){send(producer,topic,plate,trip,"StationCapture",t.plusSeconds(10),i,random);sent++;}
   }
   send(producer,topic,plate,trip,"FeeStationExit",start.plusSeconds(120+ROUTE.length*420L),ROUTE.length-1,random);sent++;
   if((v+1)%10000==0){producer.flush();System.out.println("vehicles="+(loop*vehicles+v+1)+" events="+sent);}
  }}finally{producer.flush();producer.close();}
  System.out.println("published="+sent+" vehicles="+((long)vehicles*loops)+" loops="+loops);
 }
 private static void send(KafkaProducer<String,String>p,String topic,String plate,String trip,String type,Instant time,int index,Random rnd)throws Exception{
  String key=trip+":"+type+":"+index;
  Map<String,Object>d=buildPayload(plate,trip,type,time,index,rnd);
  Map<String,Object>e=new LinkedHashMap<String,Object>();e.put("schemaVersion",1);e.put("eventId","SIM:"+key);e.put("pointUuid",key);e.put("stateType",type);e.put("sourceSystem","IOTDA_SIMULATOR");e.put("sourceKey",key);e.put("deviceId","SIM-DEVICE-"+index);
  e.put("eventTime",time.toString());e.put("ingestTime",Instant.now().toString());e.put("plateRaw","FeeRecord".equals(type)?plate+"_0":plate);e.put("plateKey",plate);e.put("locationCode",d.get("locationCode"));e.put("payload",d);
  p.send(new ProducerRecord<String,String>(topic,plate,JSON.writeValueAsString(e)));
 }
 static Map<String,Object> buildPayload(String plate,String trip,String type,Instant time,int index,Random rnd)throws Exception{
  Map<String,Object>d=new LinkedHashMap<String,Object>();String key=trip+":"+type+":"+index;d.put("platenumber",plate);d.put("pointUuid",key);
  d.put("locationId","G15173605800"+String.format("%04d",index)+"0010");d.put("locationCode","gantryip:36.103."+((index*7)%200)+"."+((index*13)%240+1));
  d.put("lon",String.valueOf(ROUTE[Math.max(0,Math.min(index,ROUTE.length-1))][0]+(rnd.nextDouble()-.5)*.00015));d.put("lat",String.valueOf(ROUTE[Math.max(0,Math.min(index,ROUTE.length-1))][1]+(rnd.nextDouble()-.5)*.00015));
  if("FeeStationEnter".equals(type)){d.put("id",sourceId(key));d.put("passid","SIM-PASS-"+sourceId(key));d.put("cid",sourceId(key));d.put("cardid","SIM-CARD-"+index);d.put("vehicleid",plate);d.put("entime",time.toString());d.put("receivetime",time.plusSeconds(2).toString());d.put("load_time",time.plusSeconds(3).toString());d.put("transtype","09");d.put("vehicleclass","0");d.put("entollstationid","G1517360580030");d.put("entollstationname","江西宁都北站");d.put("entolllaneid","G15173605800301010030");d.put("identifyvehicleid",plate);d.put("enaxlecount",2);d.put("envehicleclass",0);d.put("vehicletype",11);d.put("enweight",3600);}
  if("FeeStationExit".equals(type)){d.put("id",sourceId(key));d.put("cid",sourceId(key));d.put("passid","SIM-PASS-"+sourceId(key));d.put("identifyvehicleid",plate);d.put("entime",time.minusSeconds(120+ROUTE.length*420L).toString());d.put("extime",time.toString());d.put("entollstationid","G1517360580030");d.put("entollstationname","江西宁都北站");d.put("entolllaneid","G15173605800301010030");d.put("envehicleid",plate);d.put("enaxlecount",2);d.put("envehicleclass",0);d.put("envehicletype",11);d.put("enweight",3600);d.put("extollstationid","G0045360150030");d.put("extollstationname","江西油田站");d.put("extolllaneid","G00453601500302010020");d.put("exvehicleid",plate);d.put("exvehicleclass",0);d.put("exvehicletype",11);d.put("exweight",3563);d.put("fee",2600);d.put("payfee",2600);d.put("transfee",2600);d.put("actualfeeclass","SIM");d.put("receivetime",time.plusSeconds(2).toString());d.put("load_time",time.plusSeconds(3).toString());}
  if("FeeRecord".equals(type)){d.put("vehicleplate",plate+"_0");d.put("transtime",time.toString());d.put("big_id",sourceId(key));}
  if("ProvCapture".equals(type)){d.put("locationCode","provip:36.103.140.11");d.put("locationId","PROV-01");d.put("headcapturetime",time.toString());d.put("headcapturetimeunix",time.toEpochMilli()/1000L);d.put("tailcapturetime",time.plusSeconds(2).toString());d.put("tailcapturetimeunix",time.plusSeconds(2).toEpochMilli()/1000L);d.put("sidecapturetime",time.plusSeconds(1).toString());d.put("sidecapturetimeunix",time.plusSeconds(1).toEpochMilli()/1000L);d.put("tailplatenumber",plate);d.put("platenumber",plate);d.put("datasource","ZdTrails:ProvCapture");d.put("guid",sourceId(key));d.put("deviceip","36.103.140.11");}
  if("BorderWeighingCapture".equals(type)){d.put("locationCode","bwlocation:BORDER-01");d.put("locationId","BORDER-01");d.put("plateNo",plate);d.put("checkTime",time.toString());d.put("checkTimeUnix",time.toEpochMilli()/1000L);d.put("datauuid",sourceId(key));d.put("dataSource","ZdTrails:BorderWeighing");d.put("dataType","weigh");d.put("siteId","BORDER-01");d.put("location","江西省界称重点");d.put("axleNum",2);d.put("vehicleWeight",3600);d.put("limitWeight",18000);d.put("load_time",time.plusSeconds(3).toString());}
  if("GantryCapture".equals(type)){d.put("big_id",sourceId(key));d.put("datasource","ZdTrails:GantryCapture");d.put("deviceid","SIM-GANTRY-"+index);d.put("gantrycode",d.get("locationId"));d.put("gantryname","模拟门架"+index);d.put("roadcode","G1517");d.put("roadname","莆炎高速");d.put("sectioncode","G1517-SIM");d.put("sectionname","宁都至油田");d.put("orgcode","SIM-ORG");d.put("orgname","模拟管理中心");d.put("deviceip",d.get("locationCode"));d.put("snapshottime",time.toString());d.put("snapshottimeunix",time.toEpochMilli()/1000L);d.put("receivedtime",time.plusSeconds(2).toString());}
  if("StationCapture".equals(type)){d.put("locationCode","stationip:36.103.141.12");d.put("locationId","G0045360150030");d.put("datasource","ZdTrails:StationCapture");d.put("deviceid","SIM-STATION-"+index);d.put("deviceip","36.103.141.12");d.put("tollcode","G0045360150030");d.put("tollname","江西油田站");d.put("snapshottime",time.toString());d.put("snapshottimeunix",time.toEpochMilli()/1000L);d.put("receivedtime",Instant.now().toString());d.put("datauuid",sourceId(key));}
  if("ServiceAreaCapture".equals(type)){d.put("locationCode","servicearea:SA-01");d.put("locationId","SA-01");d.put("plateno",plate);d.put("crosstime",time.toString());d.put("datauuid",sourceId(key));d.put("servicename","江西南城服务区");d.put("devicename","服务区入口模拟抓拍设备");d.put("ipaddress","36.103.142.13");d.put("vehicletype","小型客车");d.put("axles",d.get("lon")+","+d.get("lat"));d.put("load_time",time.plusSeconds(3).toString());}
  if("FeeStationEnter".equals(type)||"FeeStationExit".equals(type)){d.put("locationCode","stationip:36.103.141.12");d.put("locationId","G0045360150030");d.put("deviceip","36.103.141.12");}
  if("FeeStationExit".equals(type))d.put("big_id",sourceId(key));
  validateSourcePayload(type,d);
  return d;

 }


 static String[] requiredSourceFields(String type){
  if("GantryCapture".equals(type))return new String[]{"big_id","datasource","deviceid","gantrycode","roadcode","sectioncode","deviceip","snapshottime","snapshottimeunix","platenumber"};
  if("BorderWeighingCapture".equals(type))return new String[]{"datauuid","dataSource","dataType","plateNo","siteId","location","checkTime","checkTimeUnix","vehicleWeight","limitWeight","axleNum"};
  if("ProvCapture".equals(type))return new String[]{"guid","datasource","deviceip","headcapturetime","sidecapturetime","tailcapturetime","tailplatenumber","platenumber"};
  if("StationCapture".equals(type))return new String[]{"datasource","deviceid","deviceip","tollcode","tollname","snapshottime","snapshottimeunix","receivedtime","platenumber","datauuid"};
  if("FeeRecord".equals(type))return new String[]{"big_id","vehicleplate","transtime"};
  if("FeeStationEnter".equals(type))return new String[]{"id","passid","cardid","entime","entollstationid","entolllaneid","identifyvehicleid","vehicleid","enaxlecount","enweight","receivetime","load_time"};
  if("FeeStationExit".equals(type))return new String[]{"big_id","id","passid","entime","extime","entollstationid","extollstationid","envehicleid","exvehicleid","fee","payfee","transfee"};
  if("ServiceAreaCapture".equals(type))return new String[]{"datauuid","plateno","crosstime","servicename","devicename","ipaddress","vehicletype","axles","load_time"};
  throw new IllegalArgumentException("Unsupported simulator source type: "+type);
 }
 static void validateSourcePayload(String type,Map<String,Object> payload){
  for(String field:requiredSourceFields(type)){
   Object value=payload.get(field);
   if(value==null||(value instanceof String&&((String)value).trim().isEmpty()))
    throw new IllegalStateException("Simulator payload missing physical source column "+field+" for "+type);
  }
 }
 private static String sourceId(String key){try{byte[]b=java.security.MessageDigest.getInstance("SHA-256").digest(key.getBytes(java.nio.charset.StandardCharsets.UTF_8));StringBuilder s=new StringBuilder();for(byte v:b)s.append(String.format("%02x",v));return s.substring(0,32);}catch(Exception e){throw new IllegalStateException(e);}}
 private static String plate(int n){String prefix=env("SIM_PLATE_PREFIX","赣K");char[]out=new char[5];for(int i=4;i>=0;i--){out[i]=ALPHABET[n%ALPHABET.length];n/=ALPHABET.length;}return prefix+new String(out);}
 private static String env(String k,String d){String v=System.getenv(k);return v==null||v.isEmpty()?d:v;}
}