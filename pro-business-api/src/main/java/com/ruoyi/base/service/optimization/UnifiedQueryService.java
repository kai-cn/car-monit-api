package com.ruoyi.base.service.optimization;

import com.alibaba.fastjson2.JSON;
import com.ruoyi.base.domain.OdsLwzxsfsjFeeRecords01;
import com.ruoyi.base.domain.OdsRtSzdnSnapshotFlowAddcode;
import com.ruoyi.base.domain.ZdataTrailFitting;
import com.ruoyi.base.mapper.OdsLwzxsfsjFeeRecords01Mapper;
import com.ruoyi.base.mapper.OdsRtSzdnSnapshotFlowAddcodeMapper;
import com.ruoyi.base.mapper.ZdataTrailFittingMapper;
import lombok.extern.slf4j.Slf4j;
import org.elasticsearch.action.search.SearchRequest;
import org.elasticsearch.action.search.SearchResponse;
import org.elasticsearch.client.RequestOptions;
import org.elasticsearch.client.RestHighLevelClient;
import org.elasticsearch.core.TimeValue;
import org.elasticsearch.index.query.BoolQueryBuilder;
import org.elasticsearch.index.query.QueryBuilder;
import org.elasticsearch.index.query.QueryBuilders;
import com.ruoyi.mq.config.Es9RangeQueryBuilder;
import org.elasticsearch.index.query.RangeQueryBuilder;
import org.elasticsearch.search.SearchHit;
import org.elasticsearch.search.builder.SearchSourceBuilder;
import org.elasticsearch.search.sort.SortOrder;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Service;

import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.TimeUnit;

/**
 * 统一查询路由服务（3 大表共用）
 *
 * =================================================================
 * 设计目标：
 *   面向"日增 70W、单表 8 亿、最近一年查询 + 任意字段全模糊"场景，
 *   提供一致的查询入口，屏蔢单表差异：
 *     1. 自动路由到 Elasticsearch（默认），不可用时降级到 MySQL
 *     2. 任意模糊字段统一按 ngram match 走倒排索引
 *     3. 分页使用 from+size（窗口内）+ search_after（深分页可选扩展）
 *
 * 路由策略：
 *   if (存在模糊查询字段 || 时间范围超过 30 天) {
 *       优先走 ES；
 *   } else if (主键精确查询) {
 *       走 MySQL；
 *   } else {
 *       可走 MySQL（小范围精确，结合分区裁剪）；
 *   }
 *   ES 异常时自动降级 MySQL。
 *
 * 数据源抽象（DataSource Meta）：
 *   ┌─────────────┬──────────────────────────────────────┬──────────────┐
 *   │ 业务表      │ ES 索引                              │ 时间范围字段 │
 *   ├─────────────┼──────────────────────────────────────┼──────────────┤
 *   │ 门架抓拍    │ snapshot_flow                        │ snapshottime │
 *   │ 收费流水    │ fee_records                          │ transtime    │
 *   │ 车辆轨迹    │ trail_fitting                        │ extime       │
 *   └─────────────┴──────────────────────────────────────┴──────────────┘
 *
 * @author car-monit-api-optimization
 */
@Slf4j
@Service
public class UnifiedQueryService {

    /** 三种业务数据源类型 */
    public enum DataSource {
        SNAPSHOT,
        FEE,
        TRAIL
    }

    @Autowired
    private RestHighLevelClient esClient;

    @Autowired
    private EsIndexManageService indexManageService;

    @Autowired
    private OdsRtSzdnSnapshotFlowAddcodeMapper snapshotMapper;

    @Autowired
    private OdsLwzxsfsjFeeRecords01Mapper feeMapper;

    @Autowired
    private ZdataTrailFittingMapper trailMapper;

    /** 单次 ES 查询超时（秒） */
    @Value("${optimization.query.timeout-ms:30000}")
    private long queryTimeoutMs;

    /** from + size 单次最大返回文档数（ES 默认 max_result_window = 10000） */
    @Value("${optimization.query.max-window:10000}")
    private int maxWindow;

    /** 时间范围超过多少天时强制走 ES */
    @Value("${optimization.query.es-force-days:30}")
    private int esForceDays;

    // ============================================================
    // 公共入口
    // ============================================================

    /**
     * 统一查询接口
     *
     * @param ds         数据源类型
     * @param startTime  开始时间 (yyyy-MM-dd HH:mm:ss)
     * @param endTime    结束时间
     * @param fuzzyFields 通用全模糊字段（key=字段名，value=模糊内容）
     *                    支持字段：platenumber/orgname/sectionname/roadname/gantryname/tollname
     * @param pageNum    页码 (1-based)
     * @param pageSize   每页条数
     * @return 查询结果列表（已根据数据源反向化为对应 domain）
     */
    public List<?> query(DataSource ds, String startTime, String endTime,
                         Map<String, String> fuzzyFields,
                         int pageNum, int pageSize) {
        // 1. 路由决策
        boolean useEs = shouldRouteToEs(startTime, endTime, fuzzyFields, ds);
        long t0 = System.currentTimeMillis();

        try {
            if (useEs) {
                return queryFromEs(ds, startTime, endTime, fuzzyFields, pageNum, pageSize);
            } else {
                return queryFromMysql(ds, startTime, endTime, fuzzyFields, pageNum, pageSize);
            }
        } catch (Exception e) {
            log.error("[统一查询] 查询失败 ds={}, useEs={}, 耗时={}ms", ds, useEs,
                    System.currentTimeMillis() - t0, e);
            // ES 查询失败 -> 降级 MySQL
            if (useEs) {
                log.warn("[统一查询] ES 查询失败，尝试降级到 MySQL, ds={}", ds);
                try {
                    return queryFromMysql(ds, startTime, endTime, fuzzyFields, pageNum, pageSize);
                } catch (Exception ex) {
                    log.error("[统一查询] 降级 MySQL 也失败, ds={}", ds, ex);
                    return Collections.emptyList();
                }
            }
            return Collections.emptyList();
        } finally {
            long cost = System.currentTimeMillis() - t0;
            log.info("[统一查询] ds={}, useEs={}, cost={}ms, page={}/{}",
                    ds, useEs, cost, pageNum, pageSize);
        }
    }

    // ============================================================
    // 路由策略
    // ============================================================

    /**
     * 是否应该路由到 ES
     *
     * 触发 ES 的条件（满足任一）：
     *   1. 存在任意模糊查询字段（MySQL like '%xxx%' 走不了索引）
     *   2. 时间范围超过 esForceDays 天
     *   3. 数据源是收费流水或轨迹（这两张表分区裁剪效果较难保证）
     *
     * 不触发时：
     *   - 小范围精确查询：MySQL + 分区裁剪 + B-tree 索引效率更好
     *   - 例如最近 1 周 + 单个门架代码 + 完整车牌
     */
    private boolean shouldRouteToEs(String startTime, String endTime,
                                     Map<String, String> fuzzyFields, DataSource ds) {
        // 条件 1：任意模糊字段非空
        if (fuzzyFields != null) {
            boolean anyNonEmpty = false;
            boolean anyEsUnsearchable = false;
            Map<String, String> translation = buildFieldTranslation(ds);
            for (Map.Entry<String, String> e : fuzzyFields.entrySet()) {
                if (e.getValue() == null || e.getValue().isEmpty()) {
                    continue;
                }
                anyNonEmpty = true;
                // ES 翻译值为 null = 该维度在 ES 索引不可检索（当前四类数据源均无此类维度，
                // 保留该分支是为了防止后续新增字段时再次出现「静默跳过」）。
                // 只要请求里含**任一** ES 不可检索维度就整单走 MySQL 降级：
                // 若走 ES 并静默跳过该维度，boolQuery 只剩其它条件，会返回「加了收费站
                // 过滤却未按收费站过滤」的假结果——这比报错或降级更危险（独立审核 A-B3）。
                // MySQL 路径对真实物理列用 like 过滤，对物理表无列的维度(route_*)跳过并告警，
                // 虽是有损降级，但不会返回与请求条件不符的假结果。
                String physical = translation.getOrDefault(e.getKey(), e.getKey());
                if (physical == null) {
                    anyEsUnsearchable = true;
                }
            }
            if (anyNonEmpty) {
                return !anyEsUnsearchable;
            }
        }
        // 条件 2：时间跨度 > esForceDays（粗略判断，避免误差不影响路由选择）
        try {
            long start = parseToMillis(startTime);
            long end   = parseToMillis(endTime);
            if (end - start > (long) esForceDays * 24 * 3600 * 1000L) {
                return true;
            }
        } catch (Exception ignored) {
            // 时间格式异常时保守走 ES（ES 对时间格式更宽容）
            return true;
        }
        // 条件 3：轨迹数据和收费流水默认走 ES（场景复杂、字段更多）
        return ds == DataSource.FEE || ds == DataSource.TRAIL;
    }

    private long parseToMillis(String time) {
        if (time == null || time.isEmpty()) return 0;
        return java.sql.Timestamp.valueOf(time).getTime();
    }

    // ============================================================
    // ES 查询实现（3 表统一）
    // ============================================================

    private List<?> queryFromEs(DataSource ds, String startTime, String endTime,
                                 Map<String, String> fuzzyFields,
                                 int pageNum, int pageSize) throws Exception {
        String indexName = resolveIndexName(ds);
        String timeField = resolveTimeField(ds);
        Class<?> targetClass = resolveDomainClass(ds);

        // 1. 构建查询
        BoolQueryBuilder boolQuery = QueryBuilders.boolQuery();

        // 时间范围（必填，过滤到最近一年）
        RangeQueryBuilder timeRange = Es9RangeQueryBuilder.range(timeField)
                .format("yyyy-MM-dd HH:mm:ss")
                .gte(startTime)
                .lte(endTime);
        boolQuery.filter(timeRange);

        // 通用全模糊字段（统一走 ngram 倒排索引）
        // 先翻译逻辑字段名 -> 物理字段名（如 FEE 的 platenumber -> vehicleplate），对调用方透明
        // Translate logical field -> physical field (e.g. FEE platenumber -> vehicleplate) before querying.
        Map<String, String> translation = buildFieldTranslation(ds);
        if (fuzzyFields != null) {
            for (Map.Entry<String, String> e : fuzzyFields.entrySet()) {
                if (e.getValue() == null || e.getValue().isEmpty()) continue;
                String physicalField = translation.getOrDefault(e.getKey(), e.getKey());
                // 逻辑维度被显式标记为 ES 不可检索（映射值为 null；轨迹的 tollname 自 v0.4 起
                // 改走派生数组 route_tolls，已不再是此类）。路由层 shouldRouteToEs 保证含此类维度的
                // 请求走 MySQL；这里 fail-fast 抛异常，由 query() 的 catch 兜底降级 MySQL，
                // 杜绝「静默跳过 → 返回未过滤假结果」（A-B3）。
                if (physicalField == null) {
                    throw new IllegalStateException(
                            "维度 " + e.getKey() + " 在 " + ds + " 的 ES 索引不可检索，需 MySQL 降级过滤");
                }
                boolQuery.must(buildFuzzyQuery(physicalField, e.getValue()));
            }
        }

        // 2. 分页参数
        int from = Math.max(0, (pageNum - 1) * pageSize);
        int size = Math.min(pageSize, maxWindow);
        if (from + size > maxWindow) {
            throw new IllegalStateException(
                    "浅分页超过 max_result_window=" + maxWindow + "，请使用 export 接口或 search_after");
        }

        SearchSourceBuilder sourceBuilder = new SearchSourceBuilder()
                .query(boolQuery)
                .from(from)
                .size(size)
                .sort(timeField, SortOrder.DESC)
                .timeout(new TimeValue(queryTimeoutMs, TimeUnit.MILLISECONDS));

        SearchRequest request = new SearchRequest(indexName);
        request.source(sourceBuilder);

        // 3. 执行查询
        SearchResponse response = esClient.search(request, RequestOptions.DEFAULT);

        // 4. 解析结果 -> 反向化为 domain 对象
        List<Object> results = new ArrayList<>(response.getHits().getHits().length);
        for (SearchHit hit : response.getHits().getHits()) {
            Object obj = JSON.parseObject(hit.getSourceAsString(), targetClass);
            results.add(obj);
        }

        log.debug("[统一查询-ES] ds={}, index={}, timeField={}, totalHits={}, returned={}",
                ds, indexName, timeField,
                response.getHits().getTotalHits().value, results.size());
        return results;
    }

    /**
     * 智能构建全模糊查询条件
     *
     * 字段长度策略：
     *   - 长度>=7 且为编号/车牌类字段：直接 term 精确匹配（最高性能）
     *   - 长度 3-6：ngram match 走倒排索引（核心路径）
     *   - 长度 1-2：wildcard 通配符兜底（语义正确但性能较低，避免高频使用）
     *
     * 注意：所有模糊字段都必须在 ES Mapping 中已定义 ".ngram" 子字段，
     *      否则 match 会报错。索引管理服务已确保 mapping 完整。
     */
    private QueryBuilder buildFuzzyQuery(String fieldName, String value) {
        // 多字段或查询：轨迹的 tollname 对应入口站 + 出口站，命中任一即可
        if (fieldName.indexOf('|') >= 0) {
            BoolQueryBuilder either = QueryBuilders.boolQuery();
            for (String field : fieldName.split("\\|")) {
                either.should(buildFuzzyQuery(field, value));
            }
            return either.minimumShouldMatch(1);
        }
        // 途经摘要数组：keyword 数组没有 .keyword/.ngram 子字段，只能直接对数组元素做 wildcard
        // （ES 的 wildcard 会逐元素匹配，等价于「数组里任一项模糊命中」）
        // 先转义用户输入里的 wildcard 元字符，避免 '*'/'?' 变成全量扫描（正则 dos + 结果跑偏）
        if (fieldName.startsWith("route_")) {
            return QueryBuilders.wildcardQuery(fieldName, "*" + escapeWildcard(value) + "*");
        }
        // plate_norm 是 v2/v3 模板里的 keyword 字段，只有 .ngram 子字段、**没有 .keyword**。
        // 老式字段（text + .keyword + .ngram）的通用分支对它不成立：1-2 字符拼 .keyword 会
        // 查不存在的子字段恒 0 命中，>=7 字符也走不到下面的 term 精确分支。独立审核 A-B2。
        if ("plate_norm".equals(fieldName)) {
            if (value.length() >= 7) {
                return QueryBuilders.termQuery(fieldName, value);
            }
            if (value.length() >= 3) {
                return QueryBuilders.matchQuery(fieldName + ".ngram", value);
            }
            return QueryBuilders.wildcardQuery(fieldName, "*" + escapeWildcard(value) + "*");
        }
        // 完整编号类（>= 7 字符）：精确匹配
        if (value.length() >= 7 && (fieldName.equals("platenumber")
                || fieldName.equals("gantrycode")
                || fieldName.equals("sectioncode"))) {
            return QueryBuilders.termQuery(fieldName + ".keyword", value);
        }
        // 3-6 字符：ngram match（核心路径）
        if (value.length() >= 3) {
            return QueryBuilders.matchQuery(fieldName + ".ngram", value);
        }
        // 1-2 字符：wildcard 兜底
        return QueryBuilders.wildcardQuery(fieldName + ".keyword", "*" + escapeWildcard(value) + "*");
    }

    /** 转义 wildcard 查询中的元字符，用户输入的 * ? \ 按字面匹配。 */
    private static String escapeWildcard(String value) {
        return value.replace("\\", "\\\\").replace("*", "\\*").replace("?", "\\?");
    }

    /**
     * MySQL/GaussDB 降级路径的模糊匹配：把 %、_、\ 按字面匹配，与 ES wildcard 语义对齐。
     * <p>列名来自 buildMysqlFieldTranslation 的静态映射（非用户输入），用 {0} 绑定值防注入；
     * ESCAPE '\' 让转义字符生效（GaussDB/PG 的 standard_conforming_strings=on 下合法）。
     */
    static void applyLike(com.baomidou.mybatisplus.core.conditions.query.QueryWrapper qw,
                          String column, String value) {
        qw.apply(column + " LIKE {0} ESCAPE '\\'", likePattern(value));
    }

    /** 生成 LIKE 绑定值：%/_/\ 字面化，两侧补 %，与 ES wildcard 的「包含」语义一致。 */
    static String likePattern(String value) {
        String escaped = value.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_");
        return "%" + escaped + "%";
    }

    // ============================================================
    // MySQL 降级查询实现
    // ============================================================

    /**
     * ES 不可用 / 未启用时的降级查询路径（兜底，非主路径）
     * Fallback query path when ES is unavailable (best-effort, not the main path).
     *
     * 说明 / Notes:
     *   - 依赖 GaussDB 月度分区裁剪 + pg_trgm GIN 索引保证基本可用
     *     Relies on monthly partition pruning + pg_trgm GIN for basic usability
     *   - MySQL 的 like '%xxx%' 走不了 B-tree 索引，8 亿级数据下性能差，仅作兜底
     *     like '%xxx%' cannot use B-tree; only a safety net, keep ES healthy in production
     *   - 时间范围 + 模糊字段翻译后，使用 MyBatis-Plus QueryWrapper 构建，最后内存分页
     *     Build with QueryWrapper after field translation, then paginate in memory
     */
    private List<?> queryFromMysql(DataSource ds, String startTime, String endTime,
                                    Map<String, String> fuzzyFields,
                                    int pageNum, int pageSize) {
        String timeField = resolveTimeField(ds);
        // 不能用 ES 的 buildFieldTranslation：它把 TRAIL 维度映射到 ES 派生字段
        // （route_sections 等）和「entollstationname|extollstationname」复合串，
        // 直接套到 SQL 上会产生非法列名（独立审核 B3）。MySQL 降级走物理列专用映射。
        Map<String, String> translation = buildMysqlFieldTranslation(ds);

        // 使用裸类型 QueryWrapper 以兼容三张表的不同实体类型（运行期安全，编译期 unchecked）
        // Raw QueryWrapper to share logic across 3 entity types (runtime-safe, compile unchecked).
        com.baomidou.mybatisplus.core.conditions.query.QueryWrapper qw =
                new com.baomidou.mybatisplus.core.conditions.query.QueryWrapper();
        // 时间范围（分区裁剪核心）
        if (startTime != null && !startTime.isEmpty()) {
            qw.ge(timeField, new java.sql.Timestamp(parseToMillis(startTime)));
        }
        if (endTime != null && !endTime.isEmpty()) {
            qw.le(timeField, new java.sql.Timestamp(parseToMillis(endTime)));
        }
        // 模糊字段（翻译为物理字段后走 like）；同一维度的多个来源（入口站|出口站）拆成 OR
        if (fuzzyFields != null) {
            for (Map.Entry<String, String> e : fuzzyFields.entrySet()) {
                if (e.getValue() == null || e.getValue().isEmpty()) continue;
                String physical = translation.get(e.getKey());
                if (physical == null) {
                    // 该维度在物理表里不存在（轨迹的 org/section/road/gantry 只存在于 ES
                    // 派生数组），降级路径无法过滤。跳过并告警，而不是当列名查导致整条 SQL 报错。
                    log.warn("[统一查询-MySQL降级] 维度 {} 在 {} 物理表无对应列，已跳过", e.getKey(), ds);
                    continue;
                }
                String[] columns = physical.split("\\|");
                // LIKE 的 % 和 _ 是通配符，但 ES 的 wildcard 里它们只是字面字符（只有 * ? 是元字符）。
                // 为让「同一模糊词在 ES 主路径与 MySQL 降级路径返回同一集合」，这里把用户输入里的
                // %/_/\ 转义成字面量并显式 ESCAPE '\'，与 ES 侧 escapeWildcard 的语义对齐（独立审核 P1-3）。
                if (columns.length == 1) {
                    applyLike(qw, columns[0], e.getValue());
                } else {
                    // 多候选列命中任一即可：(c1 like v OR c2 like v)，用 and 包住避免污染外层条件
                    final String value = e.getValue();
                    java.util.function.Consumer<com.baomidou.mybatisplus.core.conditions.query.QueryWrapper> orGroup =
                            new java.util.function.Consumer<com.baomidou.mybatisplus.core.conditions.query.QueryWrapper>() {
                                @Override
                                public void accept(com.baomidou.mybatisplus.core.conditions.query.QueryWrapper w) {
                                    for (int i = 0; i < columns.length; i++) {
                                        if (i > 0) {
                                            w.or();
                                        }
                                        applyLike(w, columns[i], value);
                                    }
                                }
                            };
                    qw.and(orGroup);
                }
            }
        }
        qw.last("LIMIT 1000"); // 降级路径限量，防止全表拉爆内存

        List<?> all;
        switch (ds) {
            case SNAPSHOT: all = snapshotMapper.selectList(qw); break;
            case FEE:      all = feeMapper.selectList(qw); break;
            case TRAIL:    all = trailMapper.selectList(qw); break;
            default:       return Collections.emptyList();
        }
        // 内存分页（降级场景，结果集已 LIMIT 1000）
        int from = Math.max(0, (pageNum - 1) * pageSize);
        int to = Math.min(all.size(), from + pageSize);
        return from >= all.size() ? Collections.emptyList() : new ArrayList<>(all.subList(from, to));
    }

    /**
     * 逻辑字段 -> 物理字段翻译表（对调用方透明）
     * Logical field -> physical field translation (transparent to callers).
     *
     * 说明：收费流水表的车牌物理字段为 vehicleplate，轨迹表的车辆编号物理字段为 envehicleid，
     * 对外统一以 platenumber 作为通用查询入参，在此翻译为对应物理字段。
     */
    /**
     * 逻辑字段 -> ES 物理字段映射。公开给 UnifiedExportService 复用，保证查询与导出
     * 对用户传入的逻辑名（platenumber/sectionname/tollname…）翻译口径一致。
     * 返回 null 表示该维度在 ES 索引不可检索，调用方须走降级或报错（当前无此类维度）。
     */
    public static Map<String, String> buildFieldTranslation(DataSource ds) {
        Map<String, String> m = new java.util.HashMap<>();
        m.put("orgname", "orgname");
        m.put("sectionname", "sectionname");
        m.put("roadname", "roadname");
        m.put("gantryname", "gantryname");
        m.put("tollname", "tollname");
        switch (ds) {
            case SNAPSHOT:
                m.put("platenumber", "platenumber");
                break;
            case FEE:
                m.put("platenumber", "vehicleplate");
                break;
            case TRAIL:
                // 轨迹查询走 v2 读别名（见 resolveIndexName），该索引的字段契约见
                // deploy/es/v2-trail-fitting.json。这里只映射「确实可检索」的字段：
                //   - 车牌：envehicleid 在 v2/v3 模板是 index:false，必须改用 plate_norm
                //     （keyword + ngram 子字段）；否则切索引后车牌查询会静默 0 命中。
                //   - 途经维度：Flink sink 从轨迹点派生写入 route_* keyword 数组，可直接 wildcard。
                //   - 收费站：entollstationname/extollstationname 在模板里 index:false，
                //     但 Flink 会把出入口站名派生写入 route_tolls keyword 数组（与 route_* 同构），
                //     因此查询与导出都能走 ES；只有 ES 不可用时才由 MySQL 降级路径用真实列 like 兜底。
                m.put("platenumber", "plate_norm");
                m.put("sectionname", "route_sections");
                m.put("gantryname", "route_gantries");
                m.put("roadname", "route_roads");
                m.put("orgname", "route_orgs");
                m.put("tollname", "route_tolls");
                break;
            default:
                break;
        }
        return m;
    }

    /**
     * MySQL/关系库降级路径的「逻辑字段 -> 物理列」翻译表。
     * <p>与 ES 版 {@link #buildFieldTranslation} 分开的原因：ES 里轨迹的 org/section/road/gantry
     * 是由 Flink 从轨迹点派生写入的 route_* 数组，物理表并没有这些列；把 ES 翻译直接套到 SQL 上
     * 会生成非法列名，整条查询报错。降级路径只认物理表真实存在的列，无法支持的维度返回 null
     * （由调用方跳过并告警）。tollname 在轨迹表对应入口站+出口站两个物理列，用 '|' 分隔表示
     * 「任一命中」，调用方拆成 OR。</p>
     */
    private static Map<String, String> buildMysqlFieldTranslation(DataSource ds) {
        Map<String, String> m = new java.util.HashMap<>();
        switch (ds) {
            case SNAPSHOT:
                // 门架抓拍表：这几个维度都是物理列（实体里均有对应字段）
                m.put("platenumber", "platenumber");
                m.put("orgname", "orgname");
                m.put("sectionname", "sectionname");
                m.put("roadname", "roadname");
                m.put("gantryname", "gantryname");
                m.put("tollname", "tollname");
                break;
            case FEE:
                // 收费流水表：只有车牌是真实物理列。orgname/sectionname/roadname/
                // gantryname/tollname 在实体里都是 @TableField(exist=false)（仅请求参数
                // 绑定用），物理表无这些列——它们在 ES 里由文档构建器派生，降级路径
                // 无法过滤，必须跳过（复审 B3：套到 SQL 会生成非法列名）。
                m.put("platenumber", "vehicleplate");
                break;
            case TRAIL:
                m.put("platenumber", "envehicleid");
                // 轨迹表只有出入口站点两个真实列；org/section/road/gantry 仅存于 ES 派生数组，
                // 这里不映射 -> 调用方跳过（ES 路径仍可用，降级是有损的，日志会告警）
                m.put("tollname", "entollstationname|extollstationname");
                break;
            default:
                break;
        }
        return m;
    }

    // ============================================================
    // 元数据映射
    // ============================================================

    private String resolveIndexName(DataSource ds) {
        switch (ds) {
            case SNAPSHOT: return indexManageService.getSnapshotIndex();
            case FEE:      return indexManageService.getFeeIndex();
            // 轨迹查询走 v2 读别名：途经摘要 route_* 只写入 trail-fitting-v2-*，
            // 老逻辑索引 trail_fitting 上没有这些字段（独立审核 B-B1）。
            case TRAIL:    return indexManageService.getTrailQueryIndex();
            default: throw new IllegalArgumentException("未知数据源: " + ds);
        }
    }

    private String resolveTimeField(DataSource ds) {
        switch (ds) {
            case SNAPSHOT: return "snapshottime";
            case FEE:      return "transtime";
            case TRAIL:    return "extime";
            default: throw new IllegalArgumentException("未知数据源: " + ds);
        }
    }

    private Class<?> resolveDomainClass(DataSource ds) {
        switch (ds) {
            case SNAPSHOT: return OdsRtSzdnSnapshotFlowAddcode.class;
            case FEE:      return OdsLwzxsfsjFeeRecords01.class;
            case TRAIL:    return ZdataTrailFitting.class;
            default: throw new IllegalArgumentException("未知数据源: " + ds);
        }
    }
}
