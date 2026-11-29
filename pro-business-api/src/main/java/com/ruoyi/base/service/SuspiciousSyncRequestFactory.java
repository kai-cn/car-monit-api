package com.ruoyi.base.service;

import com.alibaba.fastjson2.JSON;
import com.ruoyi.base.domain.SuspiciousCarVO;
import com.ruoyi.base.domain.TrailInfo;
import com.ruoyi.common.utils.SuspiciousSyncSignatureUtils;

import java.security.GeneralSecurityException;
import java.util.List;

/**
 * Builds the authenticated envelope for backend suspicious-car synchronization.
 */
public final class SuspiciousSyncRequestFactory
{
    private SuspiciousSyncRequestFactory()
    {
    }

    /**
     * Serializes the trail payload once and signs that exact text.
     *
     * @param trails source trail records
     * @param secret deployment-only shared HMAC secret
     * @param timestamp request timestamp in milliseconds
     * @param requestId unique UUID used for replay prevention
     * @return request envelope with no client-supplied signing key
     * @throws GeneralSecurityException when HMAC support is unavailable
     */
    public static SuspiciousCarVO create(List<TrailInfo> trails, String secret, long timestamp, String requestId)
            throws GeneralSecurityException
    {
        if (!SuspiciousSyncSignatureUtils.hasStrongSecret(secret))
        {
            throw new IllegalArgumentException("SUSPICIOUS_SYNC_SECRET must contain at least 32 characters");
        }
        if (trails == null || requestId == null || requestId.isEmpty())
        {
            throw new IllegalArgumentException("Trail list and request ID are required");
        }

        String payload = JSON.toJSONString(trails);
        String signature = SuspiciousSyncSignatureUtils.sign(secret, timestamp, requestId, payload);

        SuspiciousCarVO request = new SuspiciousCarVO();
        request.setTimeStamp(timestamp);
        request.setRequestId(requestId);
        request.setPayload(payload);
        request.setSignature(signature);
        return request;
    }
}
