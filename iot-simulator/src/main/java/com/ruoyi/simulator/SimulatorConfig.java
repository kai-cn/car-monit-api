package com.ruoyi.simulator;

/**
 * 模拟器命令行配置。
 */
public class SimulatorConfig {

    String bootstrapServers = env("KAFKA_BOOTSTRAP_SERVERS", "127.0.0.1:9092");
    String topic = env("SIMULATOR_TOPIC", "device-raw-data");
    String redisUri = env("REDIS_URI", "redis://127.0.0.1:6379/0");
    int journeys = 100;
    long seed = 42L;
    String format = "legacy";
    long rate = 0L;
    double duplicateRatio = 0.01;
    boolean bootstrapDictionary = true;
    int baseTimeOffsetMinutes = 360;
    String out = "";

    static SimulatorConfig parse(String[] args) {
        SimulatorConfig config = new SimulatorConfig();
        for (int i = 0; i < args.length; i++) {
            String arg = args[i];
            if ("--help".equals(arg) || "-h".equals(arg)) {
                printUsage();
                System.exit(0);
            }
            if (!arg.startsWith("--")) {
                continue;
            }
            String key;
            String value;
            int eq = arg.indexOf('=');
            if (eq > 2) {
                key = arg.substring(2, eq);
                value = arg.substring(eq + 1);
            } else {
                key = arg.substring(2);
                if (i + 1 >= args.length) {
                    throw new IllegalArgumentException("参数缺少值: " + arg);
                }
                value = args[++i];
            }
            switch (key) {
                case "bootstrap-servers":
                    config.bootstrapServers = value;
                    break;
                case "topic":
                    config.topic = value;
                    break;
                case "redis-uri":
                    config.redisUri = value;
                    break;
                case "journeys":
                    config.journeys = Integer.parseInt(value);
                    break;
                case "seed":
                    config.seed = Long.parseLong(value);
                    break;
                case "format":
                    config.format = value;
                    break;
                case "rate":
                    config.rate = Long.parseLong(value);
                    break;
                case "duplicate-ratio":
                    config.duplicateRatio = Double.parseDouble(value);
                    break;
                case "bootstrap-dictionary":
                    config.bootstrapDictionary = Boolean.parseBoolean(value);
                    break;
                case "base-time-offset-minutes":
                    config.baseTimeOffsetMinutes = Integer.parseInt(value);
                    break;
                case "out":
                    config.out = value;
                    break;
                default:
                    throw new IllegalArgumentException("未知参数: --" + key);
            }
        }
        config.validate();
        return config;
    }

    void validate() {
        if (journeys <= 0 || journeys > 1_000_000) {
            throw new IllegalArgumentException("journeys 必须在 1..1000000");
        }
        if (!"legacy".equalsIgnoreCase(format) && !"standard".equalsIgnoreCase(format)) {
            throw new IllegalArgumentException("format 只支持 legacy/standard");
        }
        if (duplicateRatio < 0 || duplicateRatio > 1) {
            throw new IllegalArgumentException("duplicate-ratio 必须在 0..1");
        }
        if (rate < 0) {
            throw new IllegalArgumentException("rate 不能为负");
        }
        if (baseTimeOffsetMinutes < 60) {
            throw new IllegalArgumentException("base-time-offset-minutes 至少 60，避免产生未来时间");
        }
    }

    static void printUsage() {
        System.out.println("IoTDA 高速流水模拟器\n"
                + "  --bootstrap-servers <host:port>   Kafka 地址，默认 127.0.0.1:9092\n"
                + "  --topic <topic>                   目标 Topic，默认 device-raw-data\n"
                + "  --redis-uri <uri>                 Redis 位置字典地址，默认 redis://127.0.0.1:6379/0\n"
                + "  --journeys <n>                    生成行程数，默认 100\n"
                + "  --seed <n>                        随机种子，默认 42（可复现）\n"
                + "  --format <legacy|standard>        消息契约，默认 legacy\n"
                + "  --rate <events/s>                 生产限速，0=不限速\n"
                + "  --duplicate-ratio <0..1>          重复消息比例，默认 0.01\n"
                + "  --bootstrap-dictionary <bool>     是否写 Redis 位置字典，默认 true\n"
                + "  --base-time-offset-minutes <n>    事件基准时间距现在分钟数，默认 360\n"
                + "  --out <file>                      只生成 JSONL 文件，不发送 Kafka\n");
    }

    private static String env(String name, String defaultValue) {
        String value = System.getenv(name);
        return value == null || value.trim().isEmpty() ? defaultValue : value.trim();
    }
}
