package com.ruoyi.common.utils;

import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;

/**
 * HMAC-SHA256 signing for the internal suspicious-car synchronization request.
 *
 * <p>The shared secret is deployment configuration and must never be sent in the request body.</p>
 */
public final class SuspiciousSyncSignatureUtils
{
    private static final String ALGORITHM = "HmacSHA256";
    private static final int MIN_SECRET_LENGTH = 32;
    private static final int SHA256_HEX_LENGTH = 64;

    private SuspiciousSyncSignatureUtils()
    {
    }

    /**
     * Signs the timestamp, one-time request ID, and canonical payload text.
     *
     * @param secret deployment-only shared secret (at least 32 characters)
     * @param timestamp request timestamp in milliseconds
     * @param requestId unique UUID for replay protection
     * @param payload canonical JSON representation of the trail list
     * @return lowercase hexadecimal HMAC-SHA256
     * @throws GeneralSecurityException if the HMAC provider is unavailable
     */
    public static String sign(String secret, long timestamp, String requestId, String payload)
            throws GeneralSecurityException
    {
        if (!hasStrongSecret(secret))
        {
            throw new IllegalArgumentException("Suspicious sync shared secret must contain at least 32 characters");
        }
        if (requestId == null || requestId.isEmpty() || payload == null)
        {
            throw new IllegalArgumentException("Suspicious sync request ID and payload are required");
        }

        String canonicalMessage = timestamp + "\n" + requestId + "\n" + payload;
        Mac mac = Mac.getInstance(ALGORITHM);
        mac.init(new SecretKeySpec(secret.getBytes(StandardCharsets.UTF_8), ALGORITHM));
        return toHex(mac.doFinal(canonicalMessage.getBytes(StandardCharsets.UTF_8)));
    }

    /**
     * Verifies a lowercase hexadecimal signature using constant-time byte comparison.
     */
    public static boolean verify(String secret, long timestamp, String requestId, String payload, String signature)
            throws GeneralSecurityException
    {
        if (!hasStrongSecret(secret) || signature == null || signature.length() != SHA256_HEX_LENGTH
                || !signature.matches("[0-9a-f]{64}"))
        {
            return false;
        }
        String expected = sign(secret, timestamp, requestId, payload);
        return MessageDigest.isEqual(expected.getBytes(StandardCharsets.US_ASCII),
                signature.getBytes(StandardCharsets.US_ASCII));
    }

    /**
     * Returns whether a deployment secret meets the minimum size requirement.
     */
    public static boolean hasStrongSecret(String secret)
    {
        return secret != null && secret.length() >= MIN_SECRET_LENGTH;
    }

    private static String toHex(byte[] bytes)
    {
        char[] alphabet = "0123456789abcdef".toCharArray();
        char[] result = new char[bytes.length * 2];
        for (int i = 0; i < bytes.length; i++)
        {
            int value = bytes[i] & 0xff;
            result[i * 2] = alphabet[value >>> 4];
            result[i * 2 + 1] = alphabet[value & 0x0f];
        }
        return new String(result);
    }
}
