package com.ruoyi.vehicle.flink;
import org.junit.jupiter.api.Test;import static org.junit.jupiter.api.Assertions.*;
class TrailVersionMetadataTest{
 @Test void versionUuidIsDeterministicAndMonotonicByVersion(){String a=TrailAggregateFunction.versionUuid("trip-abc",1L);String b=TrailAggregateFunction.versionUuid("trip-abc",1L);String c=TrailAggregateFunction.versionUuid("trip-abc",2L);assertEquals(a,b);assertNotEquals(a,c);assertDoesNotThrow(()->java.util.UUID.fromString(a));}
}