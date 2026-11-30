package com.ruoyi.base.flink;

import com.alibaba.fastjson2.JSON;
import com.alibaba.fastjson2.JSONArray;
import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.base.flink.config.TrailJobConfig;
import io.lettuce.core.RedisClient;
import io.lettuce.core.RedisURI;
import io.lettuce.core.api.StatefulRedisConnection;
import io.lettuce.core.api.sync.RedisCommands;
import org.apache.flink.core.execution.JobClient;
import org.apache.flink.streaming.api.environment.StreamExecutionEnvironment;
import org.apache.kafka.clients.admin.Admin;
import org.apache.kafka.clients.admin.AdminClientConfig;
import org.apache.kafka.clients.admin.NewTopic;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.common.errors.TopicExistsException;
import org.apache.kafka.common.serialization.StringSerializer;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;

import java.sql.Array;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.Statement;
import java.time.Instant;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Properties;
import java.util.Set;
import java.util.TimeZone;
import java.util.UUID;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.TimeUnit;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.fail;

@Timeout(180)
class VehicleTrailFlinkE2EIT {

    private static final String KAFKA = env("E2E_KAFKA", "127.0.0.1:9092");
    private static final String JDBC = env("E2E_JDBC", "jdbc:postgresql://127.0.0.1:5432/car_monit_test");
    private static final String DB_USER = env("E2E_DB_USER", "car_monit");
    private static final String DB_PASS = env("E2E_DB_PASS", "car_monit");
    private static final String REDIS = env("E2E_REDIS", "redis://127.0.0.1:6379/0");

    private static final ZoneId SHANGHAI = ZoneId.of("Asia/Shanghai");
    private static final DateTimeFormatter SQL_TIME = DateTimeFormatter
            .ofPattern("yyyy-MM-dd HH:mm:ss").withZone(SHANGHAI);
    private static final DateTimeFormatter INPUT_TIME = DateTimeFormatter
            .ofPattern("yyyy-MM-dd HH:mm:ss").withZone(SHANGHAI);

    @Test
    void aggregateFlowTablesIntoTrailFitting() throws Exception {
        String runId = String.valueOf(System.currentTimeMillis() % 100000);
        String plate = "赣A" + runId;
        String topic = "device-raw-data-e2e-" + runId;
        long base = (System.currentTimeMillis() / 1000L) * 1000L - 3 * 3_600_000L;

        prepareDatabase();
        seedRedis(plate);
        createTopic(topic);
        TrailJobConfig config = buildConfig(topic);
        StreamExecutionEnvironment env = StreamExecutionEnvironment.createLocalEnvironment(1);
        VehicleTrackFlinkJob.buildGraph(env, config);
        JobClient jobClient = env.executeAsync();
        try {
            Thread.sleep(3_000L);
            produceFlowEvents(topic, plate, base);
            Map<String, Object> row = waitForLatestRow(plate, 45_000L);
            String cid = String.valueOf(row.get("cid"));
            assertEquals(1, ((Number) row.get("trailtype")).intValue());
            assertEquals(plate, row.get("envehicleid"));
            assertEquals(plate, row.get("exvehicleid"));
            assertEquals("T001", row.get("entollstationid"));
            assertEquals("测试收费站", row.get("entollstationname"));
            assertEquals("T001", row.get("extollstationid"));
            assertEquals(2, ((Number) row.get("enaxlecount")).intValue());
            assertEquals(3500L, ((Number) row.get("enweight")).longValue());
            assertEquals(3600L, ((Number) row.get("exweight")).longValue());
            assertEquals(SQL_TIME.format(Instant.ofEpochMilli(base)), row.get("entime_text"));
            assertEquals(SQL_TIME.format(Instant.ofEpochMilli(base + 60 * 60_000L)), row.get("extime_text"));

            List<JSONObject> points = readTrailPoints(row);
            assertEquals(7, points.size());
            assertTrailPointStructure(points, plate);
            assertTrailPointOrder(points);
            assertLocationResolved(points);
            assertVersionChain(cid, 7);
            assertOutbox(cid);
            assertRedisLiveTrail(plate, cid);
        } finally {
            try {
                jobClient.cancel().get(15, TimeUnit.SECONDS);
            } catch (Exception e) {
                System.err.println("取消作业失败: " + e.getMessage());
            }
        }
    }

    private TrailJobConfig buildConfig(String topic) {
        TrailJobConfig config = new TrailJobConfig();
        config.setJobName("e2e-trail");
        config.setParallelism(1);
        config.setCheckpointIntervalMs(2_000L);
        config.setCheckpointTimeoutMs(30_000L);
        config.setCheckpointMinPauseMs(500L);
        config.setRocksdbEnabled(false);
        config.setKafkaBootstrapServers(KAFKA);
        config.setKafkaInputTopics(Collections.singletonList(topic));
        config.setKafkaGroupId("e2e-" + UUID.randomUUID());
        config.setKafkaStartFrom("earliest");
        config.setKafkaDictionaryTopic("");
        config.setRedisUri(REDIS);
        config.setGaussUrl(JDBC);
        config.setGaussUsername(DB_USER);
        config.setGaussPassword(DB_PASS);
        config.setGaussSchema("jl_data01");
        config.setGaussWriteLatest(true);
        config.setGaussWriteVersion(true);
        config.setGaussWriteOutbox(true);
        config.setGaussAutoCreate(true);
        config.setGaussBatchSize(1);
        config.setGaussFlushIntervalMs(200L);
        config.setDlqEnabled(false);
        config.setTrailVersionTopic("");
        config.setPendingRetryMs(1_000L);
        config.setIdleCloseMs(4_000L);
        config.setWatermarkOutOfOrdernessMs(500L);
        config.setWatermarkIdlenessMs(1_000L);
        config.validate();
        return config;
    }

    private void prepareDatabase() throws Exception {
        String[] ddl = {
                "CREATE SCHEMA IF NOT EXISTS jl_data01",
                "CREATE TABLE IF NOT EXISTS jl_data01.zdata_trail_fitting ("
                        + "cid text, enaxlecount int2, entime timestamp(6), entolllaneid text,"
                        + "entollstationid text, entollstationname text, envehicleclass int2,"
                        + "envehicleid text, envehicletype int2, enweight int4, extime timestamp(6),"
                        + "extolllaneid text, extollstationid text, extollstationname text,"
                        + "exvehicleclass int2, exvehicleid text, exvehicletype int2, exweight int4,"
                        + "trailpoints text[] NOT NULL, trailtype int4)",
                "CREATE TABLE IF NOT EXISTS jl_data01.zdata_trail_fitting_version ("
                        + "trajectory_id varchar(64) NOT NULL, version_uuid varchar(64) NOT NULL,"
                        + "version_no bigint NOT NULL, supersedes_version_uuid varchar(64),"
                        + "plate_key varchar(255) NOT NULL, trail_type smallint NOT NULL,"
                        + "point_count integer NOT NULL, enter_time timestamp(6), exit_time timestamp(6),"
                        + "trail_points text[] NOT NULL, version_reason varchar(32) NOT NULL,"
                        + "source_watermark timestamp(6), job_version varchar(64), dictionary_version bigint,"
                        + "created_at timestamp(6) NOT NULL DEFAULT now(),"
                        + "CONSTRAINT pk_zdata_trail_fitting_version PRIMARY KEY (trajectory_id, version_no))",
                "CREATE UNIQUE INDEX IF NOT EXISTS uk_zdata_trail_fitting_version_uuid "
                        + "ON jl_data01.zdata_trail_fitting_version (version_uuid)",
                "CREATE TABLE IF NOT EXISTS jl_data01.search_sync_outbox ("
                        + "id bigserial PRIMARY KEY, event_id varchar(64) NOT NULL,"
                        + "table_name varchar(64) NOT NULL, pk varchar(100) NOT NULL,"
                        + "op varchar(8) NOT NULL, event_time timestamp(6) NOT NULL, payload text,"
                        + "schema_version int NOT NULL DEFAULT 1, status varchar(16) NOT NULL DEFAULT 'PENDING',"
                        + "retry_count int NOT NULL DEFAULT 0, last_error varchar(500),"
                        + "created_at timestamp(6) NOT NULL DEFAULT now(), sent_at timestamp(6),"
                        + "CONSTRAINT uk_search_sync_outbox_event_id UNIQUE (event_id))",
                "CREATE TABLE IF NOT EXISTS jl_data01.flink_trail_sink_dlq ("
                        + "id bigserial PRIMARY KEY, version_uuid varchar(64), trajectory_id varchar(64),"
                        + "version_no bigint, payload text, error_message varchar(2000),"
                        + "created_at timestamp(6) NOT NULL DEFAULT now())",
                "TRUNCATE jl_data01.zdata_trail_fitting",
                "TRUNCATE jl_data01.zdata_trail_fitting_version",
                "TRUNCATE jl_data01.search_sync_outbox RESTART IDENTITY",
                "TRUNCATE jl_data01.flink_trail_sink_dlq RESTART IDENTITY"
        };
        try (Connection connection = connect(); Statement statement = connection.createStatement()) {
            for (String sql : ddl) {
                statement.execute(sql);
            }
        }
    }

    private void seedRedis(String plate) {
        RedisClient client = RedisClient.create(RedisURI.create(REDIS));
        StatefulRedisConnection<String, String> connection = client.connect();
        try {
            RedisCommands<String, String> commands = connection.sync();
            commands.set("dev_post", "["
                    + "{\"rawCode\":\"gantryip:36.1.1.1\",\"standardCode\":\"G001\",\"type\":\"gantry\","
                    + "\"name\":\"测试门架1\",\"roadcode\":\"G60\",\"sectioncode\":\"S001\","
                    + "\"orgcode\":\"O001\",\"pileNo\":\"K100+000\",\"longitude\":\"116.1\",\"latitude\":\"28.1\"},"
                    + "{\"rawCode\":\"gantry:G002\",\"standardCode\":\"G002\",\"type\":\"gantry\","
                    + "\"name\":\"测试门架2\",\"roadcode\":\"G60\",\"sectioncode\":\"S001\","
                    + "\"orgcode\":\"O001\",\"pileNo\":\"K130+000\",\"longitude\":\"116.2\",\"latitude\":\"28.2\"},"
                    + "{\"rawCode\":\"stationip:36.2.2.2\",\"standardCode\":\"T001\",\"type\":\"station\","
                    + "\"name\":\"测试收费站\",\"roadcode\":\"G60\",\"sectioncode\":\"S001\","
                    + "\"orgcode\":\"O001\",\"pileNo\":\"K160+000\",\"longitude\":\"116.3\",\"latitude\":\"28.3\"},"
                    + "{\"rawCode\":\"station:T001\",\"standardCode\":\"T001\",\"type\":\"station\","
                    + "\"name\":\"测试收费站\",\"roadcode\":\"G60\",\"sectioncode\":\"S001\","
                    + "\"orgcode\":\"O001\",\"pileNo\":\"K160+000\",\"longitude\":\"116.3\",\"latitude\":\"28.3\"}]");
            commands.set("gantry_ip",
                    "[{\"ip\":\"36.1.1.1\",\"gantryCode\":\"G001\",\"gantryName\":\"测试门架1\",\"orgCode\":\"O001\"}]");
            commands.set("station_ip",
                    "[{\"ip\":\"36.2.2.2\",\"tollCode\":\"T001\",\"tollName\":\"测试收费站\",\"orgCode\":\"O001\"}]");
            commands.del("trail:realtime:" + plate);
        } finally {
            connection.close();
            client.shutdown();
        }
    }

    private void createTopic(String topic) throws Exception {
        Properties props = new Properties();
        props.put(AdminClientConfig.BOOTSTRAP_SERVERS_CONFIG, KAFKA);
        try (Admin admin = Admin.create(props)) {
            try {
                admin.createTopics(Collections.singletonList(new NewTopic(topic, 1, (short) 1)))
                        .all().get(15, TimeUnit.SECONDS);
            } catch (ExecutionException e) {
                if (!(e.getCause() instanceof TopicExistsException)) {
                    throw e;
                }
            }
        }
    }

    private void produceFlowEvents(String topic, String plate, long base) throws Exception {
        Properties props = new Properties();
        props.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, KAFKA);
        props.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.ACKS_CONFIG, "all");
        try (KafkaProducer<String, String> producer = new KafkaProducer<>(props)) {
            send(producer, topic, plate, legacy("INSERT", gantryData(plate, base - 10 * 60_000L, "G0")));
            send(producer, topic, plate, legacy("INSERT", enterData(plate, base)));
            send(producer, topic, plate, legacy("INSERT", gantryData(plate, base + 10 * 60_000L, "G1")));
            send(producer, topic, plate, legacy("INSERT", feeData(plate, base + 20 * 60_000L, "F1")));
            send(producer, topic, plate, legacy("INSERT", exitData(plate, base + 60 * 60_000L, "X1")));
            send(producer, topic, plate, legacy("INSERT", gantryData(plate, base + 70 * 60_000L, "G3")));
            send(producer, topic, plate, legacy("INSERT", gantryData(plate, base + 30 * 60_000L, "G2")));
        }
    }

    private JSONObject enterData(String plate, long time) {
        JSONObject d = new JSONObject();
        d.put("bigId", "E-" + plate);
        d.put("entime", INPUT_TIME.format(Instant.ofEpochMilli(time)));
        d.put("vehicleid", plate);
        d.put("entollstationid", "T001");
        d.put("entollstationname", "测试收费站");
        d.put("enaxlecount", 2);
        d.put("enweight", 3500);
        d.put("vehicleclass", "1");
        d.put("vehicletype", "11");
        d.put("lon", "116.300000");
        d.put("lat", "28.300000");
        return d;
    }

    private JSONObject gantryData(String plate, long time, String id) {
        JSONObject d = new JSONObject();
        d.put("big_id", id + "-" + plate);
        d.put("platenumber", plate);
        d.put("snapshottime", INPUT_TIME.format(Instant.ofEpochMilli(time)));
        d.put("deviceip", "36.1.1.1");
        d.put("gantrycode", "G001");
        d.put("lon", "116.100000");
        d.put("lat", "28.100000");
        return d;
    }

    private JSONObject feeData(String plate, long time, String id) {
        JSONObject d = new JSONObject();
        d.put("big_id", id + "-" + plate);
        d.put("vehicleplate", plate);
        d.put("transtime", INPUT_TIME.format(Instant.ofEpochMilli(time)));
        d.put("gantryid", "G002");
        d.put("fee", 12.5);
        d.put("lon", "116.200000");
        d.put("lat", "28.200000");
        return d;
    }

    private JSONObject exitData(String plate, long time, String id) {
        JSONObject d = new JSONObject();
        d.put("bigId", id + "-" + plate);
        d.put("extime", INPUT_TIME.format(Instant.ofEpochMilli(time)));
        d.put("exvehicleid", plate);
        d.put("extollstationid", "T001");
        d.put("extollstationname", "测试收费站");
        d.put("exweight", 3600);
        d.put("exvehicleclass", 1);
        d.put("exvehicletype", 11);
        d.put("enaxlecount", 2);
        d.put("enweight", 3500);
        d.put("entollstationid", "T001");
        d.put("lon", "116.300000");
        d.put("lat", "28.300000");
        return d;
    }

    private String legacy(String operation, JSONObject data) {
        JSONObject root = new JSONObject();
        root.put("operationType", operation);
        root.put("data", data);
        return JSON.toJSONString(root);
    }

    private void send(KafkaProducer<String, String> producer, String topic, String key, String value)
            throws Exception {
        producer.send(new ProducerRecord<>(topic, key, value)).get(10, TimeUnit.SECONDS);
    }

    private Map<String, Object> waitForLatestRow(String plate, long timeoutMs) throws Exception {
        long deadline = System.currentTimeMillis() + timeoutMs;
        Exception last = null;
        while (System.currentTimeMillis() < deadline) {
            try (Connection connection = connect();
                 PreparedStatement ps = connection.prepareStatement(
                         "SELECT cid, trailtype, trailpoints, envehicleid, exvehicleid,"
                                 + " enaxlecount, enweight, exweight, entollstationid, entollstationname,"
                                 + " extollstationid, extollstationname,"
                                 + " to_char(entime,'YYYY-MM-DD HH24:MI:SS') AS entime_text,"
                                 + " to_char(extime,'YYYY-MM-DD HH24:MI:SS') AS extime_text"
                                 + " FROM jl_data01.zdata_trail_fitting WHERE envehicleid = ?"
                                 + " ORDER BY extime DESC LIMIT 1")) {
                ps.setString(1, plate);
                try (ResultSet rs = ps.executeQuery()) {
                    if (rs.next()) {
                        Map<String, Object> row = new java.util.HashMap<>();
                        for (String column : new String[]{"cid", "trailtype", "envehicleid", "exvehicleid",
                                "enaxlecount", "enweight", "exweight", "entollstationid",
                                "entollstationname", "extollstationid", "extollstationname",
                                "entime_text", "extime_text"}) {
                            row.put(column, rs.getObject(column));
                        }
                        row.put("trailpoints", rs.getArray("trailpoints"));
                        return row;
                    }
                }
            } catch (Exception e) {
                last = e;
            }
            Thread.sleep(500L);
        }
        fail("45 秒内未查到轨迹，plate=" + plate + (last == null ? "" : "，异常: " + last));
        return null;
    }

    private List<JSONObject> readTrailPoints(Map<String, Object> row) throws Exception {
        Array array = (Array) row.get("trailpoints");
        assertNotNull(array);
        String[] values = (String[]) array.getArray();
        List<JSONObject> points = new ArrayList<>();
        for (String value : values) {
            points.add(JSON.parseObject(value));
        }
        return points;
    }

    private void assertTrailPointStructure(List<JSONObject> points, String plate) {
        Set<String> states = new HashSet<>();
        for (JSONObject point : points) {
            String stateType = point.getString("stateType");
            assertTrue(stateType.startsWith("ZdTrails:"));
            states.add(stateType);
            assertEquals(plate, point.getString("platenumber"));
            assertFalse(point.getString("pointUuid").isEmpty());
            assertFalse(point.getString("locationCode").isEmpty());
            assertNotNull(point.getString("locationId"));
            assertTrue(point.getString("captureTime").matches(
                    "\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}\\.\\d{3}\\+08:00"));
        }
        assertTrue(states.contains("ZdTrails:FeeStationEnter"));
        assertTrue(states.contains("ZdTrails:GantryCapture"));
        assertTrue(states.contains("ZdTrails:FeeRecord"));
        assertTrue(states.contains("ZdTrails:FeeStationExit"));
        assertEquals(4, points.stream()
                .filter(p -> "ZdTrails:GantryCapture".equals(p.getString("stateType"))).count());
    }

    private void assertTrailPointOrder(List<JSONObject> points) {
        long previous = Long.MIN_VALUE;
        for (JSONObject point : points) {
            long time = java.time.OffsetDateTime.parse(point.getString("captureTime"))
                    .toInstant().toEpochMilli();
            assertTrue(time >= previous);
            previous = time;
        }
    }

    private void assertLocationResolved(List<JSONObject> points) {
        for (JSONObject point : points) {
            String stateType = point.getString("stateType");
            if ("ZdTrails:GantryCapture".equals(stateType)) {
                assertEquals("G001", point.getString("locationId"));
                assertEquals("gantryip:36.1.1.1", point.getString("locationCode"));
            } else if ("ZdTrails:FeeRecord".equals(stateType)) {
                assertEquals("G002", point.getString("locationId"));
                assertEquals("gantry:G002", point.getString("locationCode"));
            } else {
                assertEquals("T001", point.getString("locationId"));
            }
            assertEquals("S001", point.getString("sectionCode"));
            assertEquals("O001", point.getString("orgCode"));
        }
    }

    private void assertVersionChain(String cid, int expectedPointCount) throws Exception {
        try (Connection connection = connect();
             PreparedStatement ps = connection.prepareStatement(
                     "SELECT version_no, version_uuid, version_reason, point_count"
                             + " FROM jl_data01.zdata_trail_fitting_version"
                             + " WHERE trajectory_id = ? ORDER BY version_no")) {
            ps.setString(1, cid);
            try (ResultSet rs = ps.executeQuery()) {
                int expectedNo = 1;
                int lastPointCount = 0;
                Set<String> reasons = new HashSet<>();
                String lastReason = null;
                while (rs.next()) {
                    assertEquals(expectedNo++, rs.getInt("version_no"));
                    assertNotNull(rs.getString("version_uuid"));
                    reasons.add(rs.getString("version_reason"));
                    lastPointCount = rs.getInt("point_count");
                    lastReason = rs.getString("version_reason");
                }
                assertEquals(8, expectedNo - 1);
                assertTrue(reasons.contains("INITIAL"));
                assertTrue(reasons.contains("APPEND"));
                assertTrue(reasons.contains("FLUSH"));
                assertEquals("IDLE_CLOSE", lastReason);
                assertEquals(expectedPointCount, lastPointCount);
            }
        }
    }

    private void assertOutbox(String cid) throws Exception {
        try (Connection connection = connect();
             PreparedStatement ps = connection.prepareStatement(
                     "SELECT count(*) c, min(event_id) e, min(table_name) t, min(pk) p,"
                             + " min(op) o, min(payload) pl FROM jl_data01.search_sync_outbox")) {
            try (ResultSet rs = ps.executeQuery()) {
                assertTrue(rs.next());
                assertEquals(1, rs.getInt("c"));
                assertTrue(rs.getString("e").startsWith("trail:"));
                assertEquals("jl_data01.zdata_trail_fitting", rs.getString("t"));
                assertEquals(cid, rs.getString("p"));
                assertEquals("I", rs.getString("o"));
                assertNull(rs.getString("pl"));
            }
        }
    }

    private void assertRedisLiveTrail(String plate, String cid) throws Exception {
        RedisClient client = RedisClient.create(RedisURI.create(REDIS));
        StatefulRedisConnection<String, String> connection = client.connect();
        try {
            RedisCommands<String, String> commands = connection.sync();
            String key = "trail:realtime:" + plate;
            String json = null;
            long deadline = System.currentTimeMillis() + 15_000L;
            while (System.currentTimeMillis() < deadline) {
                json = commands.get(key);
                if (json != null && JSON.parseObject(json).getIntValue("versionNo") >= 8) {
                    break;
                }
                Thread.sleep(200L);
            }
            assertNotNull(json);
            JSONObject root = JSON.parseObject(json);
            assertEquals("com.ruoyi.base.domain.TrailInfo", root.getString("@type"));
            assertEquals(cid, root.getString("trajectoryId"));
            assertTrue(root.getIntValue("versionNo") >= 8);
            JSONObject tracks = root.getJSONObject("tracks");
            assertEquals(7, tracks.getIntValue("pointCount"));
            JSONArray trailList = root.getJSONArray("trailList");
            assertEquals(7, trailList.size());
            for (int i = 0; i < trailList.size(); i++) {
                assertEquals("com.ruoyi.base.domain.TrailBo",
                        trailList.getJSONObject(i).getString("@type"));
            }
            Long ttl = commands.ttl(key);
            assertTrue(ttl != null && ttl > 0 && ttl <= 604_800L);
        } finally {
            connection.close();
            client.shutdown();
        }
    }

    private Connection connect() throws Exception {
        TimeZone.setDefault(TimeZone.getTimeZone("Asia/Shanghai"));
        return DriverManager.getConnection(JDBC, DB_USER, DB_PASS);
    }

    private static String env(String name, String defaultValue) {
        String value = System.getenv(name);
        return value == null || value.trim().isEmpty() ? defaultValue : value.trim();
    }
}
