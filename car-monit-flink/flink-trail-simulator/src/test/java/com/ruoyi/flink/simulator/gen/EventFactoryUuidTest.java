/*
 * @description EventFactory 快速 UUID 的形态与唯一性回归。
 *              替换 SecureRandom UUID 是造数吞吐优化的一部分，但 UUID 一旦格式错误
 *              或碰撞，ODS 主键/轨迹 cid 会直接出错，必须由测试锁死。
 */
package com.ruoyi.flink.simulator.gen;

import org.junit.jupiter.api.Test;

import java.util.HashSet;
import java.util.Set;
import java.util.regex.Pattern;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

class EventFactoryUuidTest {

    private static final Pattern UUID_FORMAT = Pattern.compile(
            "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$");

    @Test
    void uuidHasStandardShapeAndNoCollision() {
        EventFactory factory = new EventFactory();
        Set<String> seen = new HashSet<String>();
        for (int i = 0; i < 50000; i++) {
            String uuid = factory.fastUuid(1_760_000_000_000L + i / 3);
            assertEquals(36, uuid.length(), uuid);
            assertTrue(UUID_FORMAT.matcher(uuid).matches(), uuid);
            assertTrue(com.ruoyi.flink.common.util.UuidV7.isV7(uuid), "must be UUIDv7: " + uuid);
            assertTrue(seen.add(uuid), "duplicate uuid: " + uuid);
        }
    }
}
