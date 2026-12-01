package com.ruoyi.simulator;

/** 模拟器命令行参数。 */
public class SimulatorConfig {

    private int journeys = 20;
    private double rate = 0.0;
    private String topic = "device-raw-data";
    private String bootstrapServers = "127.0.0.1:9092";
    private String redisUri = "redis://127.0.0.1:6379/0";
    private String format = "legacy";
    private double duplicateRatio = 0.0;
    private long baseTimeOffsetMinutes = 360L;
    private long seed = 7L;
    private boolean bootstrapDictionary = true;
    private String out = "";

    public static SimulatorConfig parse(String[] args) {
        SimulatorConfig config = new SimulatorConfig();
        if (args == null) {
            return config;
        }
        for (int i = 0; i < args.length; i++) {
            String arg = args[i];
            if (arg == null || arg.trim().isEmpty()) {
                continue;
            }
            if (!arg.startsWith("--")) {
                throw new IllegalArgumentException("无法识别的参数: " + arg);
            }
            String key;
            String value;
            int equalsIndex = arg.indexOf('=');
            if (equalsIndex >= 0) {
                key = arg.substring(2, equalsIndex);
                value = arg.substring(equalsIndex + 1);
            } else {
                key = arg.substring(2);
                if (i + 1 < args.length && !args[i + 1].startsWith("--")) {
                    value = args[++i];
                } else {
                    value = "true";
                }
            }
            config.apply(key, value);
        }
        config.validate();
        return config;
    }

    private void apply(String key, String value) {
        switch (key) {
            case "journeys":
                journeys = Integer.parseInt(value);
                break;
            case "rate":
                rate = Double.parseDouble(value);
                break;
            case "topic":
                topic = value;
                break;
            case "bootstrap-servers":
                bootstrapServers = value;
                break;
            case "redis-uri":
                redisUri = value;
                break;
            case "format":
                format = value;
                break;
            case "duplicate-ratio":
                duplicateRatio = Double.parseDouble(value);
                break;
            case "base-time-offset-minutes":
                baseTimeOffsetMinutes = Long.parseLong(value);
                break;
            case "seed":
                seed = Long.parseLong(value);
                break;
            case "bootstrap-dictionary":
                bootstrapDictionary = Boolean.parseBoolean(value);
                break;
            case "out":
                out = value;
                break;
            default:
                throw new IllegalArgumentException("未知参数: --" + key);
        }
    }

    private void validate() {
        if (journeys < 0) {
            throw new IllegalArgumentException("--journeys 不能为负");
        }
        if (rate < 0) {
            throw new IllegalArgumentException("--rate 不能为负");
        }
        if (duplicateRatio < 0 || duplicateRatio > 1) {
            throw new IllegalArgumentException("--duplicate-ratio 必须位于 [0,1]");
        }
        if (!"legacy".equalsIgnoreCase(format) && !"standard".equalsIgnoreCase(format)) {
            throw new IllegalArgumentException("--format 仅支持 legacy/standard");
        }
        format = format.toLowerCase();
        if (out == null) {
            out = "";
        }
    }

    public int getJourneys() {
        return journeys;
    }

    public double getRate() {
        return rate;
    }

    public String getTopic() {
        return topic;
    }

    public String getBootstrapServers() {
        return bootstrapServers;
    }

    public String getRedisUri() {
        return redisUri;
    }

    public String getFormat() {
        return format;
    }

    public double getDuplicateRatio() {
        return duplicateRatio;
    }

    public long getBaseTimeOffsetMinutes() {
        return baseTimeOffsetMinutes;
    }

    public long getSeed() {
        return seed;
    }

    public boolean isBootstrapDictionary() {
        return bootstrapDictionary;
    }

    public boolean getBootstrapDictionary() {
        return bootstrapDictionary;
    }

    public String getOut() {
        return out;
    }

    public static String usage() {
        return "用法: java -jar iot-simulator.jar [options]\n"
                + "  --journeys=20                     生成行程数\n"
                + "  --rate=0                          发送速率 events/s，0 不限速\n"
                + "  --topic=device-raw-data           Kafka topic\n"
                + "  --bootstrap-servers=127.0.0.1:9092 Kafka 地址\n"
                + "  --redis-uri=redis://127.0.0.1:6379/0 Redis 地址\n"
                + "  --format=legacy                   legacy|standard\n"
                + "  --duplicate-ratio=0               重复发送比例\n"
                + "  --base-time-offset-minutes=360    事件基准时间 = now - offset\n"
                + "  --seed=7                          随机种子\n"
                + "  --bootstrap-dictionary=true       是否写入 Redis 字典\n"
                + "  --out=                            非空时只写 NDJSON 文件，不连 Kafka";
    }
}
