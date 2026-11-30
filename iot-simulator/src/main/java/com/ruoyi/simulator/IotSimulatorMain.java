package com.ruoyi.simulator;

import com.ruoyi.simulator.generator.SimulatedJourney;
import com.ruoyi.simulator.generator.TrafficEventGenerator;
import com.ruoyi.simulator.network.HighwayNetwork;
import com.ruoyi.simulator.network.NetworkFactory;
import com.ruoyi.simulator.producer.KafkaFlowProducer;
import com.ruoyi.simulator.producer.RedisDictionaryBootstrapper;

import java.io.BufferedWriter;
import java.io.FileOutputStream;
import java.io.OutputStreamWriter;
import java.nio.charset.StandardCharsets;
import java.util.List;

/**
 * IoTDA 数据流模拟器入口。
 *
 * <pre>
 * java -jar iot-simulator.jar --journeys 1000 --rate 500
 * </pre>
 */
public final class IotSimulatorMain {

    private IotSimulatorMain() {
    }

    public static void main(String[] args) {
        try {
            SimulatorConfig config = SimulatorConfig.parse(args);
            HighwayNetwork network = NetworkFactory.createDefault();
            System.out.println("仿真路网: nodes=" + network.allNodes().size()
                    + ", gantries=" + network.gantries().size()
                    + ", stations=" + network.stations().size());

            if (config.bootstrapDictionary) {
                new RedisDictionaryBootstrapper(config.redisUri).bootstrap(network);
            }

            long baseTime = System.currentTimeMillis() - config.baseTimeOffsetMinutes * 60_000L;
            TrafficEventGenerator generator = new TrafficEventGenerator(
                    network, config.seed, config.format);
            List<SimulatedJourney> journeys = generator.generate(config.journeys, baseTime);
            int events = 0;
            double minKm = Double.MAX_VALUE;
            double maxKm = 0;
            int gantries = 0;
            for (SimulatedJourney journey : journeys) {
                events += journey.getEvents().size();
                minKm = Math.min(minKm, journey.getTotalKm());
                maxKm = Math.max(maxKm, journey.getTotalKm());
                gantries += journey.getGantries().size();
            }
            System.out.println("生成完成: journeys=" + journeys.size() + ", events=" + events
                    + ", distanceKm=" + String.format("%.1f..%.1f", minKm, maxKm)
                    + ", gantries/journey≈" + String.format("%.1f", gantries * 1.0 / journeys.size()));
            if (!journeys.isEmpty()) {
                SimulatedJourney sample = journeys.get(0);
                System.out.println("样例: plate=" + sample.getPlate()
                        + ", " + sample.getEntryStation().getName()
                        + " -> " + sample.getExitStation().getName()
                        + ", points=" + sample.expectedPointCount()
                        + ", km=" + String.format("%.1f", sample.getTotalKm()));
            }

            if (config.out != null && !config.out.trim().isEmpty()) {
                writeJsonLines(config.out, journeys);
                System.out.println("JSONL 已写入 " + config.out);
                return;
            }
            try (KafkaFlowProducer producer = new KafkaFlowProducer(
                    config.bootstrapServers, config.topic, config.rate,
                    config.duplicateRatio, config.seed)) {
                producer.send(journeys);
            }
        } catch (Exception e) {
            System.err.println("模拟器执行失败: " + e.getMessage());
            e.printStackTrace();
            System.exit(1);
        }
    }

    private static void writeJsonLines(String path, List<SimulatedJourney> journeys)
            throws Exception {
        try (BufferedWriter writer = new BufferedWriter(new OutputStreamWriter(
                new FileOutputStream(path), StandardCharsets.UTF_8))) {
            for (SimulatedJourney journey : journeys) {
                for (com.ruoyi.simulator.generator.SimulatedEvent event : journey.getEvents()) {
                    writer.write(event.getJson());
                    writer.newLine();
                }
            }
        }
    }
}
