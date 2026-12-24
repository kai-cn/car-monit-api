package com.ruoyi.flink.job.function;

import org.junit.jupiter.api.Test;

import java.util.HashMap;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;

class TrailAggregateVehicleIdTest {

    @Test
    void fallsBackToPlateKeyWhenFeeRecordPayloadHasNoEnvehicleid() {
        Map<String, Object> feeRecord = new HashMap<>();
        feeRecord.put("vehicleplate", "赣A12345_0");
        feeRecord.put("entollstationhex", "G0045360040006");
        assertThat(TrailAggregateFunction.plateFromPayload(feeRecord, "赣A12345", "envehicleid", "vehicleid"))
                .isEqualTo("赣A12345");
    }

    @Test
    void readsVehicleidAndExvehicleidBeforeFallback() {
        Map<String, Object> enter = new HashMap<>();
        enter.put("vehicleid", "赣B88888");
        assertThat(TrailAggregateFunction.plateFromPayload(enter, "赣A00000", "envehicleid", "vehicleid"))
                .isEqualTo("赣B88888");

        Map<String, Object> exit = new HashMap<>();
        exit.put("exvehicleid", "赣C66666");
        assertThat(TrailAggregateFunction.plateFromPayload(exit, "赣A00000", "exvehicleid", "envehicleid"))
                .isEqualTo("赣C66666");
    }

    @Test
    void ignoresBlankAndLiteralNullStrings() {
        Map<String, Object> p = new HashMap<>();
        p.put("envehicleid", "  ");
        p.put("vehicleid", "null");
        assertThat(TrailAggregateFunction.plateFromPayload(p, "赣D99999", "envehicleid", "vehicleid"))
                .isEqualTo("赣D99999");
    }
}
