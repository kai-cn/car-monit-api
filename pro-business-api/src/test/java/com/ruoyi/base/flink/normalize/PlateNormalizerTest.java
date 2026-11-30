package com.ruoyi.base.flink.normalize;

import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class PlateNormalizerTest {

    @Test
    void parsesColorCodeSuffix() {
        PlateNormalizer.Result result = PlateNormalizer.normalize("赣B21E85_0", false);
        assertEquals("赣B21E85", result.getPlateCore());
        assertEquals(Integer.valueOf(0), result.getPlateColorCode());
        assertEquals("赣B21E85", result.getPlateKey());
        assertTrue(result.isCoreValid());
    }

    @Test
    void keepsColorCodeInKeyWhenConfigured() {
        PlateNormalizer.Result result = PlateNormalizer.normalize("赣B21E85_0", true);
        assertEquals("赣B21E85_0", result.getPlateKey());
    }

    @Test
    void normalizesSpacesAndFullWidth() {
        PlateNormalizer.Result result = PlateNormalizer.normalize(" 赣Ｂ２１Ｅ８５ ", false);
        assertEquals("赣B21E85", result.getPlateCore());
        assertTrue(result.isCoreValid());
    }

    @Test
    void stripsKnownColorWord() {
        PlateNormalizer.Result result = PlateNormalizer.normalize("赣A12345蓝", false);
        assertEquals("赣A12345", result.getPlateCore());
        assertEquals(Integer.valueOf(0), result.getPlateColorCode());
    }

    @Test
    void invalidCoreIsMarkedButNotDropped() {
        PlateNormalizer.Result result = PlateNormalizer.normalize("ABC123", false);
        assertFalse(result.isCoreValid());
        assertEquals("ABC123", result.getPlateKey());
    }

    @Test
    void blankPlateHasNoKey() {
        PlateNormalizer.Result result = PlateNormalizer.normalize("   ", false);
        assertEquals("", result.getPlateKey());
    }
}
