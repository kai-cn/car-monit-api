package com.ruoyi.vehicle.flink;
import com.fasterxml.jackson.databind.ObjectMapper;import com.fasterxml.jackson.databind.SerializationFeature;import java.util.Map;import java.util.TreeMap;import java.util.Arrays;import java.util.HashSet;import java.util.Set;
import org.apache.flink.api.common.state.StateTtlConfig;
import org.apache.flink.api.common.state.ValueState;
import org.apache.flink.api.common.state.ValueStateDescriptor;
import org.apache.flink.api.common.time.Time;
import org.apache.flink.configuration.Configuration;
import org.apache.flink.streaming.api.functions.KeyedProcessFunction;
import org.apache.flink.util.Collector;
import org.apache.flink.util.OutputTag;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;

/** Global eventId deduplication before plate-key aggregation. */
public class EventDedupFunction extends KeyedProcessFunction<String,TrafficEvent,TrafficEvent>{
 public static final OutputTag<String> CONFLICT=new OutputTag<String>("event-id-conflict-dlq"){};
 private static final ObjectMapper JSON=new ObjectMapper().configure(SerializationFeature.ORDER_MAP_ENTRIES_BY_KEYS,true);private static final Set<String> VOLATILE_FIELDS=new HashSet<String>(Arrays.asList("load_time","receivedtime","receivedtimeunix","ingesttime","ingest_time","createtime","create_time","updated_at","update_time"));
 private final int ttlDays;
 private transient ValueState<String> fingerprintState;
 public EventDedupFunction(int ttlDays){if(ttlDays<1)throw new IllegalArgumentException("ttlDays must be positive");this.ttlDays=ttlDays;}
 @Override public void open(Configuration parameters)throws Exception{
  StateTtlConfig ttl=StateTtlConfig.newBuilder(Time.days(ttlDays)).setUpdateType(StateTtlConfig.UpdateType.OnCreateAndWrite).setStateVisibility(StateTtlConfig.StateVisibility.NeverReturnExpired).build();
  ValueStateDescriptor<String>d=new ValueStateDescriptor<String>("event-id-fingerprint",String.class);d.enableTimeToLive(ttl);fingerprintState=getRuntimeContext().getState(d);
 }
 @Override public void processElement(TrafficEvent e,Context ctx,Collector<TrafficEvent>out)throws Exception{
  if(e==null||e.eventId==null||e.eventId.trim().isEmpty()){ctx.output(CONFLICT,e==null?"null event":e.rawPayload);return;}
  String hash=fingerprint(e);String previous=fingerprintState.value();
  if(previous==null){fingerprintState.update(hash);out.collect(e);return;}
  if(!previous.equals(hash))ctx.output(CONFLICT,e.rawPayload);
 }
 static String key(TrafficEvent e){return safe(e.sourceSystem)+"|"+safe(e.stateType)+"|"+safe(e.eventId);}
 private static String safe(String s){return s==null?"":s;}
 static String fingerprint(TrafficEvent e){
  try{Map<String,Object>canonical=new TreeMap<String,Object>();if(e.payload!=null)for(Map.Entry<String,Object>x:e.payload.entrySet())if(x.getKey()!=null&&!VOLATILE_FIELDS.contains(x.getKey().toLowerCase(java.util.Locale.ROOT)))canonical.put(x.getKey(),x.getValue());String material=e.stateType+"|"+e.sourceKey+"|"+e.plateRaw+"|"+e.plateKey+"|"+e.eventTimeMillis+"|"+e.pointUuid+"|"+e.locationCode+"|"+e.locationId+"|"+e.directionIn+"|"+JSON.writeValueAsString(canonical);byte[]b=MessageDigest.getInstance("SHA-256").digest(material.getBytes(StandardCharsets.UTF_8));StringBuilder s=new StringBuilder();for(byte v:b)s.append(String.format("%02x",v&0xff));return s.toString();}
  catch(Exception ex){throw new IllegalStateException("Cannot fingerprint event "+e.eventId,ex);}
 }
}
