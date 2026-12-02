package com.ruoyi.vehicle.flink;

import org.junit.jupiter.api.Test;
import java.time.Instant;
import java.util.Map;
import java.util.Random;
import static org.junit.jupiter.api.Assertions.*;

class TrafficSimulatorSourceContractTest {
    @Test
    void actualBuiltPayloadsContainEveryRequiredPhysicalSourceColumn() throws Exception {
        String[] types = {
            "GantryCapture", "BorderWeighingCapture", "ProvCapture",
            "StationCapture", "FeeRecord", "FeeStationEnter",
            "FeeStationExit", "ServiceAreaCapture"
        };
        for (String type : types) {
            Map<String, Object> payload = TrafficSimulatorProducer.buildPayload(
                "赣K00001", "sim-contract-run-0-1", type,
                Instant.parse("2026-12-02T02:00:00Z"), 2, new Random(20261202L));
            for (String field : TrafficSimulatorProducer.requiredSourceFields(type)) {
                assertNotNull(payload.get(field), type + " missing " + field);
            }
        }
    }

    @Test
    void rejectsMissingPhysicalSourceColumn() {
        java.util.Map<String, Object> payload = new java.util.HashMap<String, Object>();
        payload.put("datauuid", "fixture");
        assertThrows(IllegalStateException.class,
            () -> TrafficSimulatorProducer.validateSourcePayload("BorderWeighingCapture", payload));
    }

    @Test
    void rejectsUnknownSimulatorSourceFamily() {
        assertThrows(IllegalArgumentException.class,
            () -> TrafficSimulatorProducer.requiredSourceFields("UnregisteredSource"));
    }
}
