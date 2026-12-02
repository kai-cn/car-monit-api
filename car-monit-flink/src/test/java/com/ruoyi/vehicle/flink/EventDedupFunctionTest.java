package com.ruoyi.vehicle.flink;
import org.junit.jupiter.api.Test;import java.util.HashMap;import static org.junit.jupiter.api.Assertions.*;
class EventDedupFunctionTest{
 @Test void scopesIdentityBySourceAndType(){TrafficEvent a=e("IOTDA","GantryCapture","id-1");TrafficEvent b=e("IOTDA","FeeRecord","id-1");assertNotEquals(EventDedupFunction.key(a),EventDedupFunction.key(b));assertEquals(EventDedupFunction.key(a),EventDedupFunction.key(e("IOTDA","GantryCapture","id-1")));}
 @Test void fingerprintIsStableAndDetectsPayloadConflict(){TrafficEvent a=e("IOTDA","GantryCapture","id-1");a.payload.put("platenumber","赣K05828");TrafficEvent b=e("IOTDA","GantryCapture","id-1");b.payload.put("platenumber","赣K05828");assertEquals(EventDedupFunction.fingerprint(a),EventDedupFunction.fingerprint(b));b.payload.put("platenumber","赣K99999");assertNotEquals(EventDedupFunction.fingerprint(a),EventDedupFunction.fingerprint(b));}
 private TrafficEvent e(String source,String type,String id){TrafficEvent e=new TrafficEvent();e.sourceSystem=source;e.stateType=type;e.eventId=id;e.pointUuid="p1";e.plateKey="赣K05828";e.eventTimeMillis=1796000000000L;e.payload=new HashMap<String,Object>();return e;}
}
