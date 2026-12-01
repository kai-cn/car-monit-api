package com.ruoyi.vehicle.flink;
import org.junit.jupiter.api.Test;
import static org.junit.jupiter.api.Assertions.*;
class TrafficEventParserTest {
 @Test void parsesGantryAndKeepsStableIdentity(){
  String json="{\"stateType\":\"ZdTrails:GantryCapture\",\"eventTime\":\"2026-11-30T10:00:00+08:00\",\"payload\":{\"platenumber\":\"赣K05828\",\"datauuid\":\"abc\",\"deviceip\":\"36.1.1.1\"}}";
  TrafficEvent e=TrafficEventParser.parse(json);assertNotNull(e);assertEquals("GantryCapture",e.stateType);assertEquals("赣K05828",e.plateKey);assertTrue(e.eventTimeMillis>0);assertTrue(e.pointUuid.contains("abc"));
 }
 @Test void stripsFeePlateColorSuffixButKeepsOriginal(){
  String json="{\"stateType\":\"FeeRecord\",\"eventTime\":\"2026-11-30T10:00:00+08:00\",\"payload\":{\"vehicleplate\":\"赣B21E85_0\",\"big_id\":\"id-1\"}}";
  TrafficEvent e=TrafficEventParser.parse(json);assertNotNull(e);assertEquals("赣B21E85",e.plateKey);assertEquals("赣B21E85_0",e.plateRaw);
 }
 @Test void rejectsEventsWithoutBusinessTime(){assertNull(TrafficEventParser.parse("{\"stateType\":\"GantryCapture\",\"payload\":{\"platenumber\":\"赣A12345\"}}"));}
}