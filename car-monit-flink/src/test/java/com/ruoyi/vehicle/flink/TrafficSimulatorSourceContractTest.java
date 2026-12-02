package com.ruoyi.vehicle.flink;

import org.junit.jupiter.api.Test;
import java.util.HashMap;
import java.util.Map;
import static org.junit.jupiter.api.Assertions.*;

class TrafficSimulatorSourceContractTest {
    @Test
    void everySimulatedSourceFamilyHasADeclaredPhysicalColumnContract() {
        String[] types = {
            "GantryCapture", "BorderWeighingCapture", "ProvCapture",
            "StationCapture", "FeeRecord", "FeeStationEnter",
            "FeeStationExit", "ServiceAreaCapture"
        };
        for (String type : types) {
            String[] required = TrafficSimulatorProducer.requiredSourceFields(type);
            assertTrue(required.length > 0, type);
            Map<String, Object> payload = new HashMap<String, Object>();
            for (String field : required) payload.put(field, "fixture");
            assertDoesNotThrow(() -> TrafficSimulatorProducer.validateSourcePayload(type, payload), type);
        }
    }

    @Test
    void rejectsMissingPhysicalSourceColumn() {
        Map<String, Object> payload = new HashMap<String, Object>();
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
