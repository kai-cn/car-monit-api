package com.ruoyi.base.flink.util;

import com.alibaba.fastjson2.JSON;
import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.base.flink.model.TrailPoint;
import com.ruoyi.base.flink.model.TrailVersion;
import org.junit.jupiter.api.Test;

import java.util.Arrays;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class TrailJsonCodecTest {

    @Test
    void pointJsonMatchesTrailpointsSampleShape() {
        TrailPoint point = new TrailPoint();
        point.setPointUuid("p1");
        point.setStateType("GantryCapture");
        point.setCaptureTime(1_760_000_000_000L);
        point.setLocationCode("gantryip:36.103.130.67");
        point.setLocationId("G151736058000810010");
        point.setPlateNumber("赣K05828");
        point.setSectionCode("200R50061360829000");
        point.getAttributes().put("orgCode", "030000011");
        JSONObject json = JSON.parseObject(TrailJsonCodec.pointToJson(point));
        assertEquals("ZdTrails:GantryCapture", json.getString("stateType"));
        assertEquals("赣K05828", json.getString("platenumber"));
        assertEquals("gantryip:36.103.130.67", json.getString("locationCode"));
        assertEquals("G151736058000810010", json.getString("locationId"));
        assertTrue(json.getString("captureTime").endsWith("+08:00"));
    }

    @Test
    void redisTrailInfoIncludesVersionAndTypedTrailBo() {
        TrailVersion version = new TrailVersion();
        version.setTrajectoryId("abc123");
        version.setVersionUuid("v2");
        version.setVersionNo(2);
        version.setPlateKey("赣K05828");
        version.setType(0);
        version.setPointCount(1);
        version.setEnterTime(1_760_000_000_000L);
        version.setExitTime(1_760_000_060_000L);
        version.setCreatedAt(1_760_000_100_000L);
        version.setVersionReason(TrailVersion.REASON_APPEND);
        TrailPoint p = new TrailPoint();
        p.setPointUuid("p1");
        p.setStateType("GantryCapture");
        p.setCaptureTime(1_760_000_000_000L);
        p.setPlateNumber("赣K05828");
        version.setPoints(Arrays.asList(p));

        JSONObject json = JSON.parseObject(TrailJsonCodec.trailInfoJson(version));
        assertEquals("com.ruoyi.base.domain.TrailInfo", json.getString("@type"));
        assertEquals(2, json.getIntValue("versionNo"));
        JSONObject tracks = json.getJSONObject("tracks");
        assertTrue(tracks.getString("trailPoints").contains("\"pointUuid\""));
        assertFalse(tracks.getString("trailPoints").contains("@type"));
        assertEquals("com.ruoyi.base.domain.TrailBo",
                json.getJSONArray("trailList").getJSONObject(0).getString("@type"));
    }
}
