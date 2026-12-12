package com.ruoyi.flink.archive;

import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.Base64;
import java.util.Collections;
import java.util.HexFormat;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import javax.crypto.Cipher;
import javax.crypto.Mac;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/**
 * PII 保护：车牌 HMAC 令牌化 + payload AES-256-GCM 加密。
 *
 * <p><b>与 Python 基座二进制兼容</b>（{@code car-monit-lakehouse/src/lakehouse/crypto.py}）：
 * <pre>
 *   plate_token   = "&lt;keyName&gt;:&lt;hex(HMAC-SHA256(key, plateGroupKey.trim()))&gt;"
 *   payload_cipher= "LKE1" | keyVersion(1B) | nonce(12B) | ciphertext+tag
 *   AAD           = "lakehouse:bronze:payload:v1"
 * </pre>
 * 因此 Java 写的行能被 Python 的 {@code unprotect()} 解开，反之亦然——这是对拍的前提。
 *
 * <p><b>密钥解析</b>：支持 {@code hex:} / {@code base64:} / {@code raw:} 前缀；
 * 无前缀时十六进制优先（64 个 hex 字符同时也是合法 base64，先试 base64 会把 32 字节
 * 密钥解成 48 字节，AES-256 报错且错得隐蔽）。
 *
 * @author A-流
 * @since T-05
 */
public final class PiiProtector {

    private static final byte[] MAGIC = {'L', 'K', 'E', '1'};

    private static final byte[] AAD =
            "lakehouse:bronze:payload:v1".getBytes(StandardCharsets.UTF_8);

    private static final int NONCE_BYTES = 12;

    private static final int GCM_TAG_BITS = 128;

    private final byte[] aesKey;

    private final int aesKeyVersion;

    private final byte[] plateKey;

    private final String plateKeyName;

    private final SecureRandom random;

    /**
     * @param aesKey        AES-256 密钥（32 字节），可为 null 表示不加密（仅 dev）
     * @param aesKeyVersion 1..255
     * @param plateKey      HMAC 密钥（≥16 字节），可为 null 表示不令牌化
     * @param plateKeyName  形如 {@code v1}，写入 token 前缀
     */
    public PiiProtector(byte[] aesKey,
                        int aesKeyVersion,
                        byte[] plateKey,
                        String plateKeyName) {
        if (aesKey != null && aesKey.length != 32) {
            throw new IllegalArgumentException("AES-256 需要 32 字节密钥，实际 " + aesKey.length);
        }
        if (aesKeyVersion < 0 || aesKeyVersion > 255) {
            throw new IllegalArgumentException("密钥版本必须在 1..255");
        }
        if (plateKey != null && plateKey.length < 16) {
            throw new IllegalArgumentException("HMAC 密钥至少 16 字节");
        }
        this.aesKey = aesKey == null ? null : aesKey.clone();
        this.aesKeyVersion = aesKeyVersion;
        this.plateKey = plateKey == null ? null : plateKey.clone();
        this.plateKeyName = plateKeyName;
        this.random = new SecureRandom();
    }

    /**
     * 从配置构造。密钥表形如 {@code {"v1":"hex:..."}}。
     *
     * @param aesKeys       AES 密钥表
     * @param aesActiveKey  活跃版本名
     * @param plateKeys     车牌 HMAC 密钥表
     * @param plateActiveKey 活跃版本名
     * @return 保护器；密钥缺失时对应能力关闭
     */
    public static PiiProtector fromKeys(Map<String, String> aesKeys,
                                        String aesActiveKey,
                                        Map<String, String> plateKeys,
                                        String plateActiveKey) {
        byte[] aesKey = null;
        int version = 0;
        if (aesActiveKey != null && aesKeys != null && aesKeys.containsKey(aesActiveKey)) {
            aesKey = decodeKey(aesKeys.get(aesActiveKey), 32);
            version = keyVersionId(aesActiveKey, sorted(aesKeys));
        }
        byte[] plateKey = null;
        String plateName = null;
        if (plateActiveKey != null && plateKeys != null && plateKeys.containsKey(plateActiveKey)) {
            plateKey = decodeKey(plateKeys.get(plateActiveKey), 16);
            plateName = plateActiveKey;
        }
        return new PiiProtector(aesKey, version, plateKey, plateName);
    }

    /**
     * 车牌令牌化。
     *
     * @param plateGroupKey 车牌分组键
     * @return {@code keyName:hex}；入参为空或未配置密钥时返回 null
     */
    public String plateToken(String plateGroupKey) {
        if (plateGroupKey == null || plateGroupKey.trim().isEmpty() || plateKey == null) {
            return null;
        }
        try {
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(new SecretKeySpec(plateKey, "HmacSHA256"));
            byte[] digest = mac.doFinal(
                    plateGroupKey.trim().getBytes(StandardCharsets.UTF_8));
            return plateKeyName + ":" + HexFormat.of().formatHex(digest);
        } catch (Exception e) {
            throw new IllegalStateException("HMAC-SHA256 不可用", e);
        }
    }

    /**
     * 加密 payload。
     *
     * @param plaintext 明文
     * @return {@code LKE1|ver|nonce|ct+tag}；未配置密钥时原样返回（仅 dev）
     */
    public byte[] protect(byte[] plaintext) {
        if (aesKey == null) {
            return plaintext;
        }
        try {
            byte[] nonce = new byte[NONCE_BYTES];
            random.nextBytes(nonce);
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.ENCRYPT_MODE,
                    new SecretKeySpec(aesKey, "AES"),
                    new GCMParameterSpec(GCM_TAG_BITS, nonce));
            cipher.updateAAD(AAD);
            byte[] sealed = cipher.doFinal(plaintext);

            byte[] out = new byte[MAGIC.length + 1 + NONCE_BYTES + sealed.length];
            System.arraycopy(MAGIC, 0, out, 0, MAGIC.length);
            out[MAGIC.length] = (byte) aesKeyVersion;
            System.arraycopy(nonce, 0, out, MAGIC.length + 1, NONCE_BYTES);
            System.arraycopy(sealed, 0, out, MAGIC.length + 1 + NONCE_BYTES, sealed.length);
            return out;
        } catch (Exception e) {
            throw new IllegalStateException("AES-GCM 加密失败", e);
        }
    }

    /**
     * 解密（排障/对拍用；生产写入路径不调用）。
     *
     * @param blob 密文
     * @return 明文
     */
    public byte[] unprotect(byte[] blob) {
        if (aesKey == null) {
            return blob;
        }
        if (blob == null || blob.length < MAGIC.length + 1 + NONCE_BYTES) {
            throw new IllegalArgumentException("密文长度不足");
        }
        for (int i = 0; i < MAGIC.length; i++) {
            if (blob[i] != MAGIC[i]) {
                throw new IllegalArgumentException("密文头不匹配");
            }
        }
        int version = blob[MAGIC.length] & 0xFF;
        if (version != aesKeyVersion) {
            throw new IllegalArgumentException("密钥版本不匹配: " + version);
        }
        try {
            byte[] nonce = new byte[NONCE_BYTES];
            System.arraycopy(blob, MAGIC.length + 1, nonce, 0, NONCE_BYTES);
            int offset = MAGIC.length + 1 + NONCE_BYTES;
            byte[] sealed = new byte[blob.length - offset];
            System.arraycopy(blob, offset, sealed, 0, sealed.length);

            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.DECRYPT_MODE,
                    new SecretKeySpec(aesKey, "AES"),
                    new GCMParameterSpec(GCM_TAG_BITS, nonce));
            cipher.updateAAD(AAD);
            return cipher.doFinal(sealed);
        } catch (Exception e) {
            throw new IllegalStateException("AES-GCM 解密失败", e);
        }
    }

    /**
     * 解析密钥材料。
     *
     * @param material 带前缀或裸串
     * @param minBytes 最小字节数
     * @return 密钥字节
     */
    public static byte[] decodeKey(String material, int minBytes) {
        if (material == null || material.trim().isEmpty()) {
            throw new IllegalArgumentException("密钥为空");
        }
        String raw = material.trim();
        String lower = raw.toLowerCase(Locale.ROOT);
        for (String prefix : new String[]{"hex:", "base64:", "b64:", "raw:"}) {
            if (lower.startsWith(prefix)) {
                String body = raw.substring(prefix.length()).trim();
                byte[] value;
                if ("hex:".equals(prefix)) {
                    value = HexFormat.of().parseHex(body);
                } else if ("raw:".equals(prefix)) {
                    value = body.getBytes(StandardCharsets.UTF_8);
                } else {
                    value = Base64.getDecoder().decode(body);
                }
                requireLength(value, minBytes);
                return value;
            }
        }
        if (raw.length() % 2 == 0 && raw.matches("[0-9a-fA-F]+")) {
            byte[] value = HexFormat.of().parseHex(raw);
            if (value.length >= minBytes) {
                return value;
            }
        }
        try {
            byte[] value = Base64.getDecoder().decode(raw);
            if (value.length >= minBytes) {
                return value;
            }
        } catch (IllegalArgumentException ignored) {
            // 继续尝试原文
        }
        byte[] value = raw.getBytes(StandardCharsets.UTF_8);
        requireLength(value, minBytes);
        return value;
    }

    private static void requireLength(byte[] value, int minBytes) {
        if (value.length < minBytes) {
            throw new IllegalArgumentException(
                    "密钥长度不足 " + minBytes + " 字节（实际 " + value.length + "）");
        }
    }

    /**
     * 版本名转 1 字节编号：{@code v3}→3，纯数字→数字，其余按排序位置。
     *
     * @param name    版本名
     * @param ordered 全部版本名（已排序）
     * @return 1..255
     */
    public static int keyVersionId(String name, List<String> ordered) {
        int value;
        if (name.startsWith("v") && name.substring(1).matches("\\d+")) {
            value = Integer.parseInt(name.substring(1));
        } else if (name.matches("\\d+")) {
            value = Integer.parseInt(name);
        } else {
            value = 1 + ordered.indexOf(name);
        }
        if (value < 1 || value > 255) {
            throw new IllegalArgumentException("密钥版本 " + name + " 超出 1..255");
        }
        return value;
    }

    private static List<String> sorted(Map<String, String> keys) {
        List<String> names = new ArrayList<String>(keys.keySet());
        Collections.sort(names);
        return names;
    }
}
