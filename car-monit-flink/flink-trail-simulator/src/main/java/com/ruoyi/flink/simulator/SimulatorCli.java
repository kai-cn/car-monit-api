/*
 * @description 模拟器命令行入口。支持以下模式：
 *              1) produce：按速率向 Kafka 持续产生多源流水（含重复投递/迟到投递注入）；
 *              2) iotda：把流水经 MQTT 上报到真实 IoTDA，走「设备→规则引擎→AMQP」云端链路；
 *              3) dump-network：导出路网 JSON，供 Flink 字典与前端地图预览复用；
 *              4) seed-dictionary：校验路网编码全部来自真实 ODS 基础表（不再写入合成字典）；
 *              5) mutate / bulk：变更模拟与批量造数；
 *              6) demo（兼容别名 live）：演示模式，按 --rate 直写 ODS 与轨迹表（不经过 Kafka/Flink 真实链路）。
 * @author deepseek-v4.1-flash
 * @date 2026-12-02
 * @usage java -jar flink-trail-simulator.jar --bootstrap=127.0.0.1:9092 --rate=5 --duration=300
 */
package com.ruoyi.flink.simulator;

import com.ruoyi.flink.common.network.RoadNetwork;
import com.ruoyi.flink.common.time.TimeSupport;
import com.ruoyi.flink.common.util.Json;
import com.ruoyi.flink.simulator.bulk.BulkDataGenerator;
import com.ruoyi.flink.simulator.bulk.DictionarySeeder;
import com.ruoyi.flink.simulator.gen.EventFactory;
import com.ruoyi.flink.simulator.gen.PacedTripScheduler;
import com.ruoyi.flink.simulator.gen.VehicleProfile;
import com.ruoyi.flink.simulator.gen.SimEvent;
import com.ruoyi.flink.simulator.gen.TripPlan;
import com.ruoyi.flink.simulator.gen.TripPlanner;
import com.ruoyi.flink.simulator.mutate.MutationSimulator;
import com.ruoyi.flink.simulator.network.DbRoadNetworkLoader;
import com.ruoyi.flink.simulator.network.RoadNetworkFactory;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.File;
import java.io.FileOutputStream;
import java.io.OutputStreamWriter;
import java.io.Writer;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Random;

/**
 * 模拟器主类。
 */
public final class SimulatorCli {

    private static final Logger LOG = LoggerFactory.getLogger(SimulatorCli.class);

    /** 支持的模式白名单。 */
    private static final java.util.Set<String> MODES = new java.util.LinkedHashSet<String>(java.util.Arrays.asList(
            "produce", "iotda", "mqtt", "dump-network", "seed-dictionary", "mutate", "bulk", "demo", "live"));

    private SimulatorCli() {
    }

    public static void main(String[] args) throws Exception {
        Map<String, String> options = parse(args);
        String mode = options.getOrDefault("mode", "produce");
        // 未知 mode 必须报错退出：默认落到 produce 会直接往 Kafka 灌数据，
        // 参数拼错（例如 --help 被当成未知参数）时很容易误触发生产流量。
        if (!MODES.contains(mode)) {
            System.err.println("未知 --mode=" + mode + "，可选: " + MODES);
            System.exit(2);
        }

        RoadNetwork network = loadNetwork(options, mode);

        // 任何会写库/产流的模式，只要提供 jdbc-url，就校验网络编码确实来自真实 ODS 基础表
        if (!"dump-network".equals(mode) && !"seed-dictionary".equals(mode)
                && options.get("jdbc-url") != null && !options.get("jdbc-url").trim().isEmpty()) {
            new DictionarySeeder(options.get("jdbc-url"), options.get("jdbc-user"),
                    options.getOrDefault("jdbc-password", "")).validate(network);
        }

        if ("dump-network".equals(mode)) {
            String path = options.getOrDefault("dump-network", "road-network.json");
            dumpNetwork(network, path);
            LOG.info("路网已导出: {} ({} 门架 / {} 收费站 / {} 服务区)",
                    path, network.getGantries().size(), network.getTolls().size(), network.getServices().size());
            return;
        }

        if ("seed-dictionary".equals(mode)) {
            int count = new DictionarySeeder(options.get("jdbc-url"), options.get("jdbc-user"),
                    options.getOrDefault("jdbc-password", "")).validate(network);
            LOG.info("真实 ODS 字典校验通过，共 {} 个键（未写库）", count);
            return;
        }

        if ("mutate".equals(mode)) {
            boolean allow = Boolean.parseBoolean(options.getOrDefault("allow-mutations", "false"));
            if (!allow) {
                throw new IllegalArgumentException("变更模拟会改写真实数据，必须显式 --allow-mutations=true");
            }
            String tables = options.getOrDefault("tables", "gantry,fee,trail");
            java.util.List<String> tableList = new java.util.ArrayList<String>();
            for (String t : tables.split(",")) {
                if (!t.trim().isEmpty()) {
                    tableList.add(t.trim());
                }
            }
            MutationSimulator simulator = new MutationSimulator(
                    options.get("jdbc-url"), options.get("jdbc-user"),
                    options.getOrDefault("jdbc-password", ""), options.getOrDefault("schema", "jl_data01"),
                    Double.parseDouble(options.getOrDefault("rate", "10")),
                    Long.parseLong(options.getOrDefault("total", "0")),
                    Long.parseLong(options.getOrDefault("duration", "0")) * 1000L,
                    Integer.parseInt(options.getOrDefault("batch", "20")),
                    Integer.parseInt(options.getOrDefault("hot-days", "7")),
                    Long.parseLong(options.getOrDefault("seed", "20261205")),
                    tableList,
                    Boolean.parseBoolean(options.getOrDefault("opt2", "false")));
            System.exit(simulator.run());
        }

        if ("bulk".equals(mode)) {
            long rows = Long.parseLong(options.getOrDefault("rows", "1000000"));
            int days = Integer.parseInt(options.getOrDefault("days", "90"));
            boolean seedTrails = Boolean.parseBoolean(options.getOrDefault("seed-trails", "false"));
            boolean bulkIndexMode = Boolean.parseBoolean(options.getOrDefault("bulk-index-mode", "false"));
            boolean resume = Boolean.parseBoolean(options.getOrDefault("resume", "false"));
            int vehiclePool = Integer.parseInt(options.getOrDefault("vehicle-pool", "200000"));
            int threads = Integer.parseInt(options.getOrDefault("threads", "0"));
            java.util.Map<String, Long> tableTargets =
                    BulkDataGenerator.parseTableTargets(options.get("table-rows"));
            // 必须在 CopyRowWriter 类加载前设置：FLUSH_BYTES 是 static final。
            String flushBytes = options.get("copy-flush-bytes");
            if (flushBytes != null && !flushBytes.trim().isEmpty()) {
                System.setProperty("copy.flush.bytes", flushBytes.trim());
            }
            BulkDataGenerator generator = new BulkDataGenerator(options.get("jdbc-url"), options.get("jdbc-user"),
                    options.getOrDefault("jdbc-password", ""), options.getOrDefault("schema", "jl_data01"),
                    Long.parseLong(options.getOrDefault("seed", "20261202")), days, seedTrails,
                    bulkIndexMode, resume, vehiclePool, tableTargets);
            generator.withBatchOptions(
                    Long.parseLong(options.getOrDefault("commit-rows", "0")),
                    options.get("columnar-compression"));
            generator.withColumnarTuning(
                    intOrNull(options.get("columnar-stripe-row-limit")),
                    intOrNull(options.get("columnar-chunk-group-row-limit")));
            generator.withSkipAnalyze(Boolean.parseBoolean(options.getOrDefault("skip-analyze", "false")));
            generator.withDryRun(Boolean.parseBoolean(options.getOrDefault("dry-run", "false")));
            generator.withOpt2(Boolean.parseBoolean(options.getOrDefault("opt2", "false")));
            generator.withBulkTables(options.get("tables"));
            generator.withCopyFormat(options.getOrDefault("copy-format", "text"));
            generator.withFreeze(Boolean.parseBoolean(options.getOrDefault("freeze", "false")));
            generator.withFreezePipeline(
                    Boolean.parseBoolean(options.getOrDefault("freeze-pipeline", "false")));
            generator.withTrailPartitionFreeze(
                    Boolean.parseBoolean(options.getOrDefault("trail-partition-freeze", "false")));
            generator.withTrailPartitionMonths(options.get("trail-partition-months"));
            String endText = options.get("end");
            if (endText != null && !endText.trim().isEmpty()) {
                java.time.Instant fixedEnd = com.ruoyi.flink.common.time.TimeSupport.parse(endText);
                if (fixedEnd == null) {
                    throw new IllegalArgumentException("--end 时间格式非法: " + endText);
                }
                generator.withDataEnd(fixedEnd);
            }
            LOG.info("批次设置: commitRows={}, columnarCompression={}, skipAnalyze={}, dryRun={}, copyFormat={}, freeze={}, freezePipeline={}, trailPartitionFreeze={}",
                    options.getOrDefault("commit-rows", "0"),
                    options.getOrDefault("columnar-compression", "库默认"),
                    options.getOrDefault("skip-analyze", "false"),
                    options.getOrDefault("dry-run", "false"),
                    options.getOrDefault("copy-format", "text"),
                    options.getOrDefault("freeze", "false"),
                    options.getOrDefault("freeze-pipeline", "false"),
                    options.getOrDefault("trail-partition-freeze", "false"));
            if (threads > 0) {
                generator.generate(rows, network, threads);
            } else {
                generator.generate(rows, network);
            }
            return;
        }

        if ("live".equals(mode) || "demo".equals(mode)) {
            if ("live".equals(mode)) {
                LOG.warn("--mode=live 已更名为 --mode=demo（演示模式，直写数据库，非真实数据链路），后续版本将移除 live 别名");
            }
            String jdbcUrl = options.get("jdbc-url");
            if (jdbcUrl == null || jdbcUrl.trim().isEmpty()) {
                throw new IllegalArgumentException("live 模式需要 --jdbc-url（直写 ODS/轨迹表）");
            }
            com.ruoyi.flink.simulator.bulk.DemoDataGenerator generator =
                    new com.ruoyi.flink.simulator.bulk.DemoDataGenerator(
                            jdbcUrl, options.get("jdbc-user"), options.getOrDefault("jdbc-password", ""),
                            options.getOrDefault("schema", "jl_data01"), network,
                            Long.parseLong(options.getOrDefault("seed", "20261202")),
                            Double.parseDouble(options.getOrDefault("rate", "1")),
                            Long.parseLong(options.getOrDefault("emit-window-ms", "3000")),
                            Long.parseLong(options.getOrDefault("duration", "600")),
                            Integer.parseInt(options.getOrDefault("vehicle-pool", "5000")),
                            Long.parseLong(options.getOrDefault("trail-interval-ms", "2000")));
            generator.run();
            return;
        }

        if ("iotda".equals(mode)) {
            publishToIotda(network, options);
            return;
        }

        if ("mqtt".equals(mode)) {
            publishToMqtt(network, options);
            return;
        }

        produce(network, options);
    }

    /**
     * IoTDA 上报模式：把流水经 MQTT 发到真实云端，由规则引擎转发到 AMQP。
     *
     * <p>与 {@code produce} 的差别不是「换了个输出端」，而是<b>刻意去掉了混沌注入</b>：
     * 重复投递与迟到投递是 Kafka 侧的压测手段，在 IoTDA 链路上做没有意义——平台自己
     * 有重试与乱序，再叠一层只会让「到底是平台问题还是注入问题」说不清。这一模式的
     * 目的是验证<b>链路是否通</b>，不是压测。</p>
     *
     * <p>因此也刻意放慢：默认每条消息间隔 200ms（约 5 条/秒）。IoTDA 免费单元有速率限制，
     * 打满只会换来限流与重连，对验证毫无帮助。</p>
     */
    private static void publishToIotda(RoadNetwork network, Map<String, String> options) throws Exception {
        String host = optionOrEnv(options, "host", "IOTDA_HOST",
                "e4f7c293dc.st1.iotda-device.cn-north-4.myhuaweicloud.com");
        int port = Integer.parseInt(optionOrEnv(options, "port", "IOTDA_PORT", "8883"));
        String deviceId = optionOrEnv(options, "device-id", "IOTDA_DEVICE_ID", null);
        String secret = optionOrEnv(options, "device-secret", "IOTDA_DEVICE_SECRET", null);
        boolean insecure = Boolean.parseBoolean(options.getOrDefault("tls-insecure", "false"));

        java.util.List<String> missing = new java.util.ArrayList<String>();
        if (deviceId == null) {
            missing.add("--device-id / IOTDA_DEVICE_ID");
        }
        if (secret == null) {
            missing.add("--device-secret / IOTDA_DEVICE_SECRET");
        }
        if (!missing.isEmpty()) {
            // 一次报全，别让人试错
            throw new IllegalArgumentException("iotda 模式缺少必填项: " + missing
                    + "\n  示例: IOTDA_DEVICE_ID=xxx IOTDA_DEVICE_SECRET=xxx "
                    + "java -jar flink-trail-simulator.jar --mode=iotda --trips=10");
        }

        com.ruoyi.flink.simulator.iotda.IotdaMqttPublisher publisher =
                new com.ruoyi.flink.simulator.iotda.IotdaMqttPublisher(
                        host, port, deviceId, secret, insecure);
        Runtime.getRuntime().addShutdownHook(new Thread(publisher::close));

        LOG.info("开始向 IoTDA 上报: {}:{} deviceId={} upTopic={}",
                host, port, deviceId, publisher.upTopic());

        publisher.connect();
        runPublishLoop(publisher, network, options, "IoTDA");
    }

    /**
     * 通用 MQTT 上报模式：把流水经标准 MQTT 发到自建 broker（Mosquitto / EMQX 等）。
     *
     * <p>与 {@code --mode=iotda} 的唯一差别是「连哪、以什么身份、发到哪个 topic」，
     * 报文体完全一致，因此桥接与下游无需改动——验证的是同一条数据链路，
     * 只是数据源从 IoTDA 换成了自建 broker。</p>
     *
     * <p>topic 形如 {@code traffic/dev001/GantryCapture}，类型在末段，桥接订阅
     * {@code traffic/+/+} 即可。</p>
     */
    private static void publishToMqtt(RoadNetwork network, Map<String, String> options) throws Exception {
        String host = optionOrEnv(options, "broker-host", "MQTT_HOST", "127.0.0.1");
        int port = Integer.parseInt(optionOrEnv(options, "broker-port", "MQTT_PORT", "1883"));
        boolean tls = Boolean.parseBoolean(options.getOrDefault("tls", "false"));
        String username = optionOrEnv(options, "username", "MQTT_USERNAME", null);
        String password = optionOrEnv(options, "password", "MQTT_PASSWORD", null);
        String topicPrefix = options.getOrDefault("topic-prefix", "traffic");
        String deviceId = optionOrEnv(options, "device-id", "MQTT_DEVICE_ID", "dev001");
        int qos = Integer.parseInt(options.getOrDefault("qos", "1"));
        boolean cleanSession = Boolean.parseBoolean(options.getOrDefault("clean-session", "true"));

        com.ruoyi.flink.simulator.mqtt.PlainAuthStrategy strategy =
                new com.ruoyi.flink.simulator.mqtt.PlainAuthStrategy(
                        host, port, tls, username, password, topicPrefix, deviceId, qos, cleanSession);
        com.ruoyi.flink.simulator.mqtt.GenericMqttPublisher publisher =
                new com.ruoyi.flink.simulator.mqtt.GenericMqttPublisher(strategy);
        Runtime.getRuntime().addShutdownHook(new Thread(publisher::close));

        LOG.info("开始向 MQTT broker 上报: {}", strategy.describe());

        publisher.connect();
        runPublishLoop(publisher, network, options, "MQTT");
    }

    /**
     * 发布循环。两种上报模式共用——差别全部收敛在 {@link EventPublisher} 的实现里。
     *
     * @param publisher 已连接的上报端
     * @param network   路网
     * @param options   命令行参数
     * @param label     日志前缀（IoTDA / MQTT）
     */
    private static void runPublishLoop(com.ruoyi.flink.simulator.mqtt.EventPublisher publisher,
                                       RoadNetwork network, Map<String, String> options,
                                       String label) throws Exception {
        double tripsPerSecond = Double.parseDouble(options.getOrDefault("rate", "1"));
        long durationSeconds = Long.parseLong(options.getOrDefault("duration", "120"));
        long maxTrips = Long.parseLong(options.getOrDefault("trips", "20"));
        long seed = Long.parseLong(options.getOrDefault("seed", "20261202"));
        double timeScale = Double.parseDouble(options.getOrDefault("time-scale", "30"));
        long intervalMs = Long.parseLong(options.getOrDefault("interval-ms", "200"));
        String startText = options.get("start");

        Instant simulatedNow = startText == null ? Instant.now() : TimeSupport.parse(startText);
        if (simulatedNow == null) {
            throw new IllegalArgumentException("--start 时间格式非法: " + startText);
        }
        LOG.info("{} 上报参数: rate={} trips/s, duration={}s, trips<={}, interval={}ms",
                label, tripsPerSecond, durationSeconds, maxTrips, intervalMs);

        Random random = new Random(seed);
        TripPlanner planner = new TripPlanner(network);
        EventFactory factory = new EventFactory();

        long startedAt = System.currentTimeMillis();
        long trips = 0;
        long events = 0;
        long failed = 0;
        Map<String, Instant> vehicleBusyUntil = new java.util.HashMap<String, Instant>();
        double carry = 0D;

        try {
            while (true) {
                long elapsedMs = System.currentTimeMillis() - startedAt;
                if (durationSeconds > 0 && elapsedMs >= durationSeconds * 1000L) {
                    break;
                }
                if (maxTrips > 0 && trips >= maxTrips) {
                    break;
                }

                simulatedNow = simulatedNow.plusMillis((long) (timeScale * 1000D / Math.max(1D, tripsPerSecond)));
                carry += tripsPerSecond / 20D;
                int batch = (int) carry;
                carry -= batch;
                if (batch <= 0) {
                    Thread.sleep(50L);
                    continue;
                }

                for (int i = 0; i < batch; i++) {
                    Instant entryTime = simulatedNow.minusSeconds(random.nextInt(600));
                    TripPlan plan = planner.plan(random, entryTime);
                    for (int attempt = 0; attempt < 3 && plan != null
                            && overlaps(plan, vehicleBusyUntil); attempt++) {
                        plan = planner.plan(random, entryTime);
                    }
                    if (plan == null) {
                        continue;
                    }
                    Instant busyUntil = vehicleBusyUntil.get(plan.getVehicle().getPlateCore());
                    if (busyUntil != null && plan.getEntryTime().isBefore(busyUntil)) {
                        plan.shiftSeconds(
                                java.time.Duration.between(plan.getEntryTime(), busyUntil).getSeconds() + 60L);
                    }
                    // 契约 T004：任何事件的 captureTime 都不得晚于「现在」，
                    // 否则桥接只能把 ingestTime 抬到 eventTime，等于伪造接收时间。
                    Instant latest = plan.getEntryTime();
                    for (com.ruoyi.flink.simulator.gen.TripPoint point : plan.getPoints()) {
                        if (point.getTime() != null && point.getTime().isAfter(latest)) {
                            latest = point.getTime();
                        }
                    }
                    long aheadSeconds = java.time.Duration.between(simulatedNow, latest).getSeconds();
                    if (aheadSeconds > 0) {
                        plan.shiftSeconds(-aheadSeconds - 5L);
                        latest = latest.minusSeconds(aheadSeconds + 5L);
                    }
                    Instant exit = plan.getExitTime() == null ? latest : plan.getExitTime();
                    vehicleBusyUntil.put(plan.getVehicle().getPlateCore(), exit);

                    for (SimEvent event : factory.build(plan, random, simulatedNow)) {
                        if (event.getIngestTime() == null
                                || event.getIngestTime().isBefore(event.getCaptureTime())) {
                            event.setIngestTime(event.getCaptureTime().plusSeconds(1));
                        }
                        if (publisher.publish(event)) {
                            events++;
                        } else {
                            failed++;
                        }
                        if (intervalMs > 0) {
                            Thread.sleep(intervalMs);
                        }
                    }
                    trips++;
                }

                if (events > 0 && events % 100 == 0) {
                    LOG.info("已上报 events={} trips={} failed={}", events, trips, failed);
                }
                Thread.sleep(50L);
            }
        } finally {
            publisher.close();
        }
        LOG.info("{} 上报结束: trips={} events={} published={} failed={}",
                label, trips, events, publisher.publishedCount(), failed);
    }

    /** 取参数：命令行 &gt; 环境变量 &gt; 默认值；空串视为未设置。 */
    private static String optionOrEnv(Map<String, String> options, String key,
                                      String envKey, String defaultValue) {
        String v = options.get(key);
        if (v == null || v.trim().isEmpty()) {
            v = System.getenv(envKey);
        }
        if (v == null || v.trim().isEmpty()) {
            return defaultValue;
        }
        return v.trim();
    }

    /**
     * produce：真实链路造数（模拟器 → Kafka → Flink → ODS/轨迹表）。
     * 按业务时间节拍逐门架发车：行程按 --rate 行程/秒持续创建，每趟行程的点在其业务时刻按
     * 模拟时钟推进依次发送到 Kafka，不再整趟瞬间回放。
     */
    private static void produce(RoadNetwork network, Map<String, String> options) throws Exception {
        String bootstrap = options.getOrDefault("bootstrap", "127.0.0.1:9092");
        String topic = options.getOrDefault("topic", "device-raw-data");
        double tripsPerSecond = Double.parseDouble(options.getOrDefault("rate", "5"));
        long durationSeconds = Long.parseLong(options.getOrDefault("duration", "60"));
        long maxTrips = Long.parseLong(options.getOrDefault("trips", "0"));
        long seed = Long.parseLong(options.getOrDefault("seed", "20261202"));
        double timeScale = Double.parseDouble(options.getOrDefault("time-scale", "30"));
        double dupRate = Double.parseDouble(options.getOrDefault("dup-rate", "0.02"));
        double lateRate = Double.parseDouble(options.getOrDefault("late-rate", "0.05"));
        long lateSeconds = Long.parseLong(options.getOrDefault("late-seconds", "90"));
        int vehiclePoolSize = Integer.parseInt(options.getOrDefault("vehicle-pool", "5000"));
        int maxActiveTrips = Integer.parseInt(options.getOrDefault("max-active-trips", "50000"));
        long tickMs = Math.max(10L, Long.parseLong(options.getOrDefault("tick-ms", "50")));
        long drainSeconds = Long.parseLong(options.getOrDefault("drain-seconds", "0"));
        String startText = options.get("start");
        String metricsCsvPath = options.get("metrics-csv");

        Instant simStart = startText == null ? Instant.now() : TimeSupport.parse(startText);
        if (simStart == null) {
            throw new IllegalArgumentException("--start 时间格式非法: " + startText);
        }

        Random random = new Random(seed);
        TripPlanner planner = new TripPlanner(network);
        EventFactory factory = new EventFactory();
        VehicleProfile[] pool = new VehicleProfile[Math.max(0, vehiclePoolSize)];
        for (int i = 0; i < pool.length; i++) {
            pool[i] = VehicleProfile.random(random);
        }

        UnifiedProducer producer = new UnifiedProducer(bootstrap, topic, "car-monit-simulator-" + seed);
        Runtime.getRuntime().addShutdownHook(new Thread(producer::close));

        long realStart = System.currentTimeMillis();
        final PacedTripScheduler scheduler = new PacedTripScheduler(
                planner, factory, random, tripsPerSecond, timeScale, dupRate, lateRate, lateSeconds,
                maxActiveTrips, pool, simStart.toEpochMilli(), realStart);

        final PacedTripScheduler.EventSink sink = new PacedTripScheduler.EventSink() {
            @Override
            public void emit(SimEvent event, boolean duplicate) {
                producer.send(event, duplicate);
            }
        };

        List<String[]> metricRows = new ArrayList<String[]>();
        File metricsFile = metricsCsvPath == null || metricsCsvPath.trim().isEmpty()
                ? null : new File(metricsCsvPath);
        long lastSampleSecond = -1L;
        long lastSampleTrips = 0L;
        long lastSampleEvents = 0L;
        long lastSampleDup = 0L;
        long lastLogMs = realStart;
        long lastLogEvents = 0L;
        long lastLogTrips = 0L;
        long lastPersistMs = realStart;

        LOG.info("开始按业务节拍产生模拟流水: bootstrap={}, topic={}, rate={} trips/s, duration={}s, "
                        + "timeScale={}, dupRate={}, lateRate={}, vehiclePool={}, drainSeconds={}",
                bootstrap, topic, tripsPerSecond, durationSeconds, timeScale, dupRate, lateRate,
                vehiclePoolSize, drainSeconds);

        try {
            boolean stopCreating = false;
            long drainDeadline = 0L;
            while (true) {
                long nowMs = System.currentTimeMillis();
                long elapsedMs = nowMs - realStart;
                if (!stopCreating) {
                    boolean durationReached = durationSeconds > 0 && elapsedMs >= durationSeconds * 1000L;
                    boolean tripsReached = maxTrips > 0 && scheduler.getTripsCreated() >= maxTrips;
                    if (durationReached || tripsReached) {
                        stopCreating = true;
                        drainDeadline = nowMs + drainSeconds * 1000L;
                    }
                } else {
                    boolean drained = scheduler.activeTripCount() == 0
                            && scheduler.pendingDelayedCount() == 0;
                    if ((drainSeconds <= 0 || nowMs >= drainDeadline) || drained) {
                        // drainSeconds=0 表示到点即停（未到期行程不强行瞬时回放）
                        break;
                    }
                }

                scheduler.advanceTo(nowMs, !stopCreating, sink);

                long sec = nowMs / 1000L;
                if (sec != lastSampleSecond) {
                    if (lastSampleSecond >= 0) {
                        addMetricRow(metricRows, lastSampleSecond, lastSampleTrips, lastSampleEvents,
                                lastSampleDup, scheduler);
                    }
                    lastSampleTrips = scheduler.getTripsCreated();
                    lastSampleEvents = scheduler.getEventsDispatched();
                    lastSampleDup = scheduler.getDuplicatesRequested();
                    lastSampleSecond = sec;
                }

                if (nowMs - lastLogMs >= 5000L) {
                    long tripsNow = scheduler.getTripsCreated();
                    LOG.info("模拟中: simNow={}, 新增trips={}, 累计trips={}, 累计逻辑事件={}, sentAck={}, dup={}, "
                                    + "在途行程={}, 迟到待投={}, 丢弃(冲突/容量)={}/{}, 最近5s事件={}",
                            scheduler.simNow(nowMs), tripsNow - lastLogTrips,
                            tripsNow, scheduler.getEventsDispatched(),
                            producer.sentCount(), scheduler.getDuplicatesRequested(),
                            scheduler.activeTripCount(), scheduler.pendingDelayedCount(),
                            scheduler.getSkippedBusy(), scheduler.getSkippedCapacity(),
                            scheduler.getEventsDispatched() - lastLogEvents);
                    lastLogEvents = scheduler.getEventsDispatched();
                    lastLogTrips = tripsNow;
                    lastLogMs = nowMs;
                }

                if (metricsFile != null && nowMs - lastPersistMs >= 30000L) {
                    writeMetricsCsv(metricsFile, metricRows);
                    lastPersistMs = nowMs;
                }
                Thread.sleep(tickMs);
            }
            if (lastSampleSecond >= 0) {
                long nowMs = System.currentTimeMillis();
                if (nowMs / 1000L != lastSampleSecond) {
                    addMetricRow(metricRows, lastSampleSecond, lastSampleTrips, lastSampleEvents,
                            lastSampleDup, scheduler);
                }
            }
            producer.flush();
            if (metricsFile != null) {
                writeMetricsCsv(metricsFile, metricRows);
            }
        } finally {
            producer.close();
        }
        LOG.info("模拟结束: trips={}, 逻辑事件={}, sentAck={}, duplicatedAck={}, failed={}, 未投出(迟到队列)={}, "
                        + "剩余在途行程={}, 冲突跳过={}, 容量跳过={}",
                scheduler.getTripsCreated(), scheduler.getEventsDispatched(), producer.sentCount(),
                producer.duplicatedCount(), producer.failedCount(), scheduler.pendingDelayedCount(),
                scheduler.activeTripCount(), scheduler.getSkippedBusy(), scheduler.getSkippedCapacity());
    }

    private static void addMetricRow(List<String[]> rows, long sec, long lastTrips, long lastEvents,
                                     long lastDup, PacedTripScheduler scheduler) {
        long trips = scheduler.getTripsCreated();
        long events = scheduler.getEventsDispatched();
        long dup = scheduler.getDuplicatesRequested();
        rows.add(new String[]{
                String.valueOf(sec),
                TimeSupport.formatPointTime(Instant.ofEpochSecond(sec)),
                String.valueOf(trips - lastTrips),
                String.valueOf(events - lastEvents),
                String.valueOf(dup - lastDup),
                String.valueOf(trips),
                String.valueOf(events),
                String.valueOf(scheduler.activeTripCount()),
                String.valueOf(scheduler.pendingDelayedCount())
        });
    }

    private static void writeMetricsCsv(File file, List<String[]> rows) throws Exception {
        List<String[]> copy = new ArrayList<String[]>(rows);
        File parent = file.getParentFile();
        if (parent != null) {
            parent.mkdirs();
        }
        try (Writer writer = new OutputStreamWriter(new java.io.FileOutputStream(file, false),
                StandardCharsets.UTF_8)) {
            writer.write("epoch_second,iso_second,trips_created_delta,events_dispatched_delta,duplicates_delta,"
                    + "trips_created_total,events_dispatched_total,active_trips,pending_delayed\n");
            for (String[] r : copy) {
                writer.write(String.join(",", r));
                writer.write("\n");
            }
        }
    }

    private static RoadNetwork loadNetwork(Map<String, String> options) {
        return loadNetwork(options, "produce");
    }

    /**
     * 加载路网。
     *
     * <p>造数器只能使用真实 ODS 键：除 {@code dump-network} 外不再回退合成路网。
     * 优先级：{@code --network=<json>} &gt; {@code --network-source=db|auto}；
     * {@code synthetic} 仅允许 {@code dump-network} 导出离线路网文件。</p>
     */
    private static RoadNetwork loadNetwork(Map<String, String> options, String mode) {
        String path = options.get("network");
        if (path != null && !path.trim().isEmpty()) {
            try {
                return RoadNetwork.fromJson(new java.io.FileInputStream(path.trim()));
            } catch (Exception e) {
                throw new IllegalArgumentException("路网文件加载失败: " + path, e);
            }
        }
        String source = options.getOrDefault("network-source", "auto").trim().toLowerCase(java.util.Locale.ROOT);
        if ("synthetic".equals(source) && !"dump-network".equals(mode)) {
            throw new IllegalArgumentException("造数器只能使用真实 ODS 键，禁止合成路网（--network-source=synthetic 仅用于 dump-network）");
        }
        boolean wantDb = "db".equals(source) || "auto".equals(source)
                || (!"dump-network".equals(mode) && options.get("jdbc-url") != null
                    && !options.get("jdbc-url").trim().isEmpty());
        if (wantDb) {
            if (options.get("jdbc-url") == null || options.get("jdbc-url").trim().isEmpty()) {
                if ("dump-network".equals(mode)) {
                    return RoadNetworkFactory.build(Long.parseLong(options.getOrDefault("seed", "20261202")));
                }
                throw new IllegalArgumentException("造数器只能使用真实 ODS 键：必须提供 --jdbc-url 加载真实 ODS 字典，或 --network=<真实路网.json>");
            }
            try {
                RoadNetwork fromDb = DbRoadNetworkLoader.load(options.get("jdbc-url"), options.get("jdbc-user"),
                        options.getOrDefault("jdbc-password", ""), options.getOrDefault("schema", "jl_data01"));
                if (fromDb != null) {
                    return fromDb;
                }
                throw new IllegalArgumentException("真实 ODS 字典为空或数据不足，拒绝回退合成路网");
            } catch (Exception e) {
                throw new IllegalArgumentException("从真实 ODS 加载路网失败: " + e.getMessage(), e);
            }
        }
        if ("dump-network".equals(mode)) {
            return RoadNetworkFactory.build(Long.parseLong(options.getOrDefault("seed", "20261202")));
        }
        throw new IllegalArgumentException("造数器只能使用真实 ODS 键：请使用 --network-source=db 或 --network=<真实路网.json>");
    }

    private static void dumpNetwork(RoadNetwork network, String path) throws Exception {
        File file = new File(path);
        File parent = file.getParentFile();
        if (parent != null && !parent.exists()) {
            parent.mkdirs();
        }
        try (Writer writer = new OutputStreamWriter(new FileOutputStream(file), StandardCharsets.UTF_8)) {
            writer.write(Json.mapper().writerWithDefaultPrettyPrinter().writeValueAsString(network));
        }
    }

    /** 解析可选的整数参数：缺省或空串返回 null，交给下游按库默认值处理。 */
    private static Integer intOrNull(String text) {
        if (text == null || text.trim().isEmpty()) {
            return null;
        }
        return Integer.valueOf(text.trim());
    }

    private static Map<String, String> parse(String[] args) {
        Map<String, String> map = new HashMap<String, String>();
        for (int i = 0; i < args.length; i++) {
            String arg = args[i];
            if (!arg.startsWith("--")) {
                continue;
            }
            String body = arg.substring(2);
            int eq = body.indexOf('=');
            if (eq > 0) {
                map.put(body.substring(0, eq), body.substring(eq + 1));
            } else if (i + 1 < args.length && !args[i + 1].startsWith("--")) {
                map.put(body, args[++i]);
            } else {
                map.put(body, "true");
            }
        }
        return map;
    }

    /** 该行程是否与车辆已有时间线重叠（entry 早于该车上一趟结束即视为重叠）。 */
    private static boolean overlaps(TripPlan plan, Map<String, Instant> busyUntil) {
        if (plan == null || plan.getVehicle() == null) {
            return false;
        }
        Instant busy = busyUntil.get(plan.getVehicle().getPlateCore());
        return busy != null && plan.getEntryTime().isBefore(busy);
    }
}
