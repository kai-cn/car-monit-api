package com.ruoyi.base.portal;

import java.util.List;
import java.util.Map;

/**
 * Portal 查询体。
 *
 * <p>契约里 {@code MetricsQuery}/{@code RankQuery}/{@code TollQuery}… 是多个 schema，
 * 这里合成一个：它们的字段集是<b>包含关系</b>而不是并列关系，拆成 8 个几乎一样的
 * record 只会让"哪个端点该读哪个字段"变成八份需要同步的代码。
 * 字段与端点的对应关系由 {@link PortalQueryValidator} 按端点校验，缺什么就报什么。
 *
 * <p>全部字段可空：<b>必填性由校验器判断</b>，不靠 Jackson 反序列化失败——
 * 反序列化失败只会得到一句 "JSON parse error"，前端没法知道是哪个字段。
 */
public record MetricsQuery(
        String startTime,
        String endTime,
        String grain,
        List<String> orgCodes,
        List<String> roadCodes,
        List<String> sectionCodes,
        List<String> facilityCodes,
        Map<String, Object> filters,
        Page page,
        String rankType,
        Integer limit,
        String amountBasis,
        List<String> neighborProvinces,
        List<String> serviceAreaCodes,
        List<String> incidentTypes,
        List<String> eventTypes,
        List<String> deviceTypes,
        List<String> facilityTypes,
        String status,
        List<String> states,
        List<String> fields,
        VehicleRef vehicleRef) {

    /** 游标分页。{@code limit} 上限 1000：再大就该走导出，而不是在门户里拉全表。 */
    public record Page(Integer limit, String cursor) {

        public static final int DEFAULT_LIMIT = 50;
        public static final int MAX_LIMIT = 1000;

        public int effectiveLimit() {
            return limit == null ? DEFAULT_LIMIT : limit;
        }
    }

    /**
     * 车辆引用。
     *
     * <p>{@code scheme} 目前只允许 {@code LEGACY_PLATE}：v0.2.2 的 {@code plateToken}
     * 不作为在线查询入参，混进来会让"用令牌反查车牌"变成可能。
     */
    public record VehicleRef(String scheme, String value, Boolean partialPlate, String plateColor) {

        public boolean partial() {
            return partialPlate != null && partialPlate;
        }
    }
}
