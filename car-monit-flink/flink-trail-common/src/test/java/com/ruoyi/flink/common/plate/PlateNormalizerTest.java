/*
 * @description 车牌规范化单元测试。重点覆盖收费流水的「车牌_颜色码」写法、全角字符、
 *              占位车牌与颜色码 0 的合法值——这些是跨源聚合最容易出错的边界。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 */
package com.ruoyi.flink.common.plate;

import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

class PlateNormalizerTest {

    private final PlateNormalizer normalizer = new PlateNormalizer(false);

    @Test
    void shouldSplitColorSuffixFromFeeRecordPlate() {
        PlateNormalizer.Plate plate = normalizer.parse("赣B21E85_0");
        assertThat(plate.valid()).isTrue();
        assertThat(plate.core()).isEqualTo("赣B21E85");
        assertThat(plate.colorCode()).isEqualTo("0");
        assertThat(plate.key()).isEqualTo("赣B21E85");
    }

    @Test
    void shouldKeepColorInKeyWhenConfigured() {
        PlateNormalizer withColor = new PlateNormalizer(true);
        assertThat(withColor.parse("赣B21E85_0").key()).isEqualTo("赣B21E85_0");
        assertThat(withColor.parse("赣B21E85_2").key()).isEqualTo("赣B21E85_2");
    }

    @Test
    void shouldNormalizeFullWidthAndLowerCase() {
        PlateNormalizer.Plate plate = normalizer.parse("　赣b21e85 ");
        assertThat(plate.valid()).isTrue();
        assertThat(plate.core()).isEqualTo("赣B21E85");
    }

    @Test
    void shouldRejectPlaceholderPlate() {
        assertThat(normalizer.parse("无牌").valid()).isFalse();
        assertThat(normalizer.parse("").valid()).isFalse();
        assertThat(normalizer.parse(null).valid()).isFalse();
    }

    @Test
    void shouldAcceptNewEnergyPlate() {
        assertThat(normalizer.parse("赣AD12345").valid()).isTrue();
    }

    @Test
    void shouldRejectNonChinesePlate() {
        assertThat(normalizer.parse("ABC1234").valid()).isFalse();
    }
}
