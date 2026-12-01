package com.ruoyi.base.flink;

import com.alibaba.fastjson2.JSON;
import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.base.flink.config.TrailJobConfig;
import com.ruoyi.simulator.generator.SimulatedEvent;
import com.ruoyi.simulator.generator.SimulatedJourney;
import com.ruoyi.simulator.generator.TrafficEventGenerator;
import com.ruoyi.simulator.network.HighwayNetwork;
import com.ruoyi.simulator.network.NetworkFactory;
import com.ruoyi.simulator.producer.RedisDictionaryBootstrapper;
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

import java.io.File;
import java.io.FileWriter;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.Statement;
import java.sql.Timestamp;
import java.time.OffsetDateTime;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Properties;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.TimeUnit;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** 模拟器全链路 E2E：真实路网流水 -> Flink 聚合 -> latest/version/outbox/Redis/地图。 */
@Timeout(300)
class VehicleTrailSimulatorE2EIT {

    private static final String KAFKA = env("E2E_KAFKA", "127.0.0.1:9092");
    private static final String JDBC = env("E2E_JDBC", "jdbc:postgresql://127.0.0.1:5432/car_monit_test");
    private static final String DB_USER = env("E2E_DB_USER", "car_monit");
    private static final String DB_PASS = env("E2E_DB_PASS", "car_monit");
    private static final String REDIS = env("E2E_REDIS", "redis://127.0.0.1:6379/0");

    @Test
    void realisticSimulatorEndToEnd() throws Exception {
        String runId = String.valueOf(System.currentTimeMillis() % 100000);
        String topic = "device-raw-data-sim-" + runId;
        long baseTime = System.currentTimeMillis() - 6 * 3_600_000L;

        prepareDatabase();
        HighwayNetwork network = NetworkFactory.createDefault();
        new RedisDictionaryBootstrapper(REDIS).bootstrap(network);
        TrafficEventGenerator generator = new TrafficEventGenerator(network, 20261130L, "legacy");
        List<SimulatedJourney> journeys = generator.generate(20, baseTime);

        int totalEvents = 0;
        Set<String> plates = new HashSet<>();
        for (SimulatedJourney journey : journeys) {
            totalEvents += journey.getEvents().size();
            plates.add(journey.getPlate());
        }
        int expectedVersions = totalEvents + journeys.size();
        System.out.println("模拟行程: journeys=" + journeys.size() + ", events=" + totalEvents
                + ", versions≈" + expectedVersions);

        createTopic(topic);
        TrailJobConfig config = buildConfig(topic);
        StreamExecutionEnvironment env = StreamExecutionEnvironment.createLocalEnvironment(2);
        VehicleTrackFlinkJob.buildGraph(env, config);
        JobClient jobClient = env.executeAsync();
        try {
            Thread.sleep(3_000L);
            produce(topic, journeys);

            waitForCount("SELECT count(*) FROM jl_data01.zdata_trail_fitting", journeys.size(), 120_000L);
            waitForCount("SELECT count(*) FROM jl_data01.search_sync_outbox", journeys.size(), 60_000L);
            waitForCount("SELECT count(*) FROM jl_data01.zdata_trail_fitting_version", expectedVersions, 60_000L);

            assertCount("SELECT count(*) FROM jl_data01.zdata_trail_fitting", journeys.size());
            assertCount("SELECT count(*) FROM jl_data01.search_sync_outbox", journeys.size());
            assertCount("SELECT count(DISTINCT cid) FROM jl_data01.zdata_trail_fitting", journeys.size());
            assertCount("SELECT count(*) FROM jl_data01.zdata_trail_fitting_version", expectedVersions);
            assertCount("SELECT count(*) FROM jl_data01.flink_trail_sink_dlq", 0);

            SimulatedJourney longest = journeys.get(0);
            File mapFile = null;
            for (SimulatedJourney journey : journeys) {
                MapRow row = queryLatest(journey.getPlate());
                assertNotNull(row, "缺少 latest 轨迹: " + journey.getPlate());
                assertEquals(1, row.trailType, "轨迹不完整: " + journey.getPlate());
                assertEquals(journey.expectedPointCount(), row.points.size(),
                        "点数不符: " + journey.getPlate());
                assertEquals(formatTime(journey.getStartTime()), row.enterTime,
                        "entime 应取入口事件时间: " + journey.getPlate());
                assertEquals(formatTime(journey.getEndTime()), row.exitTime,
                        "extime 应取出口事件时间: " + journey.getPlate());
                validatePoints(journey, row.points);
                if (journey.expectedPointCount() > longest.expectedPointCount()) {
                    longest = journey;
                }
            }
            MapRow mapRow = queryLatest(longest.getPlate());
            mapFile = writeMapHtml(longest, mapRow);
            assertNotNull(mapFile);
            assertTrue(mapFile.length() > 1024, "地图 HTML 过小");
            String html = new String(Files.readAllBytes(mapFile.toPath()), StandardCharsets.UTF_8);
            assertTrue(html.contains("L.polyline"), "地图缺少轨迹折线");
            assertTrue(html.contains("L.marker"), "地图缺少轨迹点标记");
            assertTrue(html.contains(longest.getPlate()));
            System.out.println("地图已生成: " + mapFile.getAbsolutePath()
                    + ", plate=" + longest.getPlate() + ", points=" + longest.expectedPointCount());
        } finally {
            try {
                jobClient.cancel().get(20, TimeUnit.SECONDS);
            } catch (Exception e) {
                System.err.println("取消作业失败: " + e.getMessage());
            }
        }
    }

    private void validatePoints(SimulatedJourney journey, List<JSONObject> points) {
        List<String> expectedCodes = journey.expectedCodes();
        List<Double> expectedKm = journey.getEventCumulativeKm();
        assertEquals(expectedCodes.size(), points.size());
        assertEquals(expectedKm.size(), points.size());
        long previousTime = Long.MIN_VALUE;
        for (int i = 0; i < points.size(); i++) {
            JSONObject point = points.get(i);
            String stateType = point.getString("stateType");
            assertEquals(expectedCodes.get(i), point.getString("locationId"),
                    "轨迹路线顺序不符: " + journey.getPlate());
            long time = OffsetDateTime.parse(point.getString("captureTime")).toInstant().toEpochMilli();
            assertTrue(time >= previousTime, "轨迹点未按时间排序: " + journey.getPlate());
            previousTime = time;
            double lon = Double.parseDouble(point.getString("lon"));
            double lat = Double.parseDouble(point.getString("lat"));
            assertTrue(lon > 113 && lon < 119, "经度异常: " + lon);
            assertTrue(lat > 24 && lat < 30, "纬度异常: " + lat);
            if (i > 0) {
                double km = expectedKm.get(i) - expectedKm.get(i - 1);
                long delta = time - timeAt(points.get(i - 1));
                if (delta > 0 && km > 0.01) {
                    double speed = km / (delta / 3_600_000.0);
                    assertTrue(speed >= 5 && speed <= 200,
                            "速度不合理: " + speed + " km/h, plate=" + journey.getPlate() + ", point=" + i);
                }
            }
            if (i == 0) {
                assertEquals("ZdTrails:FeeStationEnter", stateType);
            } else if (i == points.size() - 1) {
                assertEquals("ZdTrails:FeeStationExit", stateType);
            } else {
                assertTrue(stateType.equals("ZdTrails:FeeRecord")
                        || stateType.equals("ZdTrails:GantryCapture"), stateType);
            }
        }
        double routeKm = expectedKm.get(expectedKm.size() - 1);
        assertEquals(journey.getTotalKm(), routeKm, 1.0, "轨迹总里程与路网不一致");
    }

    private long timeAt(JSONObject point) {
        return OffsetDateTime.parse(point.getString("captureTime")).toInstant().toEpochMilli();
    }

    private TrailJobConfig buildConfig(String topic) {
        TrailJobConfig config = new TrailJobConfig();
        config.setJobName("simulator-e2e");
        config.setParallelism(2);
        config.setCheckpointIntervalMs(2_000L);
        config.setCheckpointTimeoutMs(30_000L);
        config.setKafkaBootstrapServers(KAFKA);
        config.setKafkaInputTopics(Collections.singletonList(topic));
        config.setKafkaGroupId("sim-e2e-" + UUID.randomUUID());
        config.setKafkaStartFrom("earliest");
        config.setRedisUri(REDIS);
        config.setGaussUrl(JDBC);
        config.setGaussUsername(DB_USER);
        config.setGaussPassword(DB_PASS);
        config.setGaussAutoCreate(true);
        config.setTrailVersionTopic("");
        config.setDlqEnabled(true);
        config.setPendingRetryMs(1_000L);
        config.setIdleCloseMs(15_000L);
        config.setWatermarkOutOfOrdernessMs(5_000L);
        config.setWatermarkIdlenessMs(1_000L);
        config.validate();
        return config;
    }

    private void produce(String topic, List<SimulatedJourney> journeys) {
        Properties props = new Properties();
        props.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, KAFKA);
        props.put(ProducerConfig.ACKS_CONFIG, "all");
        props.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        KafkaProducer<String, String> producer = new KafkaProducer<>(props);
        try {
            boolean probed = false;
            for (SimulatedJourney journey : journeys) {
                for (SimulatedEvent event : journey.getEvents()) {
                    producer.send(new ProducerRecord<>(topic, journey.getPlate(), event.getJson()));
                    if (!probed) {
                        // 重复注入首条事件，验证按车牌 + pointUuid 去重
                        producer.send(new ProducerRecord<>(topic, journey.getPlate(), event.getJson()));
                        probed = true;
                    }
                }
            }
            producer.flush();
        } finally {
            producer.close();
        }
    }

    private MapRow queryLatest(String plate) throws Exception {
        try (Connection connection = DriverManager.getConnection(JDBC, DB_USER, DB_PASS);
             PreparedStatement statement = connection.prepareStatement(
                     "SELECT cid, envehicleid, entime, extime, trailtype, trailpoints"
                             + " FROM jl_data01.zdata_trail_fitting WHERE envehicleid=?"
                             + " ORDER BY extime DESC LIMIT 1")) {
            statement.setString(1, plate);
            try (ResultSet rs = statement.executeQuery()) {
                if (!rs.next()) {
                    return null;
                }
                List<JSONObject> points = new ArrayList<>();
                String[] array = (String[]) rs.getArray(6).getArray();
                for (String point : array) {
                    points.add(JSON.parseObject(point));
                }
                MapRow row = new MapRow();
                row.cid = rs.getString(1);
                row.plate = rs.getString(2);
                row.enterTime = formatTime(rs.getTimestamp(3).getTime());
                row.exitTime = formatTime(rs.getTimestamp(4).getTime());
                row.trailType = rs.getInt(5);
                row.points = points;
                return row;
            }
        }
    }

    private File writeMapHtml(SimulatedJourney journey, MapRow row) throws Exception {
        File dir = new File("target/simulator-e2e");
        if (!dir.exists() && !dir.mkdirs()) {
            throw new IllegalStateException("无法创建地图目录");
        }
        File file = new File(dir, "trail-" + journey.getPlate() + ".html");
        StringBuilder points = new StringBuilder();
        for (int i = 0; i < row.points.size(); i++) {
            JSONObject point = row.points.get(i);
            if (i > 0) {
                points.append(",");
            }
            points.append("[").append(point.getString("lat")).append(",")
                    .append(point.getString("lon")).append("]");
        }
        try (java.io.Writer writer = new java.io.OutputStreamWriter(
                new java.io.FileOutputStream(file), StandardCharsets.UTF_8)) {
            writer.write("<!DOCTYPE html><html><head><meta charset='utf-8'/>"
                    + "<title>" + journey.getPlate() + " 轨迹</title>"
                    + "<link rel='stylesheet' href='https://unpkg.com/leaflet@1.9.4/dist/leaflet.css'/>"
                    + "<style>html,body,#map{height:100%;margin:0}</style></head><body>"
                    + "<h2>车辆轨迹 " + journey.getPlate() + " · " + row.points.size() + " 点</h2><div id='map'></div>"
                    + "<script src='https://unpkg.com/leaflet@1.9.4/dist/leaflet.js'></script><script>"
                    + "var pts=[" + points + "];var map=L.map('map');"
                    + "L.tileLayer('https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png').addTo(map);"
                    + "var line=L.polyline(pts,{color:'#e74c3c',weight:5}).addTo(map);"
                    + "for(var i=0;i<pts.length;i++){L.marker(pts[i]).addTo(map).bindPopup('#'+(i+1));}"
                    + "map.fitBounds(line.getBounds());</script></body></html>");
        }
        return file;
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
                "CREATE TABLE IF NOT EXISTS jl_data01.search_sync_outbox ("
                        + "id bigserial PRIMARY KEY, event_id varchar(64) NOT NULL,"
                        + "table_name varchar(64) NOT NULL, pk varchar(100) NOT NULL, op varchar(8) NOT NULL,"
                        + "event_time timestamp(6) NOT NULL, payload text,"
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
        try (Connection connection = DriverManager.getConnection(JDBC, DB_USER, DB_PASS);
             Statement statement = connection.createStatement()) {
            for (String sql : ddl) {
                statement.execute(sql);
            }
        }
    }

    private void createTopic(String topic) throws Exception {
        Properties props = new Properties();
        props.put(AdminClientConfig.BOOTSTRAP_SERVERS_CONFIG, KAFKA);
        try (Admin admin = Admin.create(props)) {
            try {
                admin.createTopics(Collections.singletonList(new NewTopic(topic, 4, (short) 1)))
                        .all().get(15, TimeUnit.SECONDS);
            } catch (ExecutionException e) {
                if (!(e.getCause() instanceof TopicExistsException)) {
                    throw e;
                }
            }
        }
    }

    private void waitForCount(String sql, long expected, long timeoutMs) throws Exception {
        long deadline = System.currentTimeMillis() + timeoutMs;
        long actual = -1;
        while (System.currentTimeMillis() < deadline) {
            actual = queryCount(sql);
            if (actual == expected) {
                return;
            }
            Thread.sleep(500L);
        }
        assertEquals(expected, actual, "等待计数超时: " + sql);
    }

    private void assertCount(String sql, long expected) throws Exception {
        assertEquals(expected, queryCount(sql), sql);
    }

    private long queryCount(String sql) throws Exception {
        try (Connection connection = DriverManager.getConnection(JDBC, DB_USER, DB_PASS);
             Statement statement = connection.createStatement();
             ResultSet rs = statement.executeQuery(sql)) {
            rs.next();
            return rs.getLong(1);
        }
    }

    private static String env(String name, String defaultValue) {
        String value = System.getenv(name);
        return value == null || value.trim().isEmpty() ? defaultValue : value.trim();
    }

    private static final java.time.format.DateTimeFormatter SQL_TIME =
            java.time.format.DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss")
                    .withZone(java.time.ZoneId.of("Asia/Shanghai"));

    private static String formatTime(long epochMillis) {
        return SQL_TIME.format(java.time.Instant.ofEpochMilli(epochMillis));
    }

    private static final class MapRow {
        private String cid;
        private String plate;
        private String enterTime;
        private String exitTime;
        private int trailType;
        private List<JSONObject> points;
    }
}
