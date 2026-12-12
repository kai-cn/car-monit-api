package com.ruoyi.flink.archive;

import com.ruoyi.contract.json.JsonParser;
import com.ruoyi.contract.json.JsonValue;
import com.ruoyi.contract.validate.SourceRegistry;
import com.ruoyi.contract.validate.SourceSpec;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 从附录 D 注册表加载 {@link SourceRegistry}。
 *
 * <p>为什么不放在 {@code unified-contract} 里：契约模块刻意保持零 I/O，加载属于调用方
 * （API 启动、Flink 作业、CLI），这样 TaskManager 里不会反复读同一个 JSON。
 *
 * <p>注册表是唯一来源：未登记来源返回 null，作业侧 fail-closed 进 DLQ，不做"先收后补"。
 *
 * @author A-流
 * @since T-05
 */
public final class SourceRegistryLoader {

    private SourceRegistryLoader() {
        // 工具类
    }

    /**
     * 读取注册表。
     *
     * @param path 附录 D JSON 路径
     * @return 注册表
     * @throws IOException 读失败或结构不合法
     */
    public static SourceRegistry load(Path path) throws IOException {
        String text = new String(Files.readAllBytes(path), StandardCharsets.UTF_8);
        return parse(text);
    }

    /**
     * 解析注册表文本（便于单测注入）。
     *
     * @param text JSON
     * @return 注册表
     */
    public static SourceRegistry parse(String text) {
        JsonValue root = JsonParser.parse(text);
        JsonValue sources = root.get("sources");
        if (sources == null || !sources.isArray()) {
            throw new IllegalArgumentException("注册表缺少 sources 数组");
        }
        Map<String, SourceSpec> byKey = new LinkedHashMap<String, SourceSpec>();
        for (JsonValue item : sources.asArray()) {
            String system = str(item.get("sourceSystem"));
            String type = str(item.get("sourceEventType"));
            if (system == null || type == null) {
                continue;
            }
            List<String> primaryKey = strings(item.get("primaryKey"), "columns");
            String encoding = str(item.get("primaryKey") == null
                    ? null : item.get("primaryKey").get("encoding"));
            boolean rawKey = "raw".equalsIgnoreCase(encoding);
            List<String> operations = strings(item.get("operations"), "supported");
            String timezone = str(item.get("businessTime") == null
                    ? null : item.get("businessTime").get("timezone"));
            String plateColumn = str(item.get("plate") == null
                    ? null : item.get("plate").get("column"));
            byKey.put(system + "." + type, new SourceSpec(
                    system, type, primaryKey, rawKey, operations, timezone, plateColumn));
        }
        return new SourceRegistry(byKey);
    }

    private static String str(JsonValue value) {
        if (value == null || value.isNull() || !value.isString()) {
            return null;
        }
        String text = value.asString();
        return text == null || text.isEmpty() ? null : text;
    }

    private static List<String> strings(JsonValue parent, String field) {
        List<String> result = new ArrayList<String>();
        if (parent == null || !parent.isObject()) {
            return result;
        }
        JsonValue array = parent.get(field);
        if (array == null || !array.isArray()) {
            return result;
        }
        for (JsonValue item : array.asArray()) {
            if (item.isString()) {
                result.add(item.asString());
            }
        }
        return result;
    }
}
