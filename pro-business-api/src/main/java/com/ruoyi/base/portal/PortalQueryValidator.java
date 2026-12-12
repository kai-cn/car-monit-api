package com.ruoyi.base.portal;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;

import java.time.Duration;
import java.time.Instant;
import java.time.format.DateTimeParseException;
import java.util.List;
import java.util.Set;

/**
 * 请求校验：宁可 400 说清楚哪个字段不对，也不要让 SQL 层去猜。
 *
 * <p>这里刻意<b>不做</b>权限判断（那是 auth 包的事），也不做"帮用户修正"：
 * 时间窗超限就报错，不悄悄截断——截断后的数字看起来完全正常，但含义已经变了。
 */
@Component
public class PortalQueryValidator {

    private static final Set<String> GRAINS = Set.of("FIVE_MIN", "HOUR", "DAY");
    private static final Set<String> RANK_TYPES =
            Set.of("GANTRY", "TOLL", "BOUNDARY", "SERVICE_AREA", "SECTION");
    private static final Set<String> AMOUNT_BASIS = Set.of("RECEIVED", "TRANSACTION");
    private static final Set<String> VEHICLE_STATES =
            Set.of("COMPLETE", "ENTRY_ONLY", "EXIT_ONLY", "OPEN", "UNKNOWN");

    private final Duration maxWindow;

    public PortalQueryValidator(@Value("${traffic.portal.max-window-days:366}") long maxWindowDays) {
        this.maxWindow = Duration.ofDays(maxWindowDays);
    }

    /** 端点类型：决定哪些字段必填。 */
    public enum Kind {
        METRICS, RANK, TOLL, BOUNDARY, SERVICE_AREA, INCIDENT, EQUIPMENT, SEARCH, TRAJECTORY
    }

    public void validate(MetricsQuery query, Kind kind) {
        if (query == null) {
            throw PortalException.invalid("body", "请求体不能为空");
        }
        Instant start = instant(query.startTime(), "startTime", true);
        Instant end = instant(query.endTime(), "endTime", true);
        if (!end.isAfter(start)) {
            throw PortalException.invalid("endTime", "endTime 必须晚于 startTime");
        }
        if (Duration.between(start, end).compareTo(maxWindow) > 0) {
            throw PortalException.invalid("endTime",
                    "时间窗超过 " + maxWindow.toDays() + " 天，请缩小区间或改用导出");
        }

        if (kind != Kind.TRAJECTORY) {
            requireEnum(query.grain(), "grain", GRAINS);
        }
        if (query.page() != null && query.page().limit() != null) {
            int limit = query.page().limit();
            if (limit < 1 || limit > MetricsQuery.Page.MAX_LIMIT) {
                throw PortalException.invalid("page.limit",
                        "limit 必须在 1.." + MetricsQuery.Page.MAX_LIMIT + " 之间");
            }
        }

        switch (kind) {
            case RANK -> {
                requireEnum(query.rankType(), "rankType", RANK_TYPES);
                if (query.limit() != null && (query.limit() < 1 || query.limit() > 200)) {
                    throw PortalException.invalid("limit", "limit 必须在 1..200 之间");
                }
            }
            case TOLL -> {
                if (query.amountBasis() != null) {
                    requireEnum(query.amountBasis(), "amountBasis", AMOUNT_BASIS);
                }
            }
            case TRAJECTORY -> {
                vehicleRef(query, true);
                if (query.states() != null) {
                    for (String state : query.states()) {
                        requireEnum(state, "states", VEHICLE_STATES);
                    }
                }
            }
            case SEARCH -> vehicleRef(query, false);
            default -> {
                // METRICS/BOUNDARY/SERVICE_AREA/INCIDENT/EQUIPMENT：公共字段已校验完
            }
        }
    }

    private void vehicleRef(MetricsQuery query, boolean required) {
        MetricsQuery.VehicleRef ref = query.vehicleRef();
        if (ref == null) {
            if (required) {
                throw PortalException.invalid("vehicleRef", "缺少 vehicleRef");
            }
            return;
        }
        if (!"LEGACY_PLATE".equals(ref.scheme())) {
            throw new PortalException(PortalErrorCode.INVALID_VEHICLE_REF,
                    "不支持的 vehicleRef.scheme=" + ref.scheme() + "（仅 LEGACY_PLATE）",
                    java.util.Map.of("field", "vehicleRef.scheme"));
        }
        String value = ref.value();
        if (value == null || value.isBlank()) {
            throw new PortalException(PortalErrorCode.INVALID_VEHICLE_REF, "vehicleRef.value 不能为空");
        }
        int min = ref.partial() ? 2 : 7;
        if (value.length() < min) {
            throw new PortalException(PortalErrorCode.INVALID_VEHICLE_REF,
                    ref.partial() ? "模糊车牌至少 2 个字符" : "完整车牌至少 7 个字符",
                    java.util.Map.of("field", "vehicleRef.value"));
        }
        if (value.length() > 16) {
            throw new PortalException(PortalErrorCode.INVALID_VEHICLE_REF, "vehicleRef.value 过长");
        }
    }

    private static Instant instant(String raw, String field, boolean required) {
        if (raw == null || raw.isBlank()) {
            if (required) {
                throw PortalException.invalid(field, "缺少 " + field);
            }
            return null;
        }
        try {
            return Instant.parse(raw);
        } catch (DateTimeParseException e) {
            throw PortalException.invalid(field, field + " 必须是 ISO-8601 时间（含 Z）");
        }
    }

    private static void requireEnum(String value, String field, Set<String> allowed) {
        if (value == null || value.isBlank()) {
            throw PortalException.invalid(field, "缺少 " + field);
        }
        if (!allowed.contains(value)) {
            throw PortalException.invalid(field,
                    field + "=" + value + " 不在 " + new java.util.TreeSet<String>(allowed) + " 内");
        }
    }

    /** 供测试断言：上限天数。 */
    public long maxWindowDays() {
        return maxWindow.toDays();
    }

    /** 供测试构造合法请求。 */
    public static List<String> rankTypes() {
        return List.copyOf(new java.util.TreeSet<String>(RANK_TYPES));
    }
}
