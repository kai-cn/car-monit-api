package com.ruoyi.simulator;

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

class SimulatorEngineTest {

    @Test
    void networkIsConnectedAndRealistic() {
        HighwayNetwork network = NetworkFactory.createDefault();
        assertTrue(network.allNodes().size() > 80);
        assertTrue(network.gantries().size() > 40);
        assertTrue(network.stations().size() > 20);
        List<HighwayNode> stations = network.stations();
        for (int i = 0; i + 1 < Math.min(10, stations.size()); i++) {
            HighwayNetwork.Route route = network.shortestPath(
                    stations.get(i).getId(), stations.get(i + 1).getId());
            assertNotNull(route, "路网应连通: " + stations.get(i).getCode());
            assertTrue(route.getTotalKm() > 0);
            assertFalse(route.gantries().isEmpty());
        }
    }

    @Test
    void generatedJourneysFollowRouteAndPastTime() {
        HighwayNetwork network = NetworkFactory.createDefault();
        TrafficEventGenerator generator = new TrafficEventGenerator(network, 20261130L, "legacy");
        long baseTime = System.currentTimeMillis() - 6 * 3_600_000L;
        List<SimulatedJourney> journeys = generator.generate(30, baseTime);
        assertEquals(30, journeys.size());
        Set<String> plates = new HashSet<>();
        for (SimulatedJourney journey : journeys) {
            assertTrue(plates.add(journey.getPlate()), "车牌重复: " + journey.getPlate());
            assertTrue(journey.getTotalKm() >= 60 && journey.getTotalKm() <= 320);
            assertTrue(journey.getGantries().size() >= 2 && journey.getGantries().size() <= 12);
            assertEquals(journey.expectedPointCount(), journey.getEvents().size());
            assertEquals(journey.getEvents().size(), journey.getEventCumulativeKm().size());
            long previous = Long.MIN_VALUE;
            for (com.ruoyi.simulator.generator.SimulatedEvent event : journey.getEvents()) {
                assertTrue(event.getCaptureTime() > previous, "事件时间应递增");
                previous = event.getCaptureTime();
                assertTrue(event.getCaptureTime() < System.currentTimeMillis(), "事件时间应在过去");
            }
            double lastKm = journey.getEventCumulativeKm()
                    .get(journey.getEventCumulativeKm().size() - 1);
            assertEquals(journey.getTotalKm(), lastKm, 0.001);
            assertEquals(journey.getEntryStation().getCode(),
                    journey.getEvents().get(0).getNodeCode());
            assertEquals(journey.getExitStation().getCode(),
                    journey.getEvents().get(journey.getEvents().size() - 1).getNodeCode());
        }
    }
}
