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

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.ResultSet;
import java.sql.Statement;
import java.sql.Timestamp;
import java.time.OffsetDateTime;
import java.util.Collections;
import java.util.Properties;
import java.util.UUID;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.TimeUnit;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** 标准契约 7 点轨迹 E2E：入口前/入口/门架/计费/出口/出口后 + 迟到门架。 */
@Timeout(180)
class VehicleTrailFlinkE2EIT {

    private static final String KAFKA = env("E2E_KAFKA", "127.0.0.1:9092");
    private static final String JDBC = env("E2E_JDBC", "jdbc:postgresql://127.0.0.1:5432/car_monit_test");
    private static final String DB_USER = env("E2E_DB_USER", "car_monit");
    private static final String DB_PASS = env("E2E_DB_PASS", "car_monit");
    private static final String REDIS = env("E2E_REDIS", "redis://127.0.0.1:6379/0");
    private static final String PLATE = "赣A90001";

    @Test
    void standardSevenPointTrail() throws Exception {
        String topic = "device-raw-data-e2e-" + (System.currentTimeMillis() % 100000);
        prepareDatabase();
        seedRedis();
        createTopic(topic);

        TrafficJob job = startJob(topic);
        try {
            long t0 = System.currentTimeMillis() - 3 * 3600_000L;
            KafkaProducer<String, String> producer = producer();
            try {
                send(producer, topic, standard("p0", "GantryCapture", t0 - 600_000L,
                        "gantryip:36.1.1.1", payload(PLATE, "deviceip", "36.1.1.1", "gantrycode", "G001")));
                send(producer, topic, standard("p1", "FeeStationEnter", t0,
                        "station:T001", payload(PLATE, "entollstationid", "T001",
                                "entollstationname", "测试收费站", "enaxlecount", "2", "enweight", "3500",
                                "vehicleclass", "1", "vehicletype", "11")));
                send(producer, topic, standard("p2", "GantryCapture", t0 + 600_000L,
                        "gantryip:36.1.1.1", payload(PLATE, "deviceip", "36.1.1.1", "gantrycode", "G001")));
                send(producer, topic, standard("p3", "FeeRecord", t0 + 1_200_000L,
                        "gantry:G002", payload(PLATE, "gantryid", "G002", "fee", "12.5")));
                send(producer, topic, standard("p4", "FeeStationExit", t0 + 3_600_000L,
                        "station:T001", payload(PLATE, "extollstationid", "T001",
                                "extollstationname", "测试收费站", "exweight", "3600",
                                "exvehicleclass", "1", "exvehicletype", "11")));
                send(producer, topic, standard("p6", "GantryCapture", t0 + 5_400_000L,
                        "gantry:G002", payload(PLATE, "gantryid", "G002", "fee", "12.5")));
                producer.flush();
                Thread.sleep(500L);
                // 迟到门架：事件时间落后 60 分钟，进入 pending 队列后重试补齐
                send(producer, topic, standard("p5", "GantryCapture", t0 + 1_800_000L,
                        "gantryip:36.1.1.1", payload(PLATE, "deviceip", "36.1.1.1", "gantrycode", "G001")));
                producer.flush();
            } finally {
                producer.close();
            }

            waitForCount("SELECT count(*) FROM jl_data01.zdata_trail_fitting", 1, 90_000L);
            waitForCount("SELECT count(*) FROM jl_data01.search_sync_outbox", 1, 30_000L);
            waitForCount("SELECT count(*) FROM jl_data01.zdata_trail_fitting_version", 8, 30_000L);

            assertCount("SELECT count(*) FROM jl_data01.zdata_trail_fitting", 1);
            assertCount("SELECT count(*) FROM jl_data01.search_sync_outbox", 1);
            assertCount("SELECT count(*) FROM jl_data01.zdata_trail_fitting_version", 8);
            assertCount("SELECT count(*) FROM jl_data01.flink_trail_sink_dlq", 0);
            assertCount("SELECT count(DISTINCT cid) FROM jl_data01.zdata_trail_fitting", 1);

            try (Connection connection = DriverManager.getConnection(JDBC, DB_USER, DB_PASS);
                 Statement statement = connection.createStatement();
                 ResultSet rs = statement.executeQuery(
                         "SELECT envehicleid, entime, extime, trailpoints FROM jl_data01.zdata_trail_fitting")) {
                assertTrue(rs.next());
                assertEquals(PLATE, rs.getString(1));
                assertEquals(new Timestamp(t0), rs.getTimestamp(2));
                assertEquals(new Timestamp(t0 + 3_600_000L), rs.getTimestamp(3));
                String[] points = (String[]) rs.getArray(4).getArray();
                assertEquals(7, points.length);
                long previous = Long.MIN_VALUE;
                boolean hasEnter = false;
                boolean hasExit = false;
                for (String point : points) {
                    JSONObject json = JSON.parseObject(point);
                    long time = OffsetDateTime.parse(json.getString("captureTime")).toInstant().toEpochMilli();
                    assertTrue(time >= previous, "轨迹点未按时间排序");
                    previous = time;
                    String type = json.getString("stateType");
                    hasEnter |= type.endsWith("FeeStationEnter");
                    hasExit |= type.endsWith("FeeStationExit");
                    double lon = Double.parseDouble(json.getString("lon"));
                    double lat = Double.parseDouble(json.getString("lat"));
                    assertTrue(lon > 113 && lon < 119);
                    assertTrue(lat > 24 && lat < 30);
                }
                assertTrue(hasEnter && hasExit);
            }

            RedisClient client = RedisClient.create(RedisURI.create(REDIS));
            StatefulRedisConnection<String, String> redis = client.connect();
            try {
                String value = redis.sync().get("trail:realtime:" + PLATE);
                assertNotNull(value, "Redis 缺少实时轨迹");
                JSONObject json = JSON.parseObject(value);
                assertEquals("com.ruoyi.base.domain.TrailInfo", json.getString("@type"));
                JSONObject tracks = json.getJSONObject("tracks");
                assertEquals(7, tracks.getIntValue("pointCount"));
                JSONArray trailPoints = JSON.parseArray(tracks.getString("trailPoints"));
                assertEquals(7, trailPoints.size());
            } finally {
                redis.close();
                client.shutdown();
            }
        } finally {
            job.stop();
        }
    }

    private TrafficJob startJob(String topic) throws Exception {
        TrailJobConfig config = new TrailJobConfig();
        config.setJobName("standard-e2e");
        config.setParallelism(2);
        config.setCheckpointIntervalMs(2_000L);
        config.setCheckpointTimeoutMs(30_000L);
        config.setKafkaBootstrapServers(KAFKA);
        config.setKafkaInputTopics(Collections.singletonList(topic));
        config.setKafkaGroupId("e2e-" + UUID.randomUUID());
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
        StreamExecutionEnvironment env = StreamExecutionEnvironment.createLocalEnvironment(2);
        VehicleTrackFlinkJob.buildGraph(env, config);
        JobClient client = env.executeAsync();
        Thread.sleep(3_000L);
        return new TrafficJob(client);
    }

    private void send(KafkaProducer<String, String> producer, String topic, String json) {
        producer.send(new ProducerRecord<>(topic, PLATE, json));
    }

    private String standard(String uuid, String stateType, long time, String location, JSONObject payload) {
        JSONObject json = new JSONObject();
        json.put("schemaVersion", 1);
        json.put("eventId", "E2E:" + stateType + ":" + uuid);
        json.put("pointUuid", uuid);
        json.put("stateType", stateType);
        json.put("sourceSystem", "E2E");
        json.put("sourceKey", uuid);
        json.put("plateRaw", PLATE);
        json.put("captureTime", java.time.Instant.ofEpochMilli(time)
                .atZone(java.time.ZoneId.of("Asia/Shanghai"))
                .format(java.time.format.DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSSXXX")));
        json.put("locationCode", location);
        json.put("payload", payload);
        return json.toJSONString();
    }

    private JSONObject payload(String plate, String... kv) {
        JSONObject payload = new JSONObject();
        payload.put("vehicleid", plate);
        for (int i = 0; i + 1 < kv.length; i += 2) {
            payload.put(kv[i], kv[i + 1]);
        }
        return payload;
    }

    private KafkaProducer<String, String> producer() {
        Properties props = new Properties();
        props.put(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, KAFKA);
        props.put(ProducerConfig.ACKS_CONFIG, "all");
        props.put(ProducerConfig.KEY_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        props.put(ProducerConfig.VALUE_SERIALIZER_CLASS_CONFIG, StringSerializer.class.getName());
        return new KafkaProducer<>(props);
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

    private void seedRedis() {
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
                    + "{\"rawCode\":\"station:T001\",\"standardCode\":\"T001\",\"type\":\"station\","
                    + "\"name\":\"测试收费站\",\"roadcode\":\"G60\",\"sectioncode\":\"S001\","
                    + "\"orgcode\":\"O001\",\"pileNo\":\"K160+000\",\"longitude\":\"116.3\",\"latitude\":\"28.3\"}]");
            commands.set("gantry_ip",
                    "[{\"ip\":\"36.1.1.1\",\"gantryCode\":\"G001\",\"gantryName\":\"测试门架1\",\"orgCode\":\"O001\"}]");
            commands.set("station_ip",
                    "[{\"ip\":\"36.2.2.2\",\"tollCode\":\"T001\",\"tollName\":\"测试收费站\",\"orgCode\":\"O001\"}]");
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
                admin.createTopics(Collections.singletonList(new NewTopic(topic, 2, (short) 1)))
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

    private static final class TrafficJob {
        private final JobClient client;

        private TrafficJob(JobClient client) {
            this.client = client;
        }

        private void stop() {
            try {
                client.cancel().get(20, TimeUnit.SECONDS);
            } catch (Exception e) {
                System.err.println("取消 E2E 作业失败: " + e.getMessage());
            }
        }
    }
}
