package com.ruoyi.vehicle.flink;
import org.junit.jupiter.api.Test;import java.math.BigDecimal;import static org.junit.jupiter.api.Assertions.*;
class RedisDictionarySourceTest{
 @Test void readsExistingFastjsonDictionaryShapesAndBuildsAliases()throws Exception{
  String locations="[{\"@type\":\"com.ruoyi.base.domain.ZdataLocationDict\",\"rawCode\":\"gantryip:10.0.0.1\",\"name\":\"Gantry One\",\"standardCode\":\"G001\",\"longitude\":\"117.5\",\"latitude\":\"29.5\"}]";
  String gantries="[{\"id\":\"1\",\"gantryCode\":\"G001\",\"gantryName\":\"门架一\",\"odsSzdnGantry\":{\"lon\":117.5,\"lat\":29.5,\"roadCode\":\"G35\",\"sectionCode\":\"S1\",\"pileNo\":\"K1+2\",\"direction\":\"上行\",\"isVirtual\":false}}]";
  String stations="[{\"ip\":\"10.0.0.2\",\"tollCode\":\"T001\",\"tollName\":\"收费站一\",\"odsSzdnToll\":{\"longitude\":118.1,\"latitude\":29.1,\"roadCode\":\"G35\",\"sectionCode\":\"S2\"}}]";
  DictionarySnapshot s=RedisDictionarySource.parse(locations,gantries,stations);LocationInfo g=s.locations.get("gantryip:10.0.0.1"),g2=s.locations.get("gantryip:G001"),st=s.locations.get("stationip:10.0.0.2");
  assertNotNull(g);assertEquals("G001",g.standardCode);assertEquals("G35",g2.roadCode);assertEquals(new BigDecimal("117.5"),g2.longitude);assertNotNull(st);assertEquals("T001",st.devCode);
 }
}