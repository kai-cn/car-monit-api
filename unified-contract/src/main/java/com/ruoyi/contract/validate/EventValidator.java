package com.ruoyi.contract.validate;

import com.ruoyi.contract.hash.PayloadHasher;
import com.ruoyi.contract.jcs.Jcs;
import com.ruoyi.contract.jcs.JcsException;
import com.ruoyi.contract.json.JsonValue;

import java.time.DateTimeException;
import java.time.Duration;
import java.time.OffsetDateTime;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.time.format.DateTimeParseException;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Map;

/**
 * 事件信封校验器：结构之外的 E/V/T/H/P 五组规则。
 *
 * <p><b>与 Python 权威实现的关系</b>：规则码、判定顺序、级别逐条对齐
 * {@code tools/unified-platform/validate_events.py}。两侧对同一份事件的
 * "收/拒 + 码"必须一致，否则会出现 Java 侧放行、Python 侧进死信，
 * 而对账只能看到行数差。
 *
 * <p><b>不做什么</b>：S004/S005（JSON Schema 结构校验）。那部分由生成出来的
 * schema 与各语言的 schema 引擎负责，本模块零依赖，装不下一个 Draft 2020-12 实现。
 * 边界写在 {@link #validate(JsonValue)} 的注释里，避免有人以为"Java 没报 S005 就是通过了"。
 *
 * <p><b>顺序有意义</b>：S002 失败直接返回（后面的规则都依赖来源），其余规则全部执行并
 * 累积问题——一条事件可能同时踩 E006 与 H002，只报第一个会让人改完再踩一次。
 *
 * @author A-契约
 * @since T-01
 */
public final class EventValidator {

    /** eventTime 允许比 ingestTime 晚的上限：设备时钟漂移容忍（04 §5）。 */
    private static final Duration CLOCK_SKEW = Duration.ofMinutes(5);

    /** 迟到告警阈值：早于 7 天视为补传。 */
    private static final Duration LATE_WARN = Duration.ofDays(7);

    /** IoTDA 的历史前缀别名。注册表用 HUAWEI_IOTDA，设备上报可能用 IOTDA。 */
    private static final String IOTDA_ALIAS = "IOTDA";

    private static final String IOTDA_CANONICAL = "HUAWEI_IOTDA";

    private final SourceRegistry registry;
    private final boolean strictHash;

    /**
     * @param registry   来源注册表
     * @param strictHash true=哈希不一致是 error（H002）；false=降级为 warn（H003，仅排障用）
     */
    public EventValidator(SourceRegistry registry, boolean strictHash) {
        this.registry = registry;
        this.strictHash = strictHash;
    }

    /**
     * 校验一条事件。
     *
     * <p>覆盖规则：S001/S002/S003、E001–E008、V001/V002、T001–T006、H001–H003、P001/P002。
     * <b>不覆盖</b> S004/S005（JSON Schema），调用方必须另行做结构校验。
     *
     * @param event 事件值树
     * @return 问题列表；空列表表示通过
     */
    public List<Issue> validate(JsonValue event) {
        List<Issue> issues = new ArrayList<Issue>();

        // ---------- S: 结构 ----------
        if (event == null || !event.isObject()) {
            issues.add(Issue.error("S001", "不是 JSON 对象"));
            return issues;
        }
        JsonValue systemValue = event.get("sourceSystem");
        JsonValue typeValue = event.get("sourceEventType");
        if (systemValue == null || !systemValue.isString()
                || typeValue == null || !typeValue.isString()) {
            issues.add(Issue.error("S002", "缺少 sourceSystem / sourceEventType"));
            return issues;
        }
        String system = systemValue.asString();
        String eventType = typeValue.asString();
        SourceSpec source = registry.find(system, eventType);
        if (source == null) {
            issues.add(Issue.error("S003", "未在注册表登记的来源 " + system + "." + eventType));
            return issues;
        }

        // ---------- E: 信封 ----------
        checkEventId(event, system, eventType, issues);
        JsonValue payloadValue = event.get("payload");
        JsonValue payload = payloadValue;
        if (payload == null || !payload.isObject()) {
            issues.add(Issue.error("E004", "payload 必须是对象", "payload"));
            payload = JsonValue.object(Collections.<String, JsonValue>emptyMap());
        }
        checkSourceKey(event, source, payload, issues);
        checkOperation(event, source, payload, issues);

        // ---------- V: 版本 ----------
        checkVersion(event, issues);

        // ---------- T: 时间 ----------
        checkTime(event, source, issues);

        // ---------- H: 哈希 ----------
        checkHash(event, issues);

        // ---------- P: 车牌 ----------
        checkPlate(event, source, payload, issues);

        return issues;
    }

    private void checkEventId(JsonValue event, String system, String eventType, List<Issue> issues) {
        JsonValue idValue = event.get("eventId");
        String[] parts = idValue != null && idValue.isString() ? splitEventId(idValue.asString()) : null;
        if (parts == null) {
            issues.add(Issue.error("E001", "eventId 格式非法: " + render(idValue), "eventId"));
            return;
        }
        String prefix = IOTDA_ALIAS.equals(parts[0]) ? IOTDA_CANONICAL : parts[0];
        if (!prefix.equals(system)) {
            issues.add(Issue.error("E002",
                    "eventId 前缀 " + parts[0] + " 与 sourceSystem " + system + " 不一致", "eventId"));
        }
        if (!parts[1].equals(eventType)) {
            issues.add(Issue.error("E003",
                    "eventId 事件类型 " + parts[1] + " 与 sourceEventType " + eventType + " 不一致", "eventId"));
        }
    }

    private void checkSourceKey(JsonValue event, SourceSpec source, JsonValue payload, List<Issue> issues) {
        // DELETE 的 payload 必须为空对象（E008），主键列不在 payload 里；
        // 业务键仍在信封 sourceKey 上，由 S 组规则保证非空，这里不做推导。
        JsonValue opValue = event.get("operation");
        if (opValue != null && opValue.isString() && "DELETE".equals(opValue.asString())) {
            return;
        }
        String want = expectedSourceKey(source, payload);
        JsonValue keyValue = event.get("sourceKey");
        String actual = keyValue != null && keyValue.isString() ? keyValue.asString() : null;
        if (want == null) {
            List<String> missing = new ArrayList<String>();
            for (String column : source.primaryKeyColumns()) {
                if (!payload.has(column)) {
                    missing.add(column);
                }
            }
            issues.add(Issue.error("E005", "payload 缺少主键列 " + missing, "payload"));
            return;
        }
        if (!want.equals(actual)) {
            issues.add(Issue.error("E006",
                    "sourceKey=" + quote(actual) + " 与主键推导值 " + quote(want) + " 不一致", "sourceKey"));
        }
    }

    private void checkOperation(JsonValue event, SourceSpec source, JsonValue payload, List<Issue> issues) {
        JsonValue opValue = event.get("operation");
        String op = opValue != null && opValue.isString() ? opValue.asString() : null;
        if (op == null || !source.supportedOperations().contains(op)) {
            issues.add(Issue.error("E007",
                    "operation=" + quote(op) + " 不在该来源能力 " + source.supportedOperations() + " 内",
                    "operation"));
        }
        if ("DELETE".equals(op) && payload.size() > 0) {
            issues.add(Issue.error("E008", "DELETE 的 payload 必须为空对象", "payload"));
        }
    }

    private void checkVersion(JsonValue event, List<Issue> issues) {
        JsonValue versionValue = event.get("sourceVersion");
        boolean hasVersion = versionValue != null
                && !(versionValue.isString() && versionValue.asString().isEmpty())
                && !versionValue.isNull();
        JsonValue qualityValue = event.get("versionQuality");
        String quality = qualityValue != null && qualityValue.isString() ? qualityValue.asString() : null;
        if (!hasVersion) {
            if (!"SOURCE_VERSION_UNKNOWN".equals(quality)) {
                issues.add(Issue.error("V001",
                        "无 sourceVersion 时 versionQuality 必须是 SOURCE_VERSION_UNKNOWN，实为 "
                                + quote(quality), "versionQuality"));
            }
        } else if (!"ORDERED".equals(quality)) {
            issues.add(Issue.error("V002",
                    "有 sourceVersion 时 versionQuality 必须是 ORDERED，实为 " + quote(quality),
                    "versionQuality"));
        }
    }

    private void checkTime(JsonValue event, SourceSpec source, List<Issue> issues) {
        String tzName = stringOrNull(event.get("sourceTimeZone"));
        if (tzName == null) {
            tzName = source.timezone();
        }
        ZoneId zone = null;
        try {
            zone = ZoneId.of(tzName);
        } catch (DateTimeException | NullPointerException e) {
            issues.add(Issue.error("T001", "未知时区 " + quote(tzName), "sourceTimeZone"));
        }

        OffsetDateTime eventTime = parseTimestamp(event.get("eventTime"));
        OffsetDateTime ingestTime = parseTimestamp(event.get("ingestTime"));
        if (eventTime == null) {
            issues.add(Issue.error("T002",
                    "eventTime 无法解析为带时区时间: " + render(event.get("eventTime")), "eventTime"));
        }
        if (ingestTime == null) {
            issues.add(Issue.error("T003",
                    "ingestTime 无法解析为带时区时间: " + render(event.get("ingestTime")), "ingestTime"));
        }
        if (eventTime != null && ingestTime != null) {
            Duration ahead = Duration.between(ingestTime, eventTime);
            if (ahead.compareTo(CLOCK_SKEW) > 0) {
                issues.add(Issue.error("T004",
                        "eventTime 比 ingestTime 晚 " + ahead + "，超过时钟漂移容忍 " + CLOCK_SKEW,
                        "eventTime"));
            }
            Duration behind = Duration.between(eventTime, ingestTime);
            if (behind.compareTo(LATE_WARN) > 0) {
                issues.add(Issue.warn("T005",
                        "eventTime 比 ingestTime 早 " + behind + "，疑似补传", "eventTime"));
            }
        }

        JsonValue businessDate = event.get("businessDate");
        if (businessDate != null && businessDate.isString() && eventTime != null && zone != null) {
            String want = eventTime.atZoneSameInstant(zone).toLocalDate().toString();
            if (!want.equals(businessDate.asString())) {
                issues.add(Issue.error("T006",
                        "businessDate=" + businessDate.asString() + " 与 eventTime 在 " + tzName
                                + " 下的日期 " + want + " 不一致", "businessDate"));
            }
        }
    }

    private void checkHash(JsonValue event, List<Issue> issues) {
        JsonValue declared = event.get("payloadHash");
        if (declared == null || declared.isNull() || (declared.isString() && declared.asString().isEmpty())) {
            return;
        }
        String declaredText = declared.isString() ? declared.asString() : Jcs.canonicalize(declared);
        String actual;
        try {
            actual = PayloadHasher.payloadHash(event);
        } catch (JcsException e) {
            issues.add(Issue.error("H001", "payloadHash 无法计算: " + e.getMessage(), "payloadHash"));
            return;
        }
        if (!actual.equals(declaredText)) {
            String code = strictHash ? "H002" : "H003";
            String message = "payloadHash 不一致 声明=" + declaredText + " 实际=" + actual;
            issues.add(strictHash ? Issue.error(code, message, "payloadHash")
                    : Issue.warn(code, message, "payloadHash"));
        }
    }

    private void checkPlate(JsonValue event, SourceSpec source, JsonValue payload, List<Issue> issues) {
        String plateColumn = source.plateColumn();
        if (plateColumn == null || !payload.has(plateColumn)) {
            return;
        }
        String raw = scalarToText(payload.get(plateColumn));
        JsonValue groupValue = event.get("plateGroupKey");
        if (groupValue == null || groupValue.isNull()) {
            issues.add(Issue.warn("P001",
                    "payload 有车牌列 " + plateColumn + " 但信封缺 plateGroupKey", "plateGroupKey"));
            return;
        }
        String group = groupValue.isString() ? groupValue.asString() : Jcs.canonicalize(groupValue);
        if (!stripWhitespace(group).equals(stripWhitespace(raw))) {
            issues.add(Issue.warn("P002",
                    "plateGroupKey=" + quote(group) + " 与 payload." + plateColumn + "=" + quote(raw)
                            + " 不同，确认规范化规则", "plateGroupKey"));
        }
    }

    /**
     * 推导 sourceKey。
     *
     * @return 推导值；payload 缺主键列时返回 {@code null}（对应 E005）
     */
    static String expectedSourceKey(SourceSpec source, JsonValue payload) {
        List<String> columns = source.primaryKeyColumns();
        for (String column : columns) {
            if (!payload.has(column)) {
                return null;
            }
        }
        if (columns.size() == 1 && source.rawKeyEncoding()) {
            return scalarToText(payload.get(columns.get(0)));
        }
        List<String> sorted = new ArrayList<String>(columns);
        Collections.sort(sorted);
        StringBuilder out = new StringBuilder();
        for (int i = 0; i < sorted.size(); i++) {
            if (i > 0) {
                out.append('|');
            }
            String column = sorted.get(i);
            out.append(column).append('=').append(scalarToText(payload.get(column)));
        }
        return out.toString();
    }

    /**
     * 标量转文本，与 Python {@code str()} 在注册表主键列（均为字符串）上的结果一致。
     *
     * <p>数值走 ES 格式而不是 Java 的 {@code 1.0}：主键列若被上游写成数字，
     * 两侧至少要能算出同一个 key。布尔在 Python 是 {@code True/False}、Java 是
     * {@code true/false}，这里取 JSON 语义的小写——注册表没有布尔主键，属兜底。
     */
    static String scalarToText(JsonValue value) {
        if (value == null || value.isNull()) {
            return "null";
        }
        if (value.isString()) {
            return value.asString();
        }
        if (value.isNumber()) {
            double d = value.asDouble();
            if (d == Math.rint(d) && Math.abs(d) < 1e16d) {
                return Long.toString((long) d);
            }
            return Jcs.formatNumber(d);
        }
        if (value.isBoolean()) {
            return value.asBoolean() ? "true" : "false";
        }
        return Jcs.canonicalize(value);
    }

    private static String[] splitEventId(String eventId) {
        int first = eventId.indexOf(':');
        if (first <= 0) {
            return null;
        }
        int second = eventId.indexOf(':', first + 1);
        if (second <= first + 1) {
            return null;
        }
        String third = eventId.substring(second + 1);
        if (third.isEmpty()) {
            return null;
        }
        return new String[]{eventId.substring(0, first), eventId.substring(first + 1, second), third};
    }

    /**
     * 解析 ISO-8601 带偏移时间。
     *
     * <p>刻意比 {@code OffsetDateTime.parse} 宽容一点：Python {@code fromisoformat}
     * 接受空格分隔符与 {@code +0800}/{@code +08} 偏移，设备上报这两种写法都出现过。
     * 不带时区的输入一律返回 {@code null}（对应 T002），因为"本地时间"无法判定业务日。
     */
    static OffsetDateTime parseTimestamp(JsonValue value) {
        if (value == null || !value.isString()) {
            return null;
        }
        String text = value.asString().trim();
        if (text.endsWith("Z") || text.endsWith("z")) {
            text = text.substring(0, text.length() - 1) + "+00:00";
        }
        if (text.length() > 10 && text.charAt(10) == ' ') {
            text = text.substring(0, 10) + "T" + text.substring(11);
        }
        text = normalizeOffset(text);
        try {
            return OffsetDateTime.parse(text, DateTimeFormatter.ISO_OFFSET_DATE_TIME);
        } catch (DateTimeParseException e) {
            return null;
        }
    }

    /** 把 {@code +0800}/{@code +08} 规范成 {@code +08:00}；无偏移原样返回。 */
    private static String normalizeOffset(String text) {
        int length = text.length();
        if (length < 3) {
            return text;
        }
        int signIndex = -1;
        for (int i = length - 1; i >= Math.max(0, length - 6); i--) {
            char c = text.charAt(i);
            if (c == '+' || c == '-') {
                signIndex = i;
                break;
            }
            if (c != ':' && (c < '0' || c > '9')) {
                break;
            }
        }
        if (signIndex < 0 || signIndex < 10) {
            return text;
        }
        String offset = text.substring(signIndex + 1);
        if (offset.length() == 2) {
            return text + ":00";
        }
        if (offset.length() == 4 && offset.indexOf(':') < 0) {
            return text.substring(0, signIndex + 3) + ":" + text.substring(signIndex + 3);
        }
        return text;
    }

    private static String stripWhitespace(String text) {
        StringBuilder out = new StringBuilder(text.length());
        for (int i = 0; i < text.length(); i++) {
            char c = text.charAt(i);
            if (!Character.isWhitespace(c)) {
                out.append(c);
            }
        }
        return out.toString();
    }

    private static String stringOrNull(JsonValue value) {
        return value != null && value.isString() ? value.asString() : null;
    }

    private static String quote(String value) {
        return value == null ? "null" : "'" + value + "'";
    }

    private static String render(JsonValue value) {
        if (value == null) {
            return "null";
        }
        return value.isString() ? "'" + value.asString() + "'" : Jcs.canonicalize(value);
    }

    /**
     * 便捷方法：把问题列表压成"是否通过"。
     *
     * @param issues 校验结果
     * @return 无 error 即通过（warn 不影响接收）
     */
    public static boolean passed(List<Issue> issues) {
        for (Issue issue : issues) {
            if (issue.isError()) {
                return false;
            }
        }
        return true;
    }

    /**
     * 取出错误码（去重、保持出现顺序）。
     *
     * @param issues 校验结果
     * @return 错误码列表
     */
    public static List<String> errorCodes(List<Issue> issues) {
        List<String> codes = new ArrayList<String>();
        for (Issue issue : issues) {
            if (issue.isError() && !codes.contains(issue.code())) {
                codes.add(issue.code());
            }
        }
        return codes;
    }

    /**
     * 取出告警码（去重、保持出现顺序）。
     *
     * @param issues 校验结果
     * @return 告警码列表
     */
    public static List<String> warnCodes(List<Issue> issues) {
        List<String> codes = new ArrayList<String>();
        for (Issue issue : issues) {
            if (!issue.isError() && !codes.contains(issue.code())) {
                codes.add(issue.code());
            }
        }
        return codes;
    }

    /** @return 注册表条目数，供启动日志自证 */
    public int registrySize() {
        return registry.size();
    }

    /** @return 是否严格哈希模式 */
    public boolean strictHash() {
        return strictHash;
    }

    /**
     * 遍历事件对象成员（调试用）。
     *
     * @param event 事件
     * @return 成员视图
     */
    public static Map<String, JsonValue> fields(JsonValue event) {
        return event == null ? Collections.<String, JsonValue>emptyMap() : event.asObject();
    }
}
