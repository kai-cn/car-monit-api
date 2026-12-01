package com.ruoyi.base.flink;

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
import org.apache.kafka.common.errors.TopicExistsException;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;

import java.io.File;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.Statement;
import java.util.Collections;
import java.util.Properties;
import java.util.UUID;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.TimeUnit;

/**
 * 压测/重放宿主：启动真实 Flink 本地作业并保持运行，等待 load_test_trail.py 灌数据。
 * 环境变量：LOAD_TOPIC、LOAD_HOST_SECONDS、LOAD_STOP_FILE、LOAD_TRUNCATE、LOAD_IDLE_CLOSE_MS。
 */
@Timeout(900)
class VehicleTrailFlinkLoadHostIT {

    private static final String KAFKA = env("E2E_KAFKA", "127.0.0.1:9092");
    private static final String JDBC = env("E2E_JDBC", "jdbc:postgresql://127.0.0.1:5432/car_monit_test");
    private static final String DB_USER = env("E2E_DB_USER", "car_monit");
    private static final String DB_PASS = env("E2E_DB_PASS", "car_monit");
    private static final String REDIS = env("E2E_REDIS", "redis://127.0.0.1:6379/0");
    private static final String TOPIC = env("LOAD_TOPIC", "device-raw-data-load");
    private static final String STOP_FILE = env("LOAD_STOP_FILE", "/tmp/trail-load-stop");

    @Test
    void hostLoadJob() throws Exception {
        new File(STOP_FILE).delete();
        prepareDatabase();
        seedRedis();
        createTopic();
        TrailJobConfig config = new TrailJobConfig();
        config.setJobName("load-host");
        config.setParallelism(2);
        config.setCheckpointIntervalMs(2_000L);
        config.setCheckpointTimeoutMs(30_000L);
        config.setCheckpointMinPauseMs(500L);
        config.setRocksdbEnabled(false);
        config.setKafkaBootstrapServers(KAFKA);
        config.setKafkaInputTopics(Collections.singletonList(TOPIC));
        config.setKafkaGroupId("load-" + UUID.randomUUID());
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
        config.setGaussBatchSize(200);
        config.setGaussFlushIntervalMs(500L);
        config.setDlqEnabled(false);
        config.setTrailVersionTopic("");
        config.setPendingRetryMs(1_000L);
        config.setIdleCloseMs(Long.parseLong(env("LOAD_IDLE_CLOSE_MS", "5000")));
        config.setWatermarkOutOfOrdernessMs(500L);
        config.setWatermarkIdlenessMs(1_000L);
        config.validate();

        StreamExecutionEnvironment env = StreamExecutionEnvironment.createLocalEnvironment(2);
        VehicleTrackFlinkJob.buildGraph(env, config);
        JobClient jobClient = env.executeAsync();
        System.out.println("LOAD_HOST_READY topic=" + TOPIC);
        long seconds = Long.parseLong(env("LOAD_HOST_SECONDS", "240"));
        long deadline = System.currentTimeMillis() + seconds * 1000L;
        try {
            while (System.currentTimeMillis() < deadline && !new File(STOP_FILE).exists()) {
                Thread.sleep(1000L);
            }
        } finally {
            try {
                jobClient.cancel().get(20, TimeUnit.SECONDS);
            } catch (Exception e) {
                System.err.println("取消压测作业失败: " + e.getMessage());
            }
        }
        System.out.println("LOAD_HOST_STOPPED");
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
        boolean truncate = Boolean.parseBoolean(env("LOAD_TRUNCATE", "true"));
        try (Connection connection = DriverManager.getConnection(JDBC, DB_USER, DB_PASS);
             Statement statement = connection.createStatement()) {
            for (String sql : ddl) {
                if (!truncate && sql.startsWith("TRUNCATE")) {
                    continue;
                }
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
        } finally {
            connection.close();
            client.shutdown();
        }
    }

    private void createTopic() throws Exception {
        Properties props = new Properties();
        props.put(AdminClientConfig.BOOTSTRAP_SERVERS_CONFIG, KAFKA);
        try (Admin admin = Admin.create(props)) {
            try {
                admin.createTopics(Collections.singletonList(new NewTopic(TOPIC, 4, (short) 1)))
                        .all().get(15, TimeUnit.SECONDS);
            } catch (ExecutionException e) {
                if (!(e.getCause() instanceof TopicExistsException)) {
                    throw e;
                }
            }
        }
    }

    private static String env(String name, String defaultValue) {
        String value = System.getenv(name);
        return value == null || value.trim().isEmpty() ? defaultValue : value.trim();
    }
}
