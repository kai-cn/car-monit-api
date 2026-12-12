package com.ruoyi.flink.archive;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.Map;
import org.junit.jupiter.api.Test;

/** PII 保护：HMAC 与 Python 逐字节一致；AES-GCM 格式自描述且可往返。 */
class PiiProtectorTest {

    /** 与 Python 基座相同的密钥与输入，token 必须逐字符一致。 */
    private static final String PLATE_KEY_HEX = "0f0e0d0c0b0a09080706050403020100";

    private static final String EXPECTED_TOKEN =
            "v1:76dd184d5e4c031206a17e08fb380fd3dbb1622cf412fb1436a8130e7639f23f";

    private static final String AES_KEY_HEX =
            "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f";

    @Test
    void plateTokenMatchesPythonImplementation() {
        PiiProtector protector = new PiiProtector(null, 0,
                PiiProtector.decodeKey("hex:" + PLATE_KEY_HEX, 16), "v1");
        assertThat(protector.plateToken("赣B21E85")).isEqualTo(EXPECTED_TOKEN);
    }

    @Test
    void plateTokenTrimsInput() {
        PiiProtector protector = new PiiProtector(null, 0,
                PiiProtector.decodeKey("hex:" + PLATE_KEY_HEX, 16), "v1");
        assertThat(protector.plateToken("  赣B21E85  ")).isEqualTo(EXPECTED_TOKEN);
    }

    @Test
    void emptyPlateGivesNull() {
        PiiProtector protector = new PiiProtector(null, 0,
                PiiProtector.decodeKey("hex:" + PLATE_KEY_HEX, 16), "v1");
        assertThat(protector.plateToken(null)).isNull();
        assertThat(protector.plateToken("  ")).isNull();
    }

    @Test
    void aesGcmRoundTrip() {
        PiiProtector protector = new PiiProtector(
                PiiProtector.decodeKey("hex:" + AES_KEY_HEX, 32), 1,
                PiiProtector.decodeKey("hex:" + PLATE_KEY_HEX, 16), "v1");
        byte[] plaintext = "{\"big_id\":\"SAMPLE-0001\"}".getBytes(StandardCharsets.UTF_8);
        byte[] cipher = protector.protect(plaintext);

        assertThat(new String(cipher, 0, 4, StandardCharsets.US_ASCII)).isEqualTo("LKE1");
        assertThat(cipher[4] & 0xFF).isEqualTo(1);
        assertThat(cipher.length).isEqualTo(4 + 1 + 12 + plaintext.length + 16);
        assertThat(protector.unprotect(cipher)).isEqualTo(plaintext);
    }

    @Test
    void cipherIsNonDeterministic() {
        PiiProtector protector = new PiiProtector(
                PiiProtector.decodeKey("hex:" + AES_KEY_HEX, 32), 1, null, null);
        byte[] plaintext = "same".getBytes(StandardCharsets.UTF_8);
        assertThat(protector.protect(plaintext)).isNotEqualTo(protector.protect(plaintext));
    }

    @Test
    void rejectsTamperedCipher() {
        PiiProtector protector = new PiiProtector(
                PiiProtector.decodeKey("hex:" + AES_KEY_HEX, 32), 1, null, null);
        byte[] cipher = protector.protect("payload".getBytes(StandardCharsets.UTF_8));
        cipher[cipher.length - 1] ^= 0x01;
        assertThatThrownBy(() -> protector.unprotect(cipher))
                .isInstanceOf(IllegalStateException.class);
    }

    @Test
    void hexWinsOverBase64WhenAmbiguous() {
        // 64 个 hex 字符同时也是合法 base64；必须按 hex 解析成 32 字节，而不是 48 字节
        byte[] key = PiiProtector.decodeKey(AES_KEY_HEX, 32);
        assertThat(key).hasSize(32);
    }

    @Test
    void supportsExplicitPrefixes() {
        assertThat(PiiProtector.decodeKey("raw:0123456789abcdef", 16)).hasSize(16);
        String base64 = java.util.Base64.getEncoder()
                .encodeToString("0123456789abcdef".getBytes(StandardCharsets.UTF_8));
        assertThat(PiiProtector.decodeKey("base64:" + base64, 16)).hasSize(16);
    }

    @Test
    void keyVersionMapping() {
        Map<String, String> keys = new LinkedHashMap<String, String>();
        keys.put("v1", "x");
        keys.put("v3", "x");
        assertThat(PiiProtector.keyVersionId("v3", java.util.Arrays.asList("v1", "v3")))
                .isEqualTo(3);
        assertThatThrownBy(() -> PiiProtector.keyVersionId("v300",
                java.util.Arrays.asList("v1", "v3")))
                .isInstanceOf(IllegalArgumentException.class);
    }
}
