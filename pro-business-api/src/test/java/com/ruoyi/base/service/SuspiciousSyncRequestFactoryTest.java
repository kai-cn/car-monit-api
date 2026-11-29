package com.ruoyi.base.service;

import com.alibaba.fastjson2.JSON;
import com.ruoyi.base.domain.SuspiciousCarVO;
import com.ruoyi.base.domain.TrailInfo;
import com.ruoyi.common.utils.SuspiciousSyncSignatureUtils;
import org.junit.jupiter.api.Test;

import java.util.Collections;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * Verifies that sender requests carry the exact signed payload and no client-supplied secret.
 */
class SuspiciousSyncRequestFactoryTest
{
    private static final String SECRET = "0123456789abcdef0123456789abcdef";
    private static final long TIMESTAMP = 1730000000000L;
    private static final String REQUEST_ID = "123e4567-e89b-12d3-a456-426614174000";

    @Test
    void factoryBuildsPayloadAndSignatureUsingIdenticalCanonicalText() throws Exception
    {
        TrailInfo trail = new TrailInfo();
        trail.setTrailUuid("trail-1");

        SuspiciousCarVO request = SuspiciousSyncRequestFactory.create(
                Collections.singletonList(trail), SECRET, TIMESTAMP, REQUEST_ID);

        assertEquals(TIMESTAMP, request.getTimeStamp());
        assertEquals(REQUEST_ID, request.getRequestId());
        assertEquals("trail-1", JSON.parseArray(request.getPayload(), TrailInfo.class).get(0).getTrailUuid());
        assertTrue(SuspiciousSyncSignatureUtils.verify(
                SECRET, TIMESTAMP, REQUEST_ID, request.getPayload(), request.getSignature()));
        assertThrows(NoSuchFieldException.class,
                () -> SuspiciousCarVO.class.getDeclaredField("signatureKey"));
        assertThrows(NoSuchFieldException.class,
                () -> SuspiciousCarVO.class.getDeclaredField("trailInfoList"));
    }

    @Test
    void modifiedPayloadDoesNotPassSignatureVerification() throws Exception
    {
        TrailInfo trail = new TrailInfo();
        trail.setTrailUuid("trail-1");
        SuspiciousCarVO request = SuspiciousSyncRequestFactory.create(
                Collections.singletonList(trail), SECRET, TIMESTAMP, REQUEST_ID);

        assertFalse(SuspiciousSyncSignatureUtils.verify(
                SECRET, TIMESTAMP, REQUEST_ID, request.getPayload() + " ", request.getSignature()));
    }

    @Test
    void weakSecretAndMissingRequestDataAreRejected()
    {
        assertThrows(IllegalArgumentException.class, () -> SuspiciousSyncRequestFactory.create(
                Collections.<TrailInfo>emptyList(), "car_monit_pt", TIMESTAMP, REQUEST_ID));
        assertThrows(IllegalArgumentException.class, () -> SuspiciousSyncRequestFactory.create(
                null, SECRET, TIMESTAMP, REQUEST_ID));
        assertThrows(IllegalArgumentException.class, () -> SuspiciousSyncRequestFactory.create(
                Collections.<TrailInfo>emptyList(), SECRET, TIMESTAMP, ""));
    }

    @Test
    void emptyTrailListProducesAnExplicitSignedEmptyPayload() throws Exception
    {
        SuspiciousCarVO request = SuspiciousSyncRequestFactory.create(
                Collections.<TrailInfo>emptyList(), SECRET, TIMESTAMP, REQUEST_ID);

        assertEquals("[]", request.getPayload());
        assertTrue(SuspiciousSyncSignatureUtils.verify(
                SECRET, TIMESTAMP, REQUEST_ID, request.getPayload(), request.getSignature()));
    }
}
