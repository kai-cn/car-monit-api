package com.ruoyi.simulator;

import com.ruoyi.simulator.generator.SimulatedEvent;
import com.ruoyi.simulator.generator.SimulatedJourney;
import com.ruoyi.simulator.generator.TrafficEventGenerator;
import com.ruoyi.simulator.network.HighwayNetwork;
import com.ruoyi.simulator.network.NetworkFactory;
import com.ruoyi.simulator.producer.KafkaFlowProducer;
import com.ruoyi.simulator.producer.RedisDictionaryBootstrapper;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.BufferedWriter;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/** 模拟器入口：路网 -> 字典 -> 事件生成 -> NDJSON/Kafka。 */
public final class IotSimulatorMain {

    private static final Logger LOG = LoggerFactory.getLogger(IotSimulatorMain.class);

    private IotSimulatorMain() {
    }

    public static void main(String[] args) {
        SimulatorConfig config;
        try {
            config = SimulatorConfig.parse(args);
        } catch (Exception e) {
            System.err.println("参数解析失败: " + e.getMessage());
            System.err.println(SimulatorConfig.usage());
            System.exit(2);
            return;
        }

        try {
            run(config);
        } catch (Exception e) {
            LOG.error("[模拟器] 执行失败", e);
            System.exit(1);
        }
    }

    private static void run(SimulatorConfig config) throws Exception {
        HighwayNetwork network = NetworkFactory.createDefault();
        System.out.println("[模拟器] 路网: nodes=" + network.getNodes().size()
                + ", gantries=" + network.getGantries().size()
                + ", stations=" + network.getStations().size());

        if (config.isBootstrapDictionary()) {
            try {
                new RedisDictionaryBootstrapper(config.getRedisUri()).bootstrap(network);
            } catch (Exception e) {
                LOG.warn("[模拟器] Redis 字典写入失败，继续生成事件: {}", e.getMessage());
            }
        }

        TrafficEventGenerator generator = new TrafficEventGenerator(
                network, config.getSeed(), config.getFormat());
        long baseTime = System.currentTimeMillis() - config.getBaseTimeOffsetMinutes() * 60_000L;
        List<SimulatedJourney> journeys = generator.generate(config.getJourneys(), baseTime);

        List<SimulatedEvent> events = new ArrayList<>();
        Set<String> plates = new HashSet<>();
        long latest = Long.MIN_VALUE;
        for (SimulatedJourney journey : journeys) {
            plates.add(journey.getPlate());
            events.addAll(journey.getEvents());
            latest = Math.max(latest, journey.getEndTime());
        }

        System.out.println("[模拟器] 生成: journeys=" + journeys.size()
                + ", events=" + events.size()
                + ", versions=" + plates.size()
                + ", format=" + config.getFormat()
                + ", latestEventTime=" + latest);

        if (config.getOut() != null && !config.getOut().trim().isEmpty()) {
            long written = writeNdjson(config.getOut(), journeys);
            System.out.println("[模拟器] 已写入 NDJSON: " + config.getOut() + " (" + written + " 行)");
        } else {
            long sent;
            try (KafkaFlowProducer producer = new KafkaFlowProducer(
                    config.getBootstrapServers(), config.getTopic())) {
                sent = producer.produce(events, config.getRate(), config.getDuplicateRatio());
            }
            System.out.println("[模拟器] Kafka 发送完成: topic=" + config.getTopic()
                    + ", sent=" + sent);
        }

        if (!journeys.isEmpty()) {
            SimulatedJourney sample = journeys.get(0);
            System.out.println("[模拟器] 示例行程: plate=" + sample.getPlate()
                    + ", points=" + sample.expectedPointCount()
                    + ", gantries=" + (sample.expectedPointCount() - 2) / 2
                    + ", totalKm=" + String.format("%.2f", sample.getTotalKm()));
        }
    }

    private static long writeNdjson(String out, List<SimulatedJourney> journeys) throws Exception {
        Path path = Paths.get(out);
        Path parent = path.getParent();
        if (parent != null) {
            Files.createDirectories(parent);
        }
        long lines = 0;
        try (BufferedWriter writer = Files.newBufferedWriter(path, StandardCharsets.UTF_8)) {
            for (SimulatedJourney journey : journeys) {
                for (SimulatedEvent event : journey.getEvents()) {
                    writer.write(event.getJson());
                    writer.newLine();
                    lines++;
                }
            }
        }
        return lines;
    }
}
