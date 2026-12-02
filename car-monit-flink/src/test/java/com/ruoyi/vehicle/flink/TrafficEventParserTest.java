package com.ruoyi.vehicle.flink;
import org.junit.jupiter.api.Test;import static org.junit.jupiter.api.Assertions.*;
class TrafficEventParserTest{
 @Test void parsesGantryAndKeepsStableIdentity(){String j="{\"stateType\":\"ZdTrails:GantryCapture\",\"eventTime\":\"2026-11-30T10:00:00+08:00\",\"payload\":{\"platenumber\":\"赣K05828\",\"datauuid\":\"abc\",\"deviceip\":\"36.1.1.1\"}}";TrafficEvent e=TrafficEventParser.parse(j);assertNotNull(e);assertEquals("GantryCapture",e.stateType);assertEquals("赣K05828",e.plateKey);assertTrue(e.eventTimeMillis>0);assertTrue(e.pointUuid.contains("abc"));assertNull(e.directionIn);}
 @Test void parsesLegacyIotdaEnvelopeFromDatasource(){String j="{\"operationType\":\"INSERT\",\"data\":{\"datasource\":\"ZdTrails:GantryCapture\",\"snapshottime\":\"2026-11-30 10:00:00\",\"platenumber\":\"赣K05828\",\"big_id\":\"legacy-1\"}}";TrafficEvent e=TrafficEventParser.parse(j);assertNotNull(e);assertEquals("GantryCapture",e.stateType);assertEquals("ods_rt_szdn_snapshot_flow_addcode",e.sourceTable);assertEquals("legacy-1",e.sourceKey);}
 @Test void stripsFeeColorSuffixButKeepsRawPlate(){String j="{\"stateType\":\"FeeRecord\",\"eventTime\":\"2026-11-30T10:00:00+08:00\",\"payload\":{\"vehicleplate\":\"赣B21E85_0\",\"big_id\":\"id-1\"}}";TrafficEvent e=TrafficEventParser.parse(j);assertNotNull(e);assertEquals("赣B21E85",e.plateKey);assertEquals("赣B21E85_0",e.plateRaw);}
 @Test void mapsAllKnownTrafficFamiliesToTheirPhysicalTables(){
  assertSource("GantryCapture","snapshottime","ods_rt_szdn_snapshot_flow_addcode");
  assertSource("ProvCapture","headcapturetime","ods_rt_szdn_snapshot_flow_provcapture_addcode");
  assertSource("StationCapture","snapshottime","ods_rt_szdn_snapshot_flow_stationcapture_addcode");
  assertSource("BorderWeighingCapture","checkTime","ods_szdn_province_border_vehicle_weight_newstructure");
  assertSource("FeeRecord","transtime","ods_lwzxsfsj_fee_records_01");
  assertSource("FeeStationEnter","entime","ods_lwzxsfsj_fee_station_enter_01");
  assertSource("FeeStationExit","extime","ods_lwzxsfsj_fee_station_exit_01");
  assertSource("ServiceAreaCapture","crosstime","UNMAPPED_SERVICE_AREA_SOURCE");
 }
 private void assertSource(String type,String timeField,String expectedTable){
  String json="{\"stateType\":\""+type+"\",\"payload\":{\"platenumber\":\"赣K05828\",\""+timeField+"\":\"2026-11-30T10:00:00+08:00\"}}";
  TrafficEvent event=TrafficEventParser.parse(json);assertNotNull(event,type);assertEquals(expectedTable,event.sourceTable,type);
 }
 @Test void preservesStableRootSourceKeyForRawReconciliation(){String j="{\"stateType\":\"GantryCapture\",\"sourceKey\":\"sim-run-1-GantryCapture-0\",\"eventTime\":\"2026-11-30T10:00:00+08:00\",\"payload\":{\"platenumber\":\"赣K05828\"}}";TrafficEvent e=TrafficEventParser.parse(j);assertNotNull(e);assertEquals("sim-run-1-GantryCapture-0",e.sourceKey);}
 @Test void parsesServiceAreaPlateAndCrossTime(){String j="{\"stateType\":\"ServiceAreaCapture\",\"payload\":{\"plateno\":\"赣K05828\",\"crosstime\":\"2026-11-30T10:00:00+08:00\"}}";TrafficEvent e=TrafficEventParser.parse(j);assertNotNull(e);assertEquals("赣K05828",e.plateKey);assertEquals("UNMAPPED_SERVICE_AREA_SOURCE",e.sourceTable);}
 @Test void preservesLegacyUpdateAndDeleteOperationsForCorrectionRouting(){
  TrafficEvent update=TrafficEventParser.parse("{\"operationType\":\"UPDATE\",\"data\":{\"datasource\":\"ZdTrails:GantryCapture\",\"bigId\":\"b1\",\"platenumber\":\"赣K05828\",\"snapshottime\":\"2026-11-30T10:00:00+08:00\"}}");
  TrafficEvent delete=TrafficEventParser.parse("{\"operationType\":\"DELETE\",\"data\":{\"datasource\":\"ZdTrails:GantryCapture\",\"bigId\":\"b1\",\"platenumber\":\"赣K05828\",\"snapshottime\":\"2026-11-30T10:00:00+08:00\"}}");
  assertNotNull(update);assertEquals("UPDATE",update.operationType);assertNotNull(delete);assertEquals("DELETE",delete.operationType);
 }
 @Test void acceptsKeyOnlyLegacyDeleteForRawArchiveAndCorrectionDlq(){TrafficEvent e=TrafficEventParser.parse("{\"operationType\":\"DELETE\",\"data\":{\"datasource\":\"ZdTrails:GantryCapture\",\"big_id\":\"legacy-delete-1\"}}");assertNotNull(e);assertEquals("DELETE",e.operationType);assertEquals("legacy-delete-1",e.sourceKey);assertNull(e.plateKey);assertTrue(e.eventTimeMillis>0);}
 @Test void rejectsEventsWithoutBusinessTime(){assertNull(TrafficEventParser.parse("{\"stateType\":\"GantryCapture\",\"payload\":{\"platenumber\":\"赣A12345\"}}"));}
 @Test void normalizesLegacyBorderWeighingDatasourceAlias(){String j="{\\"operationType\\":\\"INSERT\\",\\"data\\":{\\"datasource\\":\\"ZdTrails:BorderWeighing\\",\\"plateNo\\":\\"赣K05828\\",\\"checkTime\\":\\"2026-11-30T10:00:00+08:00\\",\\"datauuid\\":\\"bw-1\\"}}";TrafficEvent e=TrafficEventParser.parse(j);assertNotNull(e);assertEquals("BorderWeighingCapture",e.stateType);assertEquals("ods_szdn_province_border_vehicle_weight_newstructure",e.sourceTable);}\n @Test void parsesEpochSeconds(){String j="{\"stateType\":\"BorderWeighingCapture\",\"payload\":{\"plateNo\":\"赣A12345\",\"checkTimeUnix\":\"1796000000\"}}";TrafficEvent e=TrafficEventParser.parse(j);assertNotNull(e);assertTrue(e.eventTimeMillis>1700000000000L);}
}