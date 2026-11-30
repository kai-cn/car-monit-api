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
import java.io.FileOutputStream;
import java.io.OutputStreamWriter;
import java.io.Writer;
import java.nio.charset.StandardCharsets;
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
import java.util.Properties;
import java.util.Set;
import java.util.TimeZone;
import java.util.UUID;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.fail;

/**
 * 真实算法数据全链路测试：
 *
 * <p>仿真路网 → 轨迹算法 → Kafka → Flink 聚合 → Redis/GaussDB/Outbox → 地图 HTML。</p>
 *
 * <p>需要本地 Kafka/Redis/PostgreSQL。运行：</p>
 * <pre>
 * mvn -pl pro-business-api -am test -DskipTests=false -DfailIfNoTests=false \
 *     -Dtest=VehicleTrailSimulatorE2EIT
 * </pre>
 */
@Timeout(300)
class VehicleTrailSimulatorE2EIT {

    private static final String KAFKA = env("E2E_KAFKA", "127.0.0.1:9092");
    private static final String JDBC = env("E2E_JDBC", "jdbc:postgresql://127.0.0.1:5432/car_monit_test");
    private static final String DB_USER = env("E2E_DB_USER", "car_monit");
    private static final String DB_PASS = env("E2E_DB_PASS", "car_monit");
    private static final String REDIS = env("E2E_REDIS", "redis://127.0.0.1:6379/0");

    private static final ZoneId SHANGHAI = ZoneId.of("Asia/Shanghai");
    private static final DateTimeFormatter SQL_TIME = DateTimeFormatter
            .ofPattern("yyyy-MM-dd HH:mm:ss").withZone(SHANGHAI);

    @Test
    void realisticSimulatorEndToEnd() throws Exception {
        String runId = String.valueOf(System.currentTimeMillis() % 100000);
        String topic = "device-raw-data-sim-" + runId;
        long baseTime = System.currentTimeMillis() - 6 * 3_600_000L;

        prepareDatabase();
        HighwayNetwork network = NetworkFactory.createDefault();
        new RedisDictionaryBootstrapper(REDIS).bootstrap(network);
        TrafficEventGenerator generator = new TrafficEventGenerator(network, 20261130L + runId.hashCode(), "legacy");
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

            waitForCount("SELECT count(*) FROM jl_data01.zdata_trail_fitting", journeys.size(), 60_000L);
            waitForCount("SELECT count(*) FROM jl_data01.search_sync_outbox", journeys.size(), 30_000L);

            assertCount("SELECT count(*) FROM jl_data01.zdata_trail_fitting", journeys.size());
            assertCount("SELECT count(*) FROM jl_data01.search_sync_outbox", journeys.size());
            assertCount("SELECT count(*) FROM jl_data01.flink_trail_sink_dlq", 0);
            assertCount("SELECT count(DISTINCT cid) FROM jl_data01.zdata_trail_fitting", journeys.size());
            assertCount("SELECT count(*) FROM jl_data01.zdata_trail_fitting_version", expectedVersions);

            File mapFile = null;
            for (SimulatedJourney journey : journeys) {
                MapRow row = queryLatest(journey.getPlate());
                assertNotNull(row, "缺少 latest 轨迹: " + journey.getPlate());
                assertEquals(1, row.trailType, "轨迹不完整: " + journey.getPlate());
                assertEquals(journey.expectedPointCount(), row.points.size(),
                        "点数不符: " + journey.getPlate());
                assertEquals(SQL_TIME.format(Instant.ofEpochMilli(journey.getStartTime())), row.enterTime,
                        "entime 应取入口事件时间: " + journey.getPlate());
                assertEquals(SQL_TIME.format(Instant.ofEpochMilli(journey.getEndTime())), row.exitTime,
                        "extime 应取出口事件时间: " + journey.getPlate());
                validatePoints(journey, row.points);
                if (mapFile == null) {
                    mapFile = writeMapHtml(journey, row);
                }
            }
            assertNotNull(mapFile);
            assertTrue(mapFile.length() > 1024, "地图 HTML 过小");
            String html = read(mapFile);
            assertTrue(html.contains("L.polyline"), "地图缺少轨迹折线");
            assertTrue(html.contains("L.marker"), "地图缺少轨迹点标记");
            assertTrue(html.contains(journeys.get(0).getPlate()));
            System.out.println("地图已生成: " + mapFile.getAbsolutePath());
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
            String code = point.getString("locationId");
            assertEquals(expectedCodes.get(i), code, "轨迹路线顺序不符: " + journey.getPlate());
            long time = java.time.OffsetDateTime.parse(point.getString("captureTime"))
                    .toInstant().toEpochMilli();
            assertTrue(time >= previousTime, "轨迹点未按时间排序: " + journey.getPlate());
            previousTime = time;
            double lon = Double.parseDouble(point.getString("lon"));
            double lat = Double.parseDouble(point.getString("lat"));
            assertTrue(lon > 113 && lon < 119, "经度异常: " + lon);
            assertTrue(lat > 24 && lat < 30, "纬度异常: " + lat);
            if (i > 0) {
                // 用沿路网累计里程校验速度：互通/转弯处直线距离会严重低估真实里程
                double km = expectedKm.get(i) - expectedKm.get(i - 1);
                long delta = time - timeAt(points.get(i - 1));
                if (delta > 0 && km > 0.01) {
                    double speed = km / (delta / 3600_000.0);
                    assertTrue(speed >= 5 && speed <= 200,
                            "速度不合理: " + speed + " km/h, plate=" + journey.getPlate()
                                    + ", point=" + i);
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
        return java.time.OffsetDateTime.parse(point.getString("captureTime"))
                .toInstant().toEpochMilli();
    }

    private double haversine(double lon1, double lat1, double lon2, double lat2) {
        double latRad1 = Math.toRadians(lat1);
        double latRad2 = Math.toRadians(lat2);
        double dLat = latRad2 - latRad1;
        double dLon = Math.toRadians(lon2 - lon1);
        double h = Math.sin(dLat / 2) * Math.sin(dLat / 2)
                + Math.cos(latRad1) * Math.cos(latRad2) * Math.sin(dLon / 2) * Math.sin(dLon / 2);
        return 6371.0088 * 2 * Math.asin(Math.sqrt(h));
    }

    private TrailJobConfig buildConfig(String topic) {
        TrailJobConfig config = new TrailJobConfig();
        config.setJobName("sim-e2e");
        config.setParallelism(2);
        config.setCheckpointIntervalMs(2_000L);
        config.setCheckpointTimeoutMs(30_000L);
        config.setCheckpointMinPauseMs(500L);
        config.setRocksdbEnabled(false);
        config.setKafkaBootstrapServers(KAFKA);
        config.setKafkaInputTopics(Collections.singletonList(topic));
        config.setKafkaGroupId("sim-" + UUID.randomUUID());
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
        config.setGaussBatchSize(100);
        config.setGaussFlushIntervalMs(200L);
        config.setDlqEnabled(false);
        config.setTrailVersionTopic("");
        config.setPendingRetryMs(1_000L);
        config.setIdleCloseMs(8_000L);
        config.setWatermarkOutOfOrdernessMs(500L);
        config.setWatermarkIdlenessMs(1_000L);
        config.validate();
        return config;
    }

    private void produce(String topic, List<SimulatedJourney> journeys) throws Exception {
        Properties props = new Properties();
        props.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, KAFKA);
        props.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.ACKS_CONFIG, "all");
        props.put(ProducerConfig.ENABLE_IDEMPOTENCE_CONFIG, true);
        AtomicReference<Exception> error = new AtomicReference<>();
        try (KafkaProducer<String, String> producer = new KafkaProducer<>(props)) {
            for (SimulatedJourney journey : journeys) {
                for (SimulatedEvent event : journey.getEvents()) {
                    producer.send(new ProducerRecord<>(topic, journey.getPlate(), event.getJson()),
                            (metadata, exception) -> {
                                if (exception != null) {
                                    error.compareAndSet(null, exception);
                                }
                            });
                }
            }
            // 原样重发一条，验证 pointUuid 幂等去重（版本数/点数不应增加）
            SimulatedJourney first = journeys.get(0);
            producer.send(new ProducerRecord<>(topic, first.getPlate(),
                    first.getEvents().get(0).getJson()));
            producer.flush();
        }
        if (error.get() != null) {
            throw new IllegalStateException("Kafka 生产失败", error.get());
        }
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

    private void waitForCount(String sql, int expected, long timeoutMs) throws Exception {
        long deadline = System.currentTimeMillis() + timeoutMs;
        int last = -1;
        while (System.currentTimeMillis() < deadline) {
            last = queryCount(sql);
            if (last == expected) {
                return;
            }
            Thread.sleep(500L);
        }
        fail("等待计数超时，期望 " + expected + "，实际 " + last + "，SQL=" + sql);
    }

    private void assertCount(String sql, int expected) throws Exception {
        assertEquals(expected, queryCount(sql), "SQL=" + sql);
    }

    private int queryCount(String sql) throws Exception {
        try (Connection connection = connect();
             Statement statement = connection.createStatement();
             ResultSet rs = statement.executeQuery(sql)) {
            assertTrue(rs.next());
            return rs.getInt(1);
        }
    }

    private MapRow queryLatest(String plate) throws Exception {
        try (Connection connection = connect();
             PreparedStatement ps = connection.prepareStatement(
                     "SELECT cid, trailtype, trailpoints,"
                             + " to_char(entime,'YYYY-MM-DD HH24:MI:SS') e,"
                             + " to_char(extime,'YYYY-MM-DD HH24:MI:SS') x"
                             + " FROM jl_data01.zdata_trail_fitting WHERE envehicleid=?")) {
            ps.setString(1, plate);
            try (ResultSet rs = ps.executeQuery()) {
                if (!rs.next()) {
                    return null;
                }
                MapRow row = new MapRow();
                row.cid = rs.getString("cid");
                row.trailType = rs.getInt("trailtype");
                row.enterTime = rs.getString("e");
                row.exitTime = rs.getString("x");
                Array array = rs.getArray("trailpoints");
                String[] values = (String[]) array.getArray();
                row.points = new ArrayList<>();
                for (String value : values) {
                    row.points.add(JSON.parseObject(value));
                }
                return row;
            }
        }
    }

    private File writeMapHtml(SimulatedJourney journey, MapRow row) throws Exception {
        File dir = new File("target/simulator-e2e");
        if (!dir.exists() && !dir.mkdirs()) {
            throw new IllegalStateException("无法创建地图目录: " + dir.getAbsolutePath());
        }
        File file = new File(dir, "trail-" + journey.getPlate() + ".html");
        StringBuilder coordinates = new StringBuilder();
        StringBuilder markers = new StringBuilder();
        for (int i = 0; i < row.points.size(); i++) {
            JSONObject point = row.points.get(i);
            double lon = Double.parseDouble(point.getString("lon"));
            double lat = Double.parseDouble(point.getString("lat"));
            if (i > 0) {
                coordinates.append(',');
            }
            coordinates.append('[').append(lat).append(',').append(lon).append(']');
            markers.append("L.marker([").append(lat).append(',').append(lon).append("])")
                    .append(".bindPopup('").append(i + 1).append(". ")
                    .append(point.getString("stateType")).append("<br/>")
                    .append(point.getString("captureTime")).append("<br/>")
                    .append(point.getString("locationId")).append("')")
                    .append(".addTo(map);\n");
        }
        try (Writer writer = new OutputStreamWriter(new FileOutputStream(file), StandardCharsets.UTF_8)) {
            writer.write("<!DOCTYPE html><html><head><meta charset='utf-8'/>"
                    + "<title>" + journey.getPlate() + " 轨迹</title>"
                    + "<link rel='stylesheet' href='https://unpkg.com/leaflet@1.9.4/dist/leaflet.css'/>"
                    + "<script src='https://unpkg.com/leaflet@1.9.4/dist/leaflet.js'></script>"
                    + "<style>html,body,#map{height:100%;margin:0}</style></head><body>"
                    + "<div id='map'></div><script>"
                    + "var map=L.map('map');"
                    + "L.tileLayer('https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png',"
                    + "{maxZoom:18,attribution:'&copy; OpenStreetMap'}).addTo(map);"
                    + "var line=L.polyline([" + coordinates + "],{color:'#e74c3c',weight:5}).addTo(map);"
                    + markers
                    + "map.fitBounds(line.getBounds(),{padding:[30,30]});"
                    + "</script></body></html>");
        }
        return file;
    }

    private String read(File file) throws Exception {
        byte[] bytes = java.nio.file.Files.readAllBytes(file.toPath());
        return new String(bytes, StandardCharsets.UTF_8);
    }

    private Connection connect() throws Exception {
        TimeZone.setDefault(TimeZone.getTimeZone("Asia/Shanghai"));
        return DriverManager.getConnection(JDBC, DB_USER, DB_PASS);
    }

    private static String env(String name, String defaultValue) {
        String value = System.getenv(name);
        return value == null || value.trim().isEmpty() ? defaultValue : value.trim();
    }

    private static class MapRow {
        String cid;
        int trailType;
        String enterTime;
        String exitTime;
        List<JSONObject> points;
    }
}
