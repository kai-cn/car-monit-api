package com.ruoyi.vehicle.flink;

import com.fasterxml.jackson.databind.ObjectMapper;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.time.*;
import java.util.*;

public final class TrailAssembler {
    private static final ObjectMapper JSON=new ObjectMapper();
    private TrailAssembler(){}
    public static TrailRecord assemble(List<TrafficEvent> input,long versionNo){
        if(input==null||input.isEmpty())return null;
        List<TrafficEvent> events=new ArrayList<TrafficEvent>(input);
        Collections.sort(events,new Comparator<TrafficEvent>(){public int compare(TrafficEvent a,TrafficEvent b){int c=Long.compare(a.eventTimeMillis,b.eventTimeMillis);return c!=0?c:safe(a.pointUuid).compareTo(safe(b.pointUuid));}});
        TrafficEvent enter=null,exit=null;
        for(TrafficEvent e:events){if("FeeStationEnter".equals(e.stateType))enter=e;if("FeeStationExit".equals(e.stateType))exit=e;}
        if(exit==null)return null;
        TrailRecord r=new TrailRecord();r.plateKey=exit.plateKey;r.versionNo=versionNo;
        String embeddedEnter=payload(exit,"entime");
        if(enter!=null){
            r.entime=enter.eventTime;r.entolllaneid=payload(enter,"entolllaneid");r.entollstationid=payload(enter,"entollstationid");
            r.entollstationname=first(enter,"entollstationname");if(r.entollstationname==null)r.entollstationname=payload(exit,"entollstationname");
            r.enaxlecount=integer(enter,"enaxlecount");r.envehicleclass=integer(enter,"envehicleclass");
            r.envehicleid=first(enter,"identifyvehicleid","vehicleid","envehicleid");r.envehicletype=integer(enter,"vehicletype");r.enweight=longValue(enter,"enweight");
        }else if(embeddedEnter!=null){
            r.entime=embeddedEnter;r.entolllaneid=payload(exit,"entolllaneid");r.entollstationid=payload(exit,"entollstationid");
            r.entollstationname=payload(exit,"entollstationname");r.enaxlecount=integer(exit,"enaxlecount");r.envehicleclass=integer(exit,"envehicleclass");
            r.envehicleid=first(exit,"envehicleid","identifyvehicleid");r.envehicletype=integer(exit,"envehicletype");r.enweight=longValue(exit,"enweight");
        }
        r.extime=exit.eventTime;r.extolllaneid=payload(exit,"extolllaneid");r.extollstationid=payload(exit,"extollstationid");r.extollstationname=payload(exit,"extollstationname");
        r.exvehicleclass=integer(exit,"exvehicleclass");r.exvehicleid=first(exit,"exvehicleid","identifyvehicleid");r.exvehicletype=integer(exit,"exvehicletype");r.exweight=longValue(exit,"exweight");
        if(r.entime==null||r.extime==null||r.envehicleid==null)return null;
        long from=parse(r.entime),to=parse(r.extime);if(from<=0||to<from)return null;
        Set<String> seen=new HashSet<String>();
        for(TrafficEvent e:events){
            if(e.eventTimeMillis<from||e.eventTimeMillis>to||!seen.add(e.pointUuid))continue;
            Map<String,Object> p=new LinkedHashMap<String,Object>();p.put("captureTime",Instant.ofEpochMilli(e.eventTimeMillis).toString());
            p.put("stateType","ZdTrails:"+e.stateType);p.put("platenumber",e.plateRaw);p.put("locationId",e.locationId);p.put("locationCode",e.locationCode);p.put("pointUuid",e.pointUuid);
            copy(e,p,"lon","lat","pileNo","sectionCode","orgCode","speed","direction");
            try{r.trailpoints.add(JSON.writeValueAsString(p));}catch(Exception ex){throw new IllegalStateException(ex);}
        }
        r.cid=sha256(r.plateKey+"|"+r.entime+"|"+safe(r.entollstationid)+"|"+safe(enter==null?payload(exit,"passid"):payload(enter,"passid")));
        return r;
    }
    private static void copy(TrafficEvent e,Map<String,Object> p,String...ks){for(String k:ks)if(e.payload.containsKey(k))p.put(k,e.payload.get(k));}
    private static String payload(TrafficEvent e,String k){Object v=e.payload.get(k);return v==null?null:String.valueOf(v);}
    private static String first(TrafficEvent e,String...ks){for(String k:ks){String v=payload(e,k);if(v!=null&&!v.trim().isEmpty())return v;}return null;}
    private static Integer integer(TrafficEvent e,String k){try{return new java.math.BigDecimal(payload(e,k)).intValue();}catch(Exception x){return null;}}
    private static Long longValue(TrafficEvent e,String k){try{return new java.math.BigDecimal(payload(e,k)).longValue();}catch(Exception x){return null;}}
    private static long parse(String s){try{return Instant.parse(s).toEpochMilli();}catch(Exception x){try{return OffsetDateTime.parse(s).toInstant().toEpochMilli();}catch(Exception y){try{return LocalDateTime.parse(s.replace(' ','T')).atZone(ZoneId.of("Asia/Shanghai")).toInstant().toEpochMilli();}catch(Exception z){return -1;}}}}
    private static String safe(String s){return s==null?"":s;}
    private static String sha256(String s){try{byte[]b=MessageDigest.getInstance("SHA-256").digest(s.getBytes(StandardCharsets.UTF_8));StringBuilder x=new StringBuilder();for(byte z:b)x.append(String.format("%02x",z));return x.substring(0,32);}catch(Exception e){throw new IllegalStateException(e);}}
}