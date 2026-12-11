package com.ruoyi.base.service.optimization;

import com.alibaba.fastjson2.JSON;
import com.ruoyi.base.domain.*;
import com.ruoyi.mq.config.Es9RangeQueryBuilder;
import lombok.extern.slf4j.Slf4j;
import org.apache.http.HttpHost;
import org.elasticsearch.action.search.SearchRequest;
import org.elasticsearch.action.search.SearchResponse;
import org.elasticsearch.client.RequestOptions;
import org.elasticsearch.client.RestClient;
import org.elasticsearch.client.RestHighLevelClient;
import org.elasticsearch.index.query.*;
import org.elasticsearch.search.SearchHit;
import org.elasticsearch.search.builder.SearchSourceBuilder;
import org.elasticsearch.search.sort.SortOrder;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Service;

import jakarta.annotation.PostConstruct;
import jakarta.annotation.PreDestroy;
import java.io.IOException;
import java.util.*;
import java.util.stream.Collectors;

/**
 * 方案二：Elasticsearch 全文检索方案
 * <p>
 * 核心思路：
 *   1. 利用 ES 的倒排索引（Inverted Index）+ TF-IDF/BM25 算法
 *   2. 支持 like '%xxx%' 全模糊查询、多字段组合查询、中文分词查询
 *   3. 使用 RestHighLevelClient 客户端进行查询
 *   4. 支持按 snapshottime 范围查询 + 车牌模糊 + 路段精确匹配
 * <p>
 * 索引结构设计：
 *   索引名：ods_rt_szdn_snapshot_flow_addcode
 *   Mapping字段：
 *     - snapshottime: date(时间范围查询，秒级精度)
 *     - platenumber: keyword + text(精确匹配/模糊查询)
 *     - platenumber_keyword: keyword(精确匹配、排序、aggregation)
 *     - gantrycode: keyword(门架编号)
 *     - sectioncode: keyword(路段编号)
 *     - roadname: text + keyword(道路名称，支持模糊查询)
 *     - orgcode: keyword(管理中心编号)
 *     - gantryname: text(门架名称，模糊查询)
 * <p>
 * 优缺点：
 *   优点：
 *     1. like '%xxx%' 全模糊查询性能极优（毫秒级）
 *     2. 支持中文分词查询、同义词查询
 *     3. 支持多字段组合查询
 *     4. 支持聚合统计（按时间/路段统计）
 *     5. 支持大规模数据（百亿级）
 *   缺点：
 *     1. 需要额外维护 ES 集群
 *     2. 数据同步有秒级延迟
 *     3. 一致性保证较弱（最终一致性）
 *     4. 硬件成本较高（内存和磁盘）
 */
@Slf4j
@Service
public class ElasticsearchQueryService {

    /**
     * ES主机地址
     */
    @Value("${elasticsearch.host:127.0.0.1}")
    private String esHost;

    /**
     * ES端口
     */
    @Value("${elasticsearch.port:9200}")
    private int esPort;

    /**
     * ES快照流量索引名
     */
    @Value("${elasticsearch.index.snapshot:snapshot-flow-v2-read}")
    private String snapshotIndex;

    /**
     * ES交易记录索引名
     */
    @Value("${elasticsearch.index.fee:fee-records-v2-read}")
    private String feeIndex;

    /**
     * ES轨迹索引名
     */
    @Value("${elasticsearch.index.trail:trail-fitting-v2-read}")
    private String trailIndex;

    /**
     * ES高级客户端
     */
    private RestHighLevelClient client;

    /**
     * 初始化 ES 客户端
     */
    @PostConstruct
    public void init() {
        log.info("[ES查询服务] 初始化 Elasticsearch 客户端，host={}, port={}", esHost, esPort);
        this.client = new RestHighLevelClient(
                RestClient.builder(new HttpHost(esHost, esPort, "http"))
        );
    }

    @PreDestroy
    public void destroy() {
        try {
            if (client != null) {
                client.close();
                log.info("[ES查询服务] ES 客户端已关闭");
            }
        } catch (IOException e) {
            log.error("[ES查询服务] 关闭客户端异常", e);
        }
    }

    /**
     * 门架抓拍流水 ES 查询（模糊查询 + 时间范围查询
     * <p>
     * 性能优化：
     *   1. platenumber 字段使用 keyword + text 双类型
     *   2. 完整车牌走 keyword 精确匹配(B+树结构)
     *   3. 模糊车牌走 text 字段 + wildcard/terms 查询
     *   4. snapshottime 走 range 查询
     *   5. 采用滚动游标 / search_after 分页
     *
     * @param startTime 开始时间（yyyy-MM-dd HH:mm:ss）
     * @param endTime 结束时间
     * @param plateNumber 车牌号（支持模糊：赣A1, 赣A12345）
     * @param gantryCode 门架编号
     * @param sectionCode 路段编号
     * @param orgCode 管理中心编号
     * @param pageNum 页码
     * @param pageSize 每页大小
     * @return 查询结果
     */
    public List<OdsRtSzdnSnapshotFlowAddcode> querySnapshotFlowByEs(
            String startTime,
            String endTime,
            String plateNumber,
            String gantryCode,
            String sectionCode,
            String orgCode,
            int pageNum,
            int pageSize
    ) {
        log.info("[ES查询服务] 门架抓拍流水查询 start={}, end={}, plate={}, gantry={}, section={}, page={}/{}",
                startTime, endTime, plateNumber, gantryCode, sectionCode, pageNum, pageSize);

        try {
            // ============== 1. 构建查询条件 ================
            BoolQueryBuilder boolQuery = QueryBuilders.boolQuery();

            // 2. 时间范围查询（必须条件，缩小搜索范围
            RangeQueryBuilder timeQuery = Es9RangeQueryBuilder.range("snapshottime")
                    .format("yyyy-MM-dd HH:mm:ss")
                    .gte(startTime)
                    .lte(endTime);
            boolQuery.filter(timeQuery);

            // 3. 车牌号查询（根据长度判断是精确/前缀/模糊）
            if (plateNumber != null && !plateNumber.isEmpty()) {
                QueryBuilder plateQuery = buildPlateQuery(plateNumber);
                boolQuery.filter(plateQuery);
            }

            // 4. 门架编号（精确匹配）
            if (gantryCode != null && !gantryCode.isEmpty()) {
                boolQuery.filter(QueryBuilders.termQuery("gantrycode", gantryCode));
            }

            // 5. 路段编号（精确匹配）
            if (sectionCode != null && !sectionCode.isEmpty()) {
                boolQuery.filter(QueryBuilders.termQuery("sectioncode", sectionCode));
            }

            // 6. 管理中心编号
            if (orgCode != null && !orgCode.isEmpty()) {
                boolQuery.filter(QueryBuilders.termQuery("orgcode", orgCode));
            }

            // ============== 2. 构建搜索请求 ==================
            SearchSourceBuilder sourceBuilder = new SearchSourceBuilder();
            sourceBuilder.query(boolQuery);
            sourceBuilder.from((pageNum - 1) * pageSize);
            sourceBuilder.size(pageSize);
            sourceBuilder.sort("snapshottime", SortOrder.DESC);
            // 超时设置
            sourceBuilder.timeout(new org.elasticsearch.core.TimeValue(30, java.util.concurrent.TimeUnit.SECONDS));

            SearchRequest searchRequest = new SearchRequest(snapshotIndex);
            searchRequest.source(sourceBuilder);

            // ============== 3. 执行查询 ==========================
            SearchResponse response = client.search(searchRequest, RequestOptions.DEFAULT);

            // ============== 4. 解析结果 =========================
            List<OdsRtSzdnSnapshotFlowAddcode> results = new ArrayList<>();
            for (SearchHit hit : response.getHits().getHits()) {
                try {
                    OdsRtSzdnSnapshotFlowAddcode record = JSON.parseObject(hit.getSourceAsString(), OdsRtSzdnSnapshotFlowAddcode.class);
                    results.add(record);
                } catch (Exception e) {
                    log.warn("[ES查询服务] 解析 ES 文档失败 doc={}", hit.getId(), e);
                }
            }

            log.info("[ES查询服务] 命中记录 total={}, 当前页大小 pageSize={}", response.getHits().getTotalHits().value, results.size());
            return results;

        } catch (Exception e) {
            log.error("[ES查询服务] ES 查询失败，降级返回空/走数据库备份", e);
            // 降级处理：返回空列表，前端可重试
            return Collections.emptyList();
        }
    }

    /**
     * 根据车牌号的长度智能构建查询策略
     * <p>
     * 策略：
     *   1. 完整车牌(7-8位)：termQuery精确匹配
     *   2. 2-6位前缀车牌：wildcard 前缀匹配(性能较好)
     *   3. 1位字符或中间查询：match / fuzzyQuery模糊查询
     *
     * @param plateNumber 车牌号
     * @return 查询条件构建器
     */
    static QueryBuilder buildPlateQuery(String plateNumber) {
        // v2/v3 模板里 platenumber / vehicleplate 都是 index:false（只存 _source），
        // 可检索的是 plate_norm（keyword + .ngram 子字段，值为车牌核心号）。
        // 老实现查 platenumber_keyword，在 v2 索引上恒 0 命中且不报错（P3-5）。
        if (plateNumber.length() >= 7) {
            log.debug("[ES查询] 完整车牌精确匹配 plate={}", plateNumber);
            return QueryBuilders.termQuery("plate_norm", plateNumber);
        } else if (plateNumber.length() >= 3) {
            log.debug("[ES查询] 车牌 ngram 匹配 plate={}", plateNumber);
            return QueryBuilders.matchQuery("plate_norm.ngram", plateNumber);
        } else {
            log.debug("[ES查询] 车牌模糊匹配 plate={}", plateNumber);
            return QueryBuilders.wildcardQuery("plate_norm", "*" + escapeWildcard(plateNumber) + "*");
        }
    }

    /** 转义 wildcard 元字符：用户输入的 * ? \\ 按字面匹配（与 UnifiedQueryService 同口径）。 */
    static String escapeWildcard(String value) {
        return value.replace("\\", "\\\\").replace("*", "\\*").replace("?", "\\?");
    }

    /**
     * 轨迹收费站查询：v2 模板的 entollstationname/extollstationname 是 index:false，
     * 只能查派生数组 route_tolls（Flink 从出入口站名派生，keyword 数组）。
     * wildcard 会逐元素匹配，等价于「数组里任一站名模糊命中」。
     */
    static QueryBuilder buildStationQuery(String stationName) {
        return QueryBuilders.wildcardQuery("route_tolls", "*" + escapeWildcard(stationName) + "*");
    }

    /**
     * 交易流水 ES 查询
     * <p>
     * 与门架抓拍类似，但字段不同：
     *   - vehicleplate: 车牌号
     *   - transtime: 交易时间（作为范围查询条件）
     *   - gantryid: 门架编号
     *   - section_code: 路段编号（从门架表查询）
     */
    public List<OdsLwzxsfsjFeeRecords01> queryFeeRecordsByEs(
            String startTime,
            String endTime,
            String vehiclePlate,
            String gantryId,
            String sectionCode,
            int pageNum,
            int pageSize
    ) {
        log.info("[ES查询服务] 交易流水查询 start={}, end={}, plate={}, gantry={}, section={}, page={}/{}",
                startTime, endTime, vehiclePlate, gantryId, sectionCode, pageNum, pageSize);

        try {
            BoolQueryBuilder boolQuery = QueryBuilders.boolQuery();

            // 时间范围
            RangeQueryBuilder timeQuery = Es9RangeQueryBuilder.range("transtime")
                    .format("yyyy-MM-dd HH:mm:ss")
                    .gte(startTime)
                    .lte(endTime);
            boolQuery.filter(timeQuery);

            // 车牌号
            if (vehiclePlate != null && !vehiclePlate.isEmpty()) {
                QueryBuilder plateQuery = buildPlateQuery(vehiclePlate);
                boolQuery.filter(plateQuery);
            }

            // 门架编号
            if (gantryId != null && !gantryId.isEmpty()) {
                boolQuery.filter(QueryBuilders.termQuery("gantryid", gantryId));
            }

            // 路段编号
            if (sectionCode != null && !sectionCode.isEmpty()) {
                boolQuery.filter(QueryBuilders.termQuery("sectioncode", sectionCode));
            }

            SearchSourceBuilder sourceBuilder = new SearchSourceBuilder();
            sourceBuilder.query(boolQuery);
            sourceBuilder.from((pageNum - 1) * pageSize);
            sourceBuilder.size(pageSize);
            sourceBuilder.sort("transtime", SortOrder.DESC);
            sourceBuilder.timeout(new org.elasticsearch.core.TimeValue(30, java.util.concurrent.TimeUnit.SECONDS));

            SearchRequest searchRequest = new SearchRequest(feeIndex);
            searchRequest.source(sourceBuilder);
            SearchResponse response = client.search(searchRequest, RequestOptions.DEFAULT);

            List<OdsLwzxsfsjFeeRecords01> results = new ArrayList<>();
            for (SearchHit hit : response.getHits().getHits()) {
                try {
                    OdsLwzxsfsjFeeRecords01 record = JSON.parseObject(hit.getSourceAsString(), OdsLwzxsfsjFeeRecords01.class);
                    results.add(record);
                } catch (Exception e) {
                    log.warn("[ES查询服务] 解析 ES 文档失败 doc={}", hit.getId(), e);
                }
            }

            log.info("[ES查询服务] 命中记录 total={}, 当前页 size={}", response.getHits().getTotalHits().value, results.size());
            return results;

        } catch (Exception e) {
            log.error("[ES查询服务] ES 查询失败", e);
            return Collections.emptyList();
        }
    }

    /**
     * 轨迹拟合 ES 查询
     * 类似逻辑，略写
     */
    public List<ZdataTrailFitting> queryTrailFittingByEs(
            String startTime,
            String endTime,
            String envehicleid,
            String stationName,
            int pageNum,
            int pageSize
    ) {
        try {
            BoolQueryBuilder boolQuery = QueryBuilders.boolQuery();

            // 时间范围
            RangeQueryBuilder timeQuery = Es9RangeQueryBuilder.range("extime")
                    .format("yyyy-MM-dd HH:mm:ss")
                    .gte(startTime)
                    .lte(endTime);
            boolQuery.filter(timeQuery);

            // 车牌号：envehicleid 在 v2 模板是 index:false，必须走 plate_norm
            if (envehicleid != null && !envehicleid.isEmpty()) {
                boolQuery.filter(buildPlateQuery(envehicleid));
            }

            // 收费站名：entollstationname/extollstationname 在 v2 模板是 index:false，
            // 查询必须走 Flink 派生的 route_tolls 数组（否则恒 0 命中）
            if (stationName != null && !stationName.isEmpty()) {
                boolQuery.filter(buildStationQuery(stationName));
            }

            SearchSourceBuilder sourceBuilder = new SearchSourceBuilder();
            sourceBuilder.query(boolQuery);
            sourceBuilder.from((pageNum - 1) * pageSize);
            sourceBuilder.size(pageSize);
            sourceBuilder.sort("extime", SortOrder.DESC);
            sourceBuilder.timeout(new org.elasticsearch.core.TimeValue(30, java.util.concurrent.TimeUnit.SECONDS));

            SearchRequest searchRequest = new SearchRequest(trailIndex);
            searchRequest.source(sourceBuilder);
            SearchResponse response = client.search(searchRequest, RequestOptions.DEFAULT);

            List<ZdataTrailFitting> results = new ArrayList<>();
            for (SearchHit hit : response.getHits().getHits()) {
                ZdataTrailFitting record = JSON.parseObject(hit.getSourceAsString(), ZdataTrailFitting.class);
                results.add(record);
            }
            return results;
        } catch (Exception e) {
            log.error("[ES查询服务] ES 查询失败", e);
            return Collections.emptyList();
        }
    }

    /**
     * 通用条件查询（历史路径 {@code BillionLevelQueryService} 的入口）。
     * <p>为什么需要它：历史服务用反射调 {@code queryByConditions}，但本类从来没有这个方法，
     * 反射每次都走 {@code NoSuchMethodException} 分支返回空结果——「查不到」被当成「没有数据」。
     * 这里补上实现，并按 v2 索引契约做字段翻译：
     * <ul>
     *   <li>时间键 {@code xxx_gte}/{@code xxx_lte}：只接受该索引的业务时间字段（防注入）；</li>
     *   <li>车牌键（platenumber/vehicleplate/envehicleid）：一律走 {@code plate_norm}；</li>
     *   <li>轨迹名称维度：走 Flink 派生的 {@code route_*} 数组；</li>
     *   <li>快照/收费的名称维度：v2 模板是 index:false，无法检索——跳过并告警，
     *       不能用「恒 0 命中」冒充「没有数据」。</li>
     * </ul>
     *
     * @return {@code {"total": long, "data": List<Map>}}；查询失败时返回 total=0 的空结果
     */
    public Map<String, Object> queryByConditions(String indexName, Map<String, Object> conditions,
                                                 int pageNum, int pageSize) {
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("total", 0L);
        result.put("data", Collections.emptyList());
        try {
            IndexProfile profile = profileOf(indexName);
            BoolQueryBuilder boolQuery = buildQuery(profile, conditions, indexName);

            SearchSourceBuilder sourceBuilder = new SearchSourceBuilder();
            sourceBuilder.query(boolQuery);
            sourceBuilder.from(Math.max(0, (pageNum - 1) * pageSize));
            sourceBuilder.size(pageSize);
            sourceBuilder.sort(profile.timeField, SortOrder.DESC);
            sourceBuilder.timeout(new org.elasticsearch.core.TimeValue(30, java.util.concurrent.TimeUnit.SECONDS));

            SearchRequest request = new SearchRequest(profile.index);
            request.source(sourceBuilder);
            SearchResponse response = client.search(request, RequestOptions.DEFAULT);

            List<Map<String, Object>> data = new ArrayList<>();
            for (SearchHit hit : response.getHits().getHits()) {
                data.add(JSON.parseObject(hit.getSourceAsString(), Map.class));
            }
            result.put("total", response.getHits().getTotalHits() == null
                    ? data.size() : response.getHits().getTotalHits().value);
            result.put("data", data);
            return result;
        } catch (Exception e) {
            log.error("[ES查询服务] 通用条件查询失败 index={}", indexName, e);
            return result;
        }
    }

    /**
     * 历史导出入口：scroll 统计命中条数。
     * <p>本方法没有落盘目标（历史签名如此），因此只做「能导出多少条」的探测；
     * 真正的文件导出走 {@code UnifiedExportService}（按 v2 读别名 + 字段翻译）。
     */
    public int scrollExport(String indexName, Map<String, Object> conditions, int batchSize) {
        try {
            IndexProfile profile = profileOf(indexName);
            SearchRequest request = new SearchRequest(profile.index);
            request.scroll(new org.elasticsearch.core.TimeValue(60, java.util.concurrent.TimeUnit.SECONDS));
            request.source(new SearchSourceBuilder()
                    .size(Math.max(1, batchSize))
                    .query(buildQuery(profile, conditions, indexName))
                    .sort("_doc"));
            SearchResponse response = client.search(request, RequestOptions.DEFAULT);
            int total = 0;
            String lastScrollId = null;
            try {
                while (response.getHits().getHits().length > 0) {
                    total += response.getHits().getHits().length;
                    lastScrollId = response.getScrollId();
                    org.elasticsearch.action.search.SearchScrollRequest next =
                            new org.elasticsearch.action.search.SearchScrollRequest(lastScrollId);
                    next.scroll(new org.elasticsearch.core.TimeValue(60, java.util.concurrent.TimeUnit.SECONDS));
                    response = client.scroll(next, RequestOptions.DEFAULT);
                }
            } finally {
                if (lastScrollId != null) {
                    // 不清理会一直占着 scroll 上下文，直到超时（每次导出泄漏一个）
                    org.elasticsearch.action.search.ClearScrollRequest clear =
                            new org.elasticsearch.action.search.ClearScrollRequest();
                    clear.addScrollId(lastScrollId);
                    client.clearScroll(clear, RequestOptions.DEFAULT);
                }
            }
            log.info("[ES查询服务] 历史导出探测：index={} 可导出 {} 条（落盘导出请用 UnifiedExportService）",
                    indexName, total);
            return total;
        } catch (Exception e) {
            log.error("[ES查询服务] 历史导出探测失败 index={}", indexName, e);
            return 0;
        }
    }

    /** 按索引画像把逻辑条件翻译成 ES 查询；queryByConditions 与 scrollExport 共用。 */
    private BoolQueryBuilder buildQuery(IndexProfile profile, Map<String, Object> conditions,
                                        String indexName) {
        BoolQueryBuilder boolQuery = QueryBuilders.boolQuery();
        if (conditions == null) {
            return boolQuery;
        }
        for (Map.Entry<String, Object> entry : conditions.entrySet()) {
            String key = entry.getKey();
            String value = entry.getValue() == null ? null : String.valueOf(entry.getValue());
            if (key == null || value == null || value.isEmpty()) {
                continue;
            }
            if (key.endsWith("_gte") || key.endsWith("_lte")) {
                String base = key.substring(0, key.length() - 4);
                if (!profile.timeField.equals(base)) {
                    log.warn("[ES查询服务] 忽略未知时间字段 {}（{} 的时间字段是 {}）",
                            key, indexName, profile.timeField);
                    continue;
                }
                RangeQueryBuilder range = Es9RangeQueryBuilder.range(profile.timeField)
                        .format("yyyy-MM-dd HH:mm:ss");
                if (key.endsWith("_gte")) {
                    range.gte(value);
                } else {
                    range.lte(value);
                }
                boolQuery.filter(range);
            } else if (isPlateKey(key)) {
                boolQuery.filter(buildPlateQuery(value));
            } else if (profile.routeField(key) != null) {
                boolQuery.filter(QueryBuilders.wildcardQuery(profile.routeField(key),
                        "*" + escapeWildcard(value) + "*"));
            } else if (profile.searchableFields.contains(key)) {
                boolQuery.filter(QueryBuilders.wildcardQuery(key, "*" + escapeWildcard(value) + "*"));
            } else {
                // v2 模板里快照/收费的 gantryname/roadname/... 是 index:false：
                // 查不到不是「没数据」，而是「不可检索」。必须喊出来，不能静默 0 命中。
                log.warn("[ES查询服务] 字段 {} 在 {} 上不可检索（index:false），已忽略该条件",
                        key, indexName);
            }
        }
        return boolQuery;
    }

    private static boolean isPlateKey(String key) {
        return "platenumber".equals(key) || "vehicleplate".equals(key) || "envehicleid".equals(key);
    }

    /** 索引画像：真实读别名 + 业务时间字段 + 可检索字段 + 名称维度到 route_* 的映射。 */
    static final class IndexProfile {
        final String index;
        final String timeField;
        final Set<String> searchableFields;
        final Map<String, String> routeFields;

        IndexProfile(String index, String timeField, Set<String> searchableFields,
                     Map<String, String> routeFields) {
            this.index = index;
            this.timeField = timeField;
            this.searchableFields = searchableFields;
            this.routeFields = routeFields;
        }

        String routeField(String logicalName) {
            return routeFields.get(logicalName);
        }
    }

    private IndexProfile profileOf(String indexName) {
        String n = indexName == null ? "" : indexName.toLowerCase(Locale.ROOT);
        if (n.startsWith("snapshot")) {
            return new IndexProfile(snapshotIndex, "snapshottime",
                    new HashSet<>(Arrays.asList("gantrycode", "sectioncode", "orgcode", "roadcode", "tollcode")),
                    Collections.<String, String>emptyMap());
        }
        if (n.startsWith("fee")) {
            return new IndexProfile(feeIndex, "transtime",
                    new HashSet<>(Arrays.asList("gantryid", "sectioncode", "orgcode", "roadcode", "tollcode")),
                    Collections.<String, String>emptyMap());
        }
        if (n.startsWith("trail") || n.startsWith("zdata_trail")) {
            Map<String, String> routes = new LinkedHashMap<>();
            routes.put("gantryname", "route_gantries");
            routes.put("sectionname", "route_sections");
            routes.put("roadname", "route_roads");
            routes.put("orgname", "route_orgs");
            routes.put("tollname", "route_tolls");
            routes.put("entollstationname", "route_tolls");
            routes.put("extollstationname", "route_tolls");
            return new IndexProfile(trailIndex, "extime",
                    new HashSet<>(Arrays.asList("trailtype", "entollstationid", "extollstationid")),
                    routes);
        }
        throw new IllegalArgumentException("未知索引: " + indexName);
    }

    /**
     * 测试 ES 连接健康状态
     * @return true 正常 false 异常
     */
    public boolean checkHealth() {
        try {
            return client.ping(RequestOptions.DEFAULT);
        } catch (Exception e) {
            log.error("[ES查询服务] ES 连接异常", e);
            return false;
        }
    }
}
