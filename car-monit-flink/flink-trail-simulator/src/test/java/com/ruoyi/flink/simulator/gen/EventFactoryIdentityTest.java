/*
 * @description 67/68 号标识契约回归：同一行程在重放/重灌时必须生成逐字节相同的
 *              datauuid / cid / pointUuid，且 pointUuid 必须等于对应流水表的业务键
 *              （收费三表=cid 32hex，抓拍五表=datauuid UUIDv7），不得再取 big_id/guid/id。
 */
package com.ruoyi.flink.simulator.gen;

import com.ruoyi.flink.common.enumtype.StateType;
import com.ruoyi.flink.common.network.RoadNetwork;
import com.ruoyi.flink.common.util.UuidV7;
import com.ruoyi.flink.simulator.network.RoadNetworkFactory;
import org.junit.jupiter.api.Test;

import java.time.Instant;
import java.util.ArrayList;
import java.util.EnumSet;
import java.util.HashSet;
import java.util.List;
import java.util.Random;
import java.util.Set;

import static org.assertj.core.api.Assertions.assertThat;

class EventFactoryIdentityTest {

    private static final Set<StateType> FEE_TYPES = EnumSet.of(
            StateType.FEE_RECORD, StateType.FEE_STATION_ENTER, StateType.FEE_STATION_EXIT);

    private static List<String> fingerprint(int trips, long seed) {
        RoadNetwork network = RoadNetworkFactory.build();
        TripPlanner planner = new TripPlanner(network);
        EventFactory factory = new EventFactory();
        Random random = new Random(seed);
        long start = Instant.parse("2026-12-05T00:00:00Z").getEpochSecond();
        Set<StateType> needed = EnumSet.allOf(StateType.class);
        List<String> out = new ArrayList<String>();
        for (int i = 0; i < trips; i++) {
            Instant now = Instant.ofEpochSecond(start + i * 600L);
            TripPlan plan = planner.plan(random, now);
            if (plan == null) {
                continue;
            }
            for (SimEvent event : factory.build(plan, random, now, needed)) {
                out.add(event.getStateType().code() + "|" + event.getSourceKey() + "|"
                        + event.getPointUuid());
            }
        }
        return out;
    }

    @Test
    void sameSeedProducesIdenticalIdentity() {
        List<String> first = fingerprint(120, 20261228L);
        List<String> second = fingerprint(120, 20261228L);
        assertThat(first).isNotEmpty();
        assertThat(second).isEqualTo(first);
    }

    @Test
    void pointUuidEqualsSourceBusinessKeyAndIsUnique() {
        RoadNetwork network = RoadNetworkFactory.build();
        TripPlanner planner = new TripPlanner(network);
        EventFactory factory = new EventFactory();
        Random random = new Random(20261228L);
        long start = Instant.parse("2026-12-05T00:00:00Z").getEpochSecond();
        Set<StateType> needed = EnumSet.allOf(StateType.class);
        Set<String> seen = new HashSet<String>();
        int checked = 0;
        for (int i = 0; i < 200; i++) {
            Instant now = Instant.ofEpochSecond(start + i * 600L);
            TripPlan plan = planner.plan(random, now);
            if (plan == null) {
                continue;
            }
            for (SimEvent event : factory.build(plan, random, now, needed)) {
                StateType type = event.getStateType();
                String pointUuid = event.getPointUuid();
                assertThat(pointUuid).as("%s pointUuid 为空", type).isNotBlank();
                if (FEE_TYPES.contains(type)) {
                    Object cid = event.getPayload().get("cid");
                    assertThat(cid).as("%s 缺 cid", type).isNotNull();
                    assertThat(pointUuid).as("%s pointUuid 应等于 cid", type).isEqualTo(String.valueOf(cid));
                    assertThat(pointUuid).matches("^[0-9a-f]{32}$");
                } else {
                    Object datauuid = event.getPayload().get("datauuid");
                    assertThat(datauuid).as("%s 缺 datauuid", type).isNotNull();
                    assertThat(pointUuid).as("%s pointUuid 应等于 datauuid", type)
                            .isEqualTo(String.valueOf(datauuid));
                    assertThat(UuidV7.isV7(pointUuid)).as("%s datauuid 应为 UUIDv7: %s", type, pointUuid).isTrue();
                }
                assertThat(seen.add(pointUuid)).as("pointUuid 重复: %s", pointUuid).isTrue();
                checked++;
            }
        }
        assertThat(checked).isGreaterThan(1000);
    }
}
