package com.ruoyi.common.utils;

import org.junit.jupiter.api.Test;

import java.security.GeneralSecurityException;

import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * Cross-service contract tests for suspicious synchronization HMAC signatures.
 */
class SuspiciousSyncSignatureUtilsTest
{
    private static final String SECRET = "0123456789abcdef0123456789abcdef";
    private static final long TIMESTAMP = 1730000000000L;
    private static final String REQUEST_ID = "123e4567-e89b-12d3-a456-426614174000";
    private static final String PAYLOAD = "[{\\"trailUuid\\":\\"T-1\\",\\"enterTime\\":1730000000000}]";

    @Test
    void signatureIsAcceptedForIdenticalCanonicalRequest() throws GeneralSecurityException
    {
        String signature = SuspiciousSyncSignatureUtils.sign(SECRET, TIMESTAMP, REQUEST_ID, PAYLOAD);

        assertTrue(SuspiciousSyncSignatureUtils.verify(
                SECRET, TIMESTAMP, REQUEST_ID, PAYLOAD, signature));
        assertTrue(SuspiciousSyncSignatureUtils.hasStrongSecret(SECRET));
    }

    @Test
    void signatureRejectsPayloadTimestampNonceAndSecretChanges() throws GeneralSecurityException
    {
        String signature = SuspiciousSyncSignatureUtils.sign(SECRET, TIMESTAMP, REQUEST_ID, PAYLOAD);

        assertFalse(SuspiciousSyncSignatureUtils.verify(
                SECRET, TIMESTAMP, REQUEST_ID, PAYLOAD + " ", signature));
        assertFalse(SuspiciousSyncSignatureUtils.verify(
                SECRET, TIMESTAMP + 1, REQUEST_ID, PAYLOAD, signature));
        assertFalse(SuspiciousSyncSignatureUtils.verify(
                SECRET, TIMESTAMP, "123e4567-e89b-12d3-a456-426614174001", PAYLOAD, signature));
        assertFalse(SuspiciousSyncSignatureUtils.verify(
                "abcdef0123456789abcdef0123456789", TIMESTAMP, REQUEST_ID, PAYLOAD, signature));
    }

    @Test
    void weakOrMissingSecretFailsClosed() throws GeneralSecurityException
    {
        assertFalse(SuspiciousSyncSignatureUtils.hasStrongSecret(null));
        assertFalse(SuspiciousSyncSignatureUtils.hasStrongSecret("car_monit_pt"));
        assertFalse(SuspiciousSyncSignatureUtils.verify(
                "car_monit_pt", TIMESTAMP, REQUEST_ID, PAYLOAD, "0000000000000000000000000000000000000000000000000000000000000000"));
        assertThrows(IllegalArgumentException.class,
                () -> SuspiciousSyncSignatureUtils.sign("short", TIMESTAMP, REQUEST_ID, PAYLOAD));
    }

    @Test
    void malformedSignatureIsRejected() throws GeneralSecurityException
    {
        assertFalse(SuspiciousSyncSignatureUtils.verify(
                SECRET, TIMESTAMP, REQUEST_ID, PAYLOAD, "not-a-signature"));
    }
}
