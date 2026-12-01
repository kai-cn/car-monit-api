package com.ruoyi.simulator;

import com.ruoyi.simulator.generator.SimulatedEvent;
import com.ruoyi.simulator.generator.SimulatedJourney;
import com.ruoyi.simulator.generator.TrafficEventGenerator;
import com.ruoyi.simulator.network.HighwayNetwork;
import com.ruoyi.simulator.network.HighwayNode;
import com.ruoyi.simulator.network.NetworkFactory;
import org.junit.jupiter.api.Test;

import java.util.HashSet;
import java.util.List;
import java.util.Set;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** 路网与事件生成的核心契约测试。 */
public class SimulatorEngineTest {

    @Test
    public void networkShouldBeConnectedAndWithinGeographicRange() {
        HighwayNetwork network = NetworkFactory.createDefault();
        List<HighwayNode> nodes = network.getNodes();
        List<HighwayNode> gantries = network.getGantries();
        List<HighwayNode> stations = network.getStations();

        assertTrue(nodes.size() >= 130 && nodes.size() <= 150,
                "节点数量应在 130-150 之间，实际 " + nodes.size());
        assertTrue(gantries.size() >= 79, "门架数量应 >= 79，实际 " + gantries.size());
        assertTrue(stations.size() >= 31, "收费站数量应 >= 31，实际 " + stations.size());

        for (HighwayNode node : nodes) {
            assertNotNull(node.getId(), "节点 ID 不能为空");
            assertTrue(node.getLon() >= 113.0 && node.getLon() <= 119.0,
                    "经度越界: " + node.getId() + " -> " + node.getLon());
            assertTrue(node.getLat() >= 24.0 && node.getLat() <= 30.0,
                    "纬度越界: " + node.getId() + " -> " + node.getLat());
            assertNotNull(node.getDeviceIp(), "deviceIp 不能为空");
            assertTrue(node.getDeviceIp().startsWith("36."),
                    "deviceIp 应以 36. 开头: " + node.getDeviceIp());
            assertTrue(node.getPileNo() != null && node.getPileNo().matches("K\\d+\\+\\d{3}"),
                    "pileNo 格式错误: " + node.getPileNo());
        }

        for (int i = 0; i < stations.size(); i++) {
            for (int j = i + 1; j < stations.size(); j++) {
                HighwayNetwork.Route route = network.route(
                        stations.get(i).getId(), stations.get(j).getId());
                assertNotNull(route, "收费站不可达: " + stations.get(i).getId()
                        + " -> " + stations.get(j).getId());
                assertTrue(route.getTotalKm() > 0, "路径里程应为正");
            }
        }
    }

    @Test
    public void generatedJourneysShouldRespectFlinkContract() {
        HighwayNetwork network = NetworkFactory.createDefault();
        TrafficEventGenerator generator = new TrafficEventGenerator(network, 7L, "legacy");
        long now = System.currentTimeMillis();
        long baseTime = now - 6L * 3600 * 1000;

        List<SimulatedJourney> journeys = generator.generate(30, baseTime);
        assertEquals(30, journeys.size());

        Set<String> plates = new HashSet<>();
        for (SimulatedJourney journey : journeys) {
            assertNotNull(journey.getPlate());
            assertTrue(journey.getPlate().matches("[赣湘][A-Z][A-Z0-9]{5}"),
                    "车牌格式错误: " + journey.getPlate());
            assertTrue(plates.add(journey.getPlate()), "车牌重复: " + journey.getPlate());

            List<SimulatedEvent> events = journey.getEvents();
            List<Double> cumulative = journey.getEventCumulativeKm();
            List<String> expectedCodes = journey.expectedCodes();

            assertFalse(events.isEmpty(), "事件不能为空");
            assertEquals(events.size(), journey.expectedPointCount());
            assertEquals(events.size(), cumulative.size(), "累计里程数量应与事件一致");
            assertEquals(events.size(), expectedCodes.size(), "expectedCodes 数量应与事件一致");
            assertTrue((events.size() - 2) % 2 == 0, "事件数应为 2 + 2 * 门架数");
            assertEquals(0.0, cumulative.get(0), 1e-9, "入口累计里程应为 0");
            assertEquals(journey.getTotalKm(), cumulative.get(cumulative.size() - 1), 1e-9,
                    "最后一个累计里程应等于总里程");

            long previous = Long.MIN_VALUE;
            for (int i = 0; i < events.size(); i++) {
                SimulatedEvent event = events.get(i);
                assertNotNull(event.getJson());
                assertFalse(event.getJson().isEmpty());
                assertTrue(event.getCaptureTime() > previous,
                        "事件时间未严格递增: " + event.getCaptureTime() + " <= " + previous);
                previous = event.getCaptureTime();
                assertTrue(event.getCaptureTime() <= baseTime,
                        "事件时间应不晚于 baseTime");
                assertTrue(event.getCaptureTime() < now, "事件时间应在当前时间之前");
                assertNotNull(expectedCodes.get(i));
            }

            for (int i = 1; i < cumulative.size(); i++) {
                assertTrue(cumulative.get(i) >= cumulative.get(i - 1),
                        "累计里程应单调不减");
            }

            assertEquals(TrafficEventGenerator.STATE_ENTER, events.get(0).getStateType());
            assertEquals(TrafficEventGenerator.STATE_EXIT,
                    events.get(events.size() - 1).getStateType());
            for (int i = 1; i < events.size() - 1; i += 2) {
                assertEquals(TrafficEventGenerator.STATE_FEE_RECORD, events.get(i).getStateType());
                assertEquals(TrafficEventGenerator.STATE_GANTRY_CAPTURE,
                        events.get(i + 1).getStateType());
            }
        }
    }
}
