package com.ruoyi.vehicle.flink;
import org.junit.jupiter.api.Test;import java.util.*;import static org.junit.jupiter.api.Assertions.*;
class TrailAssemblerTest{
 @Test void createsOnlyWithEntryAndExitEvidenceAndUsesTextArrayElements(){
  TrafficEvent enter=e("FeeStationEnter","2026-11-30T10:00:00Z","p1");enter.payload.put("entollstationid","IN");enter.payload.put("identifyvehicleid","赣K05828");
  TrafficEvent point=e("GantryCapture","2026-11-30T10:10:00Z","p2");TrafficEvent exit=e("FeeStationExit","2026-11-30T11:00:00Z","p3");
  exit.payload.put("entime","2026-11-30T10:00:00Z");exit.payload.put("envehicleid","赣K05828");exit.payload.put("extollstationid","OUT");exit.payload.put("exvehicleid","赣K05828");
  assertNull(TrailAssembler.assemble(Arrays.asList(enter,point),1));TrailRecord r=TrailAssembler.assemble(Arrays.asList(exit,point,enter),1);
  assertNotNull(r);assertEquals("赣K05828",r.envehicleid);assertEquals("OUT",r.extollstationid);assertEquals(3,r.trailpoints.size());assertNotNull(r.cid);assertTrue(r.trailpoints.get(0).contains("+08:00"));
 }
 @Test void rejectsTripLongerThanSevenDays(){TrafficEvent enter=e("FeeStationEnter","2026-11-01T00:00:00Z","p1");enter.payload.put("identifyvehicleid","赣K05828");TrafficEvent exit=e("FeeStationExit","2026-11-09T00:00:00Z","p2");exit.payload.put("entime","2026-11-01T00:00:00Z");exit.payload.put("envehicleid","赣K05828");assertNull(TrailAssembler.assemble(Arrays.asList(enter,exit),1));}
 @Test void acceptsExactlySevenDays(){TrafficEvent enter=e("FeeStationEnter","2026-11-01T00:00:00Z","p1");enter.payload.put("identifyvehicleid","赣K05828");TrafficEvent exit=e("FeeStationExit","2026-11-08T00:00:00Z","p2");exit.payload.put("entime","2026-11-01T00:00:00Z");exit.payload.put("envehicleid","赣K05828");assertNotNull(TrailAssembler.assemble(Arrays.asList(enter,exit),1));}
 private TrafficEvent e(String type,String time,String id){TrafficEvent e=new TrafficEvent();e.stateType=type;e.pointUuid=id;e.plateKey="赣K05828";e.plateRaw=e.plateKey;e.eventTime=time;e.eventTimeMillis=java.time.Instant.parse(time).toEpochMilli();e.payload=new HashMap<String,Object>();return e;}
}