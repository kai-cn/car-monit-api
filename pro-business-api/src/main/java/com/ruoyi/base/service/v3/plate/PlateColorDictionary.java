package com.ruoyi.base.service.v3.plate;

import com.ruoyi.base.service.v3.config.TrafficV3Properties;
import lombok.extern.slf4j.Slf4j;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

import jakarta.annotation.PostConstruct;
import javax.sql.DataSource;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * 车牌颜色字典（只读副本：GaussDB {@code jl_data01.dim_plate_color}）。
 *
 * <p><b>T-11 变更</b>：原先本类直连 MySQL {@code carmonitdb.sys_dict_type/sys_dict_data}，
 * 是 API 进程里最后一个 MySQL 读点。迁写后字典由独立进程 {@code dws-worker} 的
 * {@code plate-color} 作业同步到 GaussDB，本类改读该表——单一事实源仍是 MySQL，
 * 但 API 进程不再持有任何 MySQL 连接。</p>
 *
 * <p>加载策略不变：启动加载 + 每 5 分钟定时刷新 + 内存原子快照；读库失败保留上一次
 * 成功快照。**代码内仍不维护颜色码兜底表**；若从未加载成功，所有颜色码视为未知（-1）。</p>
 *
 * <p>去掉了原先的 {@code @LeaderOnly}：那是给"每个副本都去连 MySQL"设计的，
 * 只有 leader 刷新会让 follower 的字典永远为空。现在读的是本进程的 GaussDB 连接，
 * 每个副本各自刷新自己的缓存才是对的。</p>
 */
@Slf4j
@Component
public class PlateColorDictionary {

    private static final String QUERY_SQL =
            "SELECT code, name FROM %s.dim_plate_color WHERE dict_type = ? ORDER BY sort, code";

    private final TrafficV3Properties properties;
    private final JdbcTemplate jdbc;
    private final AtomicBoolean refreshing = new AtomicBoolean(false);

    private volatile Snapshot snapshot = Snapshot.empty();

    public PlateColorDictionary(TrafficV3Properties properties, DataSource dataSource) {
        this.properties = properties;
        this.jdbc = new JdbcTemplate(dataSource);
        this.jdbc.setQueryTimeout(3);
    }

    @PostConstruct
    public void init() {
        refresh();
    }

    /**
     * 定时刷新；与启动加载共用同一逻辑。刷新失败保留旧快照。
     */
    @Scheduled(fixedDelayString = "${traffic.plate.color.dict.refresh-interval-ms:300000}")
    public void scheduledRefresh() {
        refresh();
    }

    public synchronized void refresh() {
        TrafficV3Properties.Plate.Color.Dict config = properties.getPlate().getColor().getDict();
        if (config == null || !config.isEnabled()) {
            log.warn("[V3车牌] plate_color 字典加载已关闭（traffic.plate.color.dict.enabled=false）");
            return;
        }
        if (!refreshing.compareAndSet(false, true)) {
            return;
        }
        try {
            String schema = config.getSchema();
            if (schema == null || !schema.matches("[A-Za-z_][A-Za-z0-9_]{0,62}")) {
                log.error("[V3车牌] 非法 schema: {}，保留旧快照", schema);
                return;
            }
            List<Map<String, Object>> rows = jdbc.queryForList(
                    String.format(QUERY_SQL, schema), config.getDictType());
            Map<Integer, String> codeToName = new LinkedHashMap<>();
            for (Map<String, Object> row : rows) {
                Object codeValue = row.get("code");
                Object nameValue = row.get("name");
                if (codeValue == null || nameValue == null) {
                    continue;
                }
                String label = String.valueOf(nameValue).trim();
                if (label.isEmpty()) {
                    continue;
                }
                try {
                    codeToName.put(((Number) codeValue).intValue(), label);
                } catch (ClassCastException e) {
                    log.warn("[V3车牌] 忽略非数字颜色码: code={}, name={}", codeValue, label);
                }
            }

            if (codeToName.isEmpty()) {
                // 首次启动时 worker 可能还没同步过：这是"暂时没有"，不是"字典错了"。
                log.warn("[V3车牌] plate_color 字典为空，保留旧快照（当前 {} 个码）；"
                        + "确认 dws-worker 的 plate-color 作业已跑过", snapshot.codeToName.size());
                return;
            }

            Snapshot next = buildSnapshot(codeToName);
            snapshot = next;
            log.info("[V3车牌] plate_color 字典已加载: type={}, entries={}, codeToName={}",
                    config.getDictType(), next.codeToName.size(), next.codeToName);
        } catch (Exception e) {
            log.error("[V3车牌] plate_color 字典加载失败，保留旧快照（当前 {} 个码）: {}",
                    snapshot.codeToName.size(), e.getMessage());
        } finally {
            refreshing.set(false);
        }
    }

    /** 颜色码是否合法（0 的合法性同样来自字典，不再硬编码） */
    public boolean isValidCode(int code) {
        return snapshot.codeToName.containsKey(code);
    }

    /** 旧格式颜色词 -> 枚举码；无映射返回 -1 */
    public int codeForWord(String word) {
        if (word == null) {
            return -1;
        }
        Integer code = snapshot.wordToCode.get(word);
        return code == null ? -1 : code;
    }

    /** 匹配车牌末尾的颜色词（按长度倒序，最长匹配优先）；无匹配返回 null */
    public String matchSuffix(String normalizedPlate) {
        if (normalizedPlate == null || normalizedPlate.isEmpty()) {
            return null;
        }
        for (String alias : snapshot.aliases) {
            if (normalizedPlate.endsWith(alias)) {
                return alias;
            }
        }
        return null;
    }

    /** 颜色码 -> 字典名称；未知返回"未知" */
    public String displayName(int code) {
        if (code < 0) {
            return "未知";
        }
        String name = snapshot.codeToName.get(code);
        return name == null ? "未知" : name;
    }

    /**
     * 导出展示名：合法码用字典名称；未知码保留原码提示，如"未知(99)"；空值"未知"。
     */
    public String displayName(int code, String rawColor) {
        if (code >= 0) {
            String name = snapshot.codeToName.get(code);
            return name == null ? "未知" : name;
        }
        if (rawColor == null || rawColor.trim().isEmpty()) {
            return "未知";
        }
        return "未知(" + rawColor.trim() + ")";
    }

    public boolean isLoaded() {
        return !snapshot.codeToName.isEmpty();
    }

    public Map<Integer, String> getCodeToName() {
        return snapshot.codeToName;
    }

    private Snapshot buildSnapshot(Map<Integer, String> codeToName) {
        Map<String, Integer> wordToCode = new LinkedHashMap<>();
        List<String> aliases = new ArrayList<>();
        for (Map.Entry<Integer, String> entry : codeToName.entrySet()) {
            String label = entry.getValue();
            addAlias(wordToCode, aliases, label, entry.getKey());

            String withoutSuffix = label.endsWith("底黑字")
                    ? label.substring(0, label.length() - "底黑字".length()).trim()
                    : label;
            if (!withoutSuffix.isEmpty()) {
                addAlias(wordToCode, aliases, withoutSuffix, entry.getKey());
            }
            if (withoutSuffix.endsWith("色") && withoutSuffix.length() > 1) {
                addAlias(wordToCode, aliases, withoutSuffix.substring(0, withoutSuffix.length() - 1),
                        entry.getKey());
            }
            // "黄绿双拼底黑字"额外兼容常见简写"黄绿"
            if (label.contains("黄绿")) {
                addAlias(wordToCode, aliases, "黄绿", entry.getKey());
            }
        }
        aliases.sort(Comparator.comparingInt(String::length).reversed());
        return new Snapshot(codeToName, wordToCode, aliases);
    }

    private void addAlias(Map<String, Integer> wordToCode, List<String> aliases,
                          String alias, int code) {
        if (alias == null || alias.trim().isEmpty()) {
            return;
        }
        String key = alias.trim();
        if (!wordToCode.containsKey(key)) {
            wordToCode.put(key, code);
            aliases.add(key);
        }
    }

    private static class Snapshot {
        private final Map<Integer, String> codeToName;
        private final Map<String, Integer> wordToCode;
        private final List<String> aliases;

        private Snapshot(Map<Integer, String> codeToName,
                         Map<String, Integer> wordToCode,
                         List<String> aliases) {
            this.codeToName = Collections.unmodifiableMap(new LinkedHashMap<>(codeToName));
            this.wordToCode = Collections.unmodifiableMap(new LinkedHashMap<>(wordToCode));
            this.aliases = Collections.unmodifiableList(new ArrayList<>(aliases));
        }

        private static Snapshot empty() {
            return new Snapshot(Collections.<Integer, String>emptyMap(),
                    Collections.<String, Integer>emptyMap(),
                    Collections.<String>emptyList());
        }
    }
}
