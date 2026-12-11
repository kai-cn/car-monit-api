package com.ruoyi.contract.hash;

import com.ruoyi.contract.jcs.Jcs;
import com.ruoyi.contract.jcs.JcsException;
import com.ruoyi.contract.json.JsonValue;

import java.nio.charset.Charset;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * {@code payloadHash} 计算：对五个字段做 JCS 规范化后取 SHA-256。
 *
 * <p><b>参与哈希的字段</b>：{@code sourceSystem, sourceEventType, sourceKey,
 * operation, payload}（02 §2.1）。顺序无关——规范化会按键重排——但字段集合不能变。
 * 少一个字段，不同业务键的 DELETE 就可能互相冒充。
 *
 * <p><b>为什么 DELETE 的空 payload 也要带 sourceKey</b>：删除事件的 payload 是空对象，
 * 如果只哈希 payload，所有删除都会算出同一个值，幂等键退化成"全局只有一个删除"。
 *
 * <p>输出形如 {@code sha256:<64 位小写 hex>}，与 Python {@code jcs.payload_hash} 逐字节一致。
 *
 * @author A-契约
 * @since T-01
 */
public final class PayloadHasher {

    /** 参与哈希的字段，顺序与 02 §2.1 一致；实际计算时会被规范化排序。 */
    public static final String[] HASH_FIELDS = {
            "sourceSystem", "sourceEventType", "sourceKey", "operation", "payload"
    };

    private static final Charset UTF_8 = Charset.forName("UTF-8");

    private PayloadHasher() {
        // 工具类
    }

    /**
     * 计算事件的 {@code payloadHash}。
     *
     * @param event 事件对象
     * @return {@code sha256:<hex>}
     * @throws JcsException 事件不是对象、缺字段，或字段值无法规范化（如含 NaN）
     */
    public static String payloadHash(JsonValue event) {
        if (event == null || !event.isObject()) {
            throw new JcsException("事件必须是 JSON 对象");
        }
        Map<String, JsonValue> material = new LinkedHashMap<String, JsonValue>();
        for (String field : HASH_FIELDS) {
            if (!event.has(field)) {
                throw new JcsException("缺少参与哈希的字段: " + field);
            }
            material.put(field, event.get(field));
        }
        byte[] canonical = Jcs.canonicalize(JsonValue.object(material)).getBytes(UTF_8);
        return "sha256:" + sha256Hex(canonical);
    }

    /**
     * 计算任意值树的 SHA-256 小写 hex，不含前缀。
     *
     * @param data 字节
     * @return 64 位小写 hex
     */
    public static String sha256Hex(byte[] data) {
        try {
            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            return toHex(digest.digest(data));
        } catch (NoSuchAlgorithmException e) {
            // SHA-256 是 JRE 必须实现的算法，走到这里说明运行环境被裁剪过
            throw new IllegalStateException("运行环境缺少 SHA-256", e);
        }
    }

    private static String toHex(byte[] bytes) {
        char[] out = new char[bytes.length * 2];
        final char[] hex = "0123456789abcdef".toCharArray();
        for (int i = 0; i < bytes.length; i++) {
            int b = bytes[i] & 0xFF;
            out[i * 2] = hex[b >>> 4];
            out[i * 2 + 1] = hex[b & 0x0F];
        }
        return new String(out);
    }
}
