package com.ruoyi.vehicle.flink;
import org.junit.jupiter.api.Test;import java.util.*;import java.math.BigDecimal;import static org.junit.jupiter.api.Assertions.*;
class TrailAssemblerTest{
 @Test void createsOnlyWithEntryAndExitEvidenceAndUsesTextArrayElements()throws Exception{
  TrafficEvent enter=e("FeeStationEnter","2026-11-30T10:00:00Z","p1");enter.payload.put("entollstationid","IN");enter.payload.put("identifyvehicleid","赣K05828");
  TrafficEvent point=e("GantryCapture","2026-11-30T10:10:00Z","p2");point.locationCode="gantryip:G001";TrafficEvent exit=e("FeeStationExit","2026-11-30T11:00:00Z","p3");
  exit.payload.put("entime","2026-11-30T10:00:00Z");exit.payload.put("envehicleid","赣K05828");exit.payload.put("extollstationid","OUT");exit.payload.put("exvehicleid","赣K05828");
  assertNull(TrailAssembler.assemble(Arrays.asList(enter,point),1));LocationInfo d=new LocationInfo();d.locationFlag="1";d.devCode="G001";d.devName="门架一";d.longitude=new BigDecimal("117.5");d.latitude=new BigDecimal("29.5");
  TrailRecord r=TrailAssembler.assemble(Arrays.asList(exit,point,enter),1,new TrailAssembler.LocationResolver(){public LocationInfo get(String key){return "gantryip:G001".equals(key)?d:null;}});
  assertNotNull(r);assertEquals("赣K05828",r.envehicleid);assertEquals("OUT",r.extollstationid);assertEquals(3,r.trailpoints.size());assertNotNull(r.cid);
  TrailRecord r=TrailAssembler.assemble(Arrays.asList(enter,fee,exit),1);assertNotNull(r);assertEquals("赣B21E85",r.envehicleid);assertEquals("赣B21E85",r.exvehicleid);assertTrue(r.trailpoints.get(1).contains("\"platenumber\":\"赣B21E85\""));assertTrue(r.trailpoints.get(1).contains("\"plateRaw\":\"赣B21E85_0\""));
 }
 @Test void normalizesFeeColorSuffixForFittedPlateAndKeepsRawPointValue()throws Exception{
  TrafficEvent enter=e("FeeStationEnter","2026-11-30T10:00:00Z","p1");enter.payload.put("entime","2026-11-30T10:00:00Z");enter.payload.put("identifyvehicleid","赣B21E85_0");
  TrafficEvent fee=e("FeeRecord","2026-11-30T10:10:00Z","p2");fee.plateRaw="赣B21E85_0";fee.payload.put("vehicleplate","赣B21E85_0");
  TrafficEvent exit=e("FeeStationExit","2026-11-30T11:00:00Z","p3");exit.payload.put("entime","2026-11-30T10:00:00Z");exit.payload.put("envehicleid","赣B21E85_0");exit.payload.put("exvehicleid","赣B21E85_0");
  TrailRecord r=TrailAssembler.assemble(Arrays.asList(enter,fee,exit),1);assertNotNull(r);assertEquals("赣B21E85",r.envehicleid);assertEquals("赣B21E85",r.exvehicleid);assertTrue(r.trailpoints.get(1).contains("\\\"platenumber\\\":\\\"赣B21E85\\\""));assertTrue(r.trailpoints.get(1).contains("\\\"plateRaw\\\":\\\"赣B21E85_0\\\""));
 }
 @Test void rejectsTripLongerThanSevenDays(){TrafficEvent enter=e("FeeStationEnter","2026-11-01T00:00:00Z","p1");enter.payload.put("identifyvehicleid","赣K05828");TrafficEvent exit=e("FeeStationExit","2026-11-09T00:00:00Z","p2");exit.payload.put("entime","2026-11-01T00:00:00Z");exit.payload.put("envehicleid","赣K05828");assertNull(TrailAssembler.assemble(Arrays.asList(enter,exit),1));}
 @Test void acceptsExactlySevenDays(){TrafficEvent enter=e("FeeStationEnter","2026-11-01T00:00:00Z","p1");enter.payload.put("identifyvehicleid","赣K05828");TrafficEvent exit=e("FeeStationExit","2026-11-08T00:00:00Z","p2");exit.payload.put("entime","2026-11-01T00:00:00Z");exit.payload.put("envehicleid","赣K05828");assertNotNull(TrailAssembler.assemble(Arrays.asList(enter,exit),1));}
 private TrafficEvent e(String type,String time,String id){TrafficEvent e=new TrafficEvent();e.stateType=type;e.pointUuid=id;e.plateKey="赣K05828";e.plateRaw=e.plateKey;e.eventTime=time;e.eventTimeMillis=java.time.Instant.parse(time).toEpochMilli();e.payload=new HashMap<String,Object>();return e;}
}