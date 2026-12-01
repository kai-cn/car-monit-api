package com.ruoyi.vehicle.flink;

import java.io.Serializable;
import java.util.HashMap;
import java.util.Map;

/** Canonical IoTDA/Kafka event. Keep rawPayload for lossless replay. */
public class TrafficEvent implements Serializable {
    private static final long serialVersionUID = 1L;
    public String schemaVersion = "1";
    public String eventId;
    public String pointUuid;
    public String stateType;
    public String sourceSystem;
    public String sourceTable;
    public String sourceKey;
    public String deviceId;
    public String plateRaw;
    public String plateKey;
    public String locationCode;
    public String locationId;
    public String eventTime;
    public String ingestTime;
    public Boolean direction;
    public Map<String,Object> payload = new HashMap<String,Object>();
    public String rawPayload;
    public long eventTimeMillis;
    public String qualityFlags = "";

    public TrafficEvent() {}
    public String getPlateKey() { return plateKey; }
    public long getEventTimeMillis() { return eventTimeMillis; }
}