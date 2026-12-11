package com.ruoyi.contract.cli;

import com.ruoyi.contract.hash.PayloadHasher;
import com.ruoyi.contract.jcs.Jcs;
import com.ruoyi.contract.jcs.JcsException;
import com.ruoyi.contract.json.JsonParseException;
import com.ruoyi.contract.json.JsonParser;
import com.ruoyi.contract.json.JsonValue;
import com.ruoyi.contract.validate.EventValidator;
import com.ruoyi.contract.validate.Issue;
import com.ruoyi.contract.validate.SourceRegistry;
import com.ruoyi.contract.validate.SourceSpec;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.PrintStream;
import java.nio.charset.Charset;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 跨语言对拍命令行：一行输入一条 JSON，一行输出一条结果。
 *
 * <p><b>为什么是 CLI 而不是 JUnit 里读文件</b>：对拍的另一端是 Python，中间必须有一个
 * 进程边界。把边界做成"NDJSON 进、NDJSON 出"，测试就能一次性喂 1 万组随机数，
 * 而不是启动 1 万个 JVM。也让 Flink 侧在没接依赖之前就能用同一个入口自证。
 *
 * <p>输出用 JCS 规范化后的 JSON：键有序、数字格式确定，Python 侧直接 {@code json.loads}
 * 即可，不需要为"Java 输出格式"再写一层解析。
 *
 * <p>用法：
 * <pre>
 *   java -cp target/classes com.ruoyi.contract.cli.ParityCli canon
 *   java -cp target/classes com.ruoyi.contract.cli.ParityCli hash
 *   java -cp target/classes com.ruoyi.contract.cli.ParityCli validate \
 *        --registry ../../docs/unified-platform/appendix/D-来源注册表.json
 * </pre>
 *
 * @author A-契约
 * @since T-01
 */
public final class ParityCli {

    private static final Charset UTF_8 = Charset.forName("UTF-8");

    private ParityCli() {
        // 命令行入口
    }

    public static void main(String[] args) throws IOException {
        if (args.length == 0) {
            System.err.println("用法: ParityCli <canon|hash|validate> [--registry <path>]");
            System.exit(2);
        }
        String mode = args[0];
        Path registryPath = null;
        for (int i = 1; i < args.length; i++) {
            if ("--registry".equals(args[i]) && i + 1 < args.length) {
                registryPath = Paths.get(args[++i]);
            }
        }

        EventValidator validator = null;
        if ("validate".equals(mode)) {
            if (registryPath == null) {
                System.err.println("validate 模式需要 --registry <path>");
                System.exit(2);
            }
            validator = new EventValidator(loadRegistry(registryPath), true);
        }

        BufferedReader reader = new BufferedReader(new InputStreamReader(System.in, UTF_8));
        PrintStream out = new PrintStream(System.out, false, "UTF-8");
        String line;
        while ((line = reader.readLine()) != null) {
            if (line.trim().isEmpty()) {
                continue;
            }
            out.println(handle(mode, line, validator));
        }
        out.flush();
    }

    /**
     * 处理一行输入，返回一行 JSON。
     *
     * <p>任何异常都转成 {@code {"error":...}} 而不是让进程退出：一条坏样本不能让
     * 剩下 9999 条对拍样本失去意义。
     */
    static String handle(String mode, String line, EventValidator validator) {
        try {
            JsonValue value = JsonParser.parse(line);
            if ("canon".equals(mode)) {
                Map<String, JsonValue> result = new LinkedHashMap<String, JsonValue>();
                result.put("canonical", JsonValue.of(Jcs.canonicalize(value)));
                return Jcs.canonicalize(JsonValue.object(result));
            }
            if ("hash".equals(mode)) {
                Map<String, JsonValue> result = new LinkedHashMap<String, JsonValue>();
                result.put("hash", JsonValue.of(PayloadHasher.payloadHash(value)));
                return Jcs.canonicalize(JsonValue.object(result));
            }
            if ("validate".equals(mode)) {
                List<Issue> issues = validator.validate(value);
                Map<String, JsonValue> result = new LinkedHashMap<String, JsonValue>();
                result.put("ok", JsonValue.of(EventValidator.passed(issues)));
                result.put("codes", toArray(EventValidator.errorCodes(issues)));
                result.put("warns", toArray(EventValidator.warnCodes(issues)));
                return Jcs.canonicalize(JsonValue.object(result));
            }
            return error("未知模式: " + mode);
        } catch (JsonParseException e) {
            return error("JSON 解析失败: " + e.getMessage());
        } catch (JcsException e) {
            return error("JCS 失败: " + e.getMessage());
        } catch (RuntimeException e) {
            return error(e.getClass().getSimpleName() + ": " + e.getMessage());
        }
    }

    private static JsonValue toArray(List<String> values) {
        List<JsonValue> items = new ArrayList<JsonValue>(values.size());
        for (String value : values) {
            items.add(JsonValue.of(value));
        }
        return JsonValue.array(items);
    }

    private static String error(String message) {
        Map<String, JsonValue> result = new LinkedHashMap<String, JsonValue>();
        result.put("error", JsonValue.of(message));
        return Jcs.canonicalize(JsonValue.object(result));
    }

    /**
     * 从附录 D 加载来源注册表。
     *
     * @param path JSON 路径
     * @return 注册表
     * @throws IOException 读取失败
     */
    public static SourceRegistry loadRegistry(Path path) throws IOException {
        String text = new String(Files.readAllBytes(path), UTF_8);
        JsonValue root = JsonParser.parse(text);
        JsonValue sources = root.get("sources");
        Map<String, SourceSpec> map = new LinkedHashMap<String, SourceSpec>();
        if (sources != null && sources.isArray()) {
            for (JsonValue item : sources.asArray()) {
                String system = text(item.get("sourceSystem"));
                String eventType = text(item.get("sourceEventType"));
                if (system == null || eventType == null) {
                    continue;
                }
                JsonValue pk = item.get("primaryKey");
                List<String> columns = strings(pk == null ? null : pk.get("columns"));
                String encoding = pk == null ? null : text(pk.get("encoding"));
                List<String> operations = strings(
                        item.get("operations") == null ? null : item.get("operations").get("supported"));
                JsonValue businessTime = item.get("businessTime");
                String timezone = businessTime == null ? null : text(businessTime.get("timezone"));
                JsonValue plate = item.get("plate");
                String plateColumn = plate == null ? null : text(plate.get("column"));
                SourceSpec spec = new SourceSpec(system, eventType, columns,
                        encoding == null || "raw".equals(encoding), operations, timezone, plateColumn);
                map.put(spec.key(), spec);
            }
        }
        return new SourceRegistry(map);
    }

    private static String text(JsonValue value) {
        return value != null && value.isString() ? value.asString() : null;
    }

    private static List<String> strings(JsonValue array) {
        List<String> out = new ArrayList<String>();
        if (array != null && array.isArray()) {
            for (JsonValue item : array.asArray()) {
                if (item.isString()) {
                    out.add(item.asString());
                }
            }
        }
        return out;
    }
}
