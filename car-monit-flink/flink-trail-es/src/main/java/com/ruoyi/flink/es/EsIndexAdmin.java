/*
 * @description ES 索引模板与月索引管理。索引按「表族 + 年月」切分（snapshot-flow-YYYYMM /
 *              fee-records-YYYYMM / trail-fitting-YYYYMM），读别名指向保留期内全部月索引，
 *              写别名只指向当月索引。这样做的原因是三张表日增 70 万、三年 8 亿级，
 *              单索引会无限膨胀且无法按冷热分层；月索引还能让「删除一年前数据」变成 drop index。
 * @author claude-sonnet-4.5
 * @date 2026-12-03
 */
package com.ruoyi.flink.es;

import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;
import com.ruoyi.flink.common.es.SearchDocBuilder;
import com.ruoyi.flink.common.util.Json;

import java.io.IOException;
import java.time.YearMonth;
import java.time.format.DateTimeFormatter;

/**
 * 索引模板与月索引生命周期管理。
 *
 * <p>Mapping 关键取舍：</p>
 * <ul>
 *   <li>五个维度名称用 {@code wildcard} 类型，而不是在事实表上建 ngram：ngram(2,3) 会把
 *       每行名称膨胀 3~5 倍，而 wildcard 字段内部用 doc values + 前缀编码，索引膨胀约 1.5 倍，
 *       且支持 {@code *关键字*} 的任意位置匹配，正是「全模糊」需求要的能力；</li>
 *   <li>车牌 {@code plate_norm} 用 keyword + ngram(2,3) 子字段：车牌基数高（数十万），
 *       ngram 的召回/体积比最优，命中后用应用层 contains 复核；</li>
 *   <li>{@code dynamic: strict}：上游 ODS 增列不应导致 mapping explosion，新增字段必须显式改模板；</li>
 *   <li>不索引 {@code trailpoints}、图片路径、收费表宽字段——ES 只承担检索与列表展示。</li>
 * </ul>
 */
public final class EsIndexAdmin {

    private static final DateTimeFormatter YM = DateTimeFormatter.ofPattern("yyyyMM");

    private final EsHttpClient client;
    private final int shards;
    private final int replicas;

    public EsIndexAdmin(EsHttpClient client, int shards, int replicas) {
        this.client = client;
        this.shards = shards;
        this.replicas = replicas;
    }

    /** 索引族 → 模板名。 */
    public static String templateName(String family) {
        return family.replace('_', '-') + "-template";
    }

    /** 索引族 → 月索引前缀。 */
    public static String indexBase(String family) {
        return family.replace('_', '-');
    }

    /** 月索引名，如 {@code snapshot-flow-202612}。 */
    public static String monthlyIndex(String family, YearMonth month) {
        return indexBase(family) + "-" + YM.format(month);
    }

    /** 读别名（跨月查询用）。 */
    public static String readAlias(String family) {
        return indexBase(family) + "-read";
    }

    /** 写别名（当月写入用）。 */
    public static String writeAlias(String family) {
        return indexBase(family) + "-write";
    }

    /** 三张表的模板全部写入集群（幂等）。 */
    public void installTemplates() throws IOException {
        for (String family : new String[]{SearchDocBuilder.TABLE_SNAPSHOT,
                SearchDocBuilder.TABLE_FEE, SearchDocBuilder.TABLE_TRAIL}) {
            client.putTemplate(templateName(family), templateJson(family));
        }
    }

    /**
     * 确保指定月份的索引存在，并维护读写别名。
     *
     * @return true 表示本次新建
     */
    public boolean ensureMonth(String family, YearMonth month) throws IOException {
        String index = monthlyIndex(family, month);
        boolean created = client.createIndex(index, null);
        client.putAlias(index, readAlias(family));
        if (!created) {
            return false;
        }
        // 写别名只保留最新月：先摘掉旧月的写别名，再把当前月指过去
        String previous = monthlyIndex(family, month.minusMonths(1));
        if (client.indexExists(previous)) {
            removeAlias(previous, writeAlias(family));
        }
        client.putAlias(index, writeAlias(family));
        return true;
    }

    /** 预建 [from, to] 闭区间的月索引。 */
    public int ensureRange(String family, YearMonth from, YearMonth to) throws IOException {
        int created = 0;
        for (YearMonth month = from; !month.isAfter(to); month = month.plusMonths(1)) {
            if (ensureMonth(family, month)) {
                created++;
            }
        }
        return created;
    }

    /**
     * 把写别名收敛到指定月份（幂等）。
     *
     * <p>{@link #ensureRange} 按月份递增建索引时，写别名会被逐月「接管」，预建到未来月份后
     * 写别名会停在未来的空索引上，外部按别名写入的数据就会写错位置。初始化结束必须显式收敛。</p>
     */
    public void pinWriteAlias(String family, YearMonth month) throws IOException {
        String alias = writeAlias(family);
        String target = monthlyIndex(family, month);
        ObjectNode body = Json.newObject();
        ArrayNode actions = body.putArray("actions");
        // 通配摘除：一次性清掉所有月索引上的写别名，避免历史脏指向
        actions.addObject().putObject("remove")
                .put("index", indexBase(family) + "-*")
                .put("alias", alias)
                .put("must_exist", false);
        actions.addObject().putObject("add").put("index", target).put("alias", alias);
        client.applyAliases(body.toString(), alias + " -> " + target);
    }

    /** 摘除别名指向（索引或别名不存在时忽略）。 */
    public void removeAlias(String index, String alias) {
        try {
            client.removeAlias(index, alias);
        } catch (IOException e) {
            // 别名不存在不阻断主流程
        }
    }

    /**
     * 生成索引模板 JSON。
     *
     * @param family 索引族（snapshot_flow / fee_records / trail_fitting）
     */
    public String templateJson(String family) {
        ObjectNode root = Json.newObject();
        root.putArray("index_patterns").add(indexBase(family) + "-*");
        root.put("order", 100);

        ObjectNode settings = root.putObject("settings");
        settings.put("number_of_shards", shards);
        settings.put("number_of_replicas", replicas);
        settings.put("refresh_interval", "5s");
        settings.put("max_result_window", 10000);
        // 单分片写入 8 亿级文档时，translog 频繁 fsync 会成为瓶颈；按请求持久化在测试/回灌场景足够
        settings.put("translog.durability", "async");
        settings.put("translog.sync_interval", "5s");

        ObjectNode analysis = settings.putObject("analysis");
        ObjectNode tokenizer = analysis.putObject("tokenizer").putObject("plate_ngram_tokenizer");
        tokenizer.put("type", "ngram");
        tokenizer.put("min_gram", 2);
        tokenizer.put("max_gram", 3);
        tokenizer.putArray("token_chars").add("letter").add("digit");
        ObjectNode analyzer = analysis.putObject("analyzer");
        ObjectNode plateNgram = analyzer.putObject("plate_ngram");
        plateNgram.put("type", "custom");
        plateNgram.put("tokenizer", "plate_ngram_tokenizer");
        plateNgram.putArray("filter").add("lowercase");
        ObjectNode plateSearch = analyzer.putObject("plate_search");
        plateSearch.put("type", "custom");
        plateSearch.put("tokenizer", "keyword");
        plateSearch.putArray("filter").add("lowercase");

        ObjectNode mappings = root.putObject("mappings");
        mappings.put("dynamic", "strict");
        ObjectNode properties = mappings.putObject("properties");

        keyword(properties, "id");
        keyword(properties, "table");
        keyword(properties, "source_table");
        date(properties, "biz_time");

        // 车牌：keyword 精确 + ngram 子字段模糊
        ObjectNode plateNorm = properties.putObject("plate_norm");
        plateNorm.put("type", "keyword");
        ObjectNode plateFields = plateNorm.putObject("fields");
        ObjectNode ngram = plateFields.putObject("ngram");
        ngram.put("type", "text");
        ngram.put("analyzer", "plate_ngram");
        ngram.put("search_analyzer", "plate_search");
        keyword(properties, "plate_raw");
        keyword(properties, "plate_core");
        keyword(properties, "plate_color_code");
        keyword(properties, "plate_parse_status");

        // 五个维度：编码精确 + 名称 wildcard 全模糊
        keyword(properties, "org_code");
        keyword(properties, "section_code");
        keyword(properties, "road_code");
        keyword(properties, "gantry_code");
        keyword(properties, "toll_code");
        wildcard(properties, "org_name");
        wildcard(properties, "section_name");
        wildcard(properties, "road_name");
        wildcard(properties, "gantry_name");
        wildcard(properties, "toll_name");

        if (SearchDocBuilder.TABLE_SNAPSHOT.equals(family)) {
            date(properties, "snapshottime");
            keyword(properties, "deviceip");
            keyword(properties, "pileno");
            integer(properties, "laneid");
            integer(properties, "direction");
            integer(properties, "cartypecode");
            number(properties, "lon");
            number(properties, "lat");
        } else if (SearchDocBuilder.TABLE_FEE.equals(family)) {
            date(properties, "transtime");
            date(properties, "entime");
            keyword(properties, "entollstationhex");
            keyword(properties, "gantryhex");
            keyword(properties, "vehicleclass");
            keyword(properties, "entollstationname");
            keyword(properties, "extollstationname");
            number(properties, "fee");
            number(properties, "payfee");
            integer(properties, "axlecount");
        } else {
            date(properties, "extime");
            date(properties, "entime");
            keyword(properties, "entollstationid");
            keyword(properties, "extollstationid");
            keyword(properties, "entollstationname");
            keyword(properties, "extollstationname");
            keyword(properties, "envehicleid");
            keyword(properties, "exvehicleid");
            integer(properties, "trailtype");
            integer(properties, "point_count");
        }
        return root.toString();
    }

    private void keyword(ObjectNode properties, String name) {
        properties.putObject(name).put("type", "keyword").put("ignore_above", 512);
    }

    private void wildcard(ObjectNode properties, String name) {
        properties.putObject(name).put("type", "wildcard");
    }

    private void date(ObjectNode properties, String name) {
        ObjectNode node = properties.putObject(name);
        node.put("type", "date");
        node.put("format", "strict_date_optional_time||epoch_millis");
    }

    private void integer(ObjectNode properties, String name) {
        properties.putObject(name).put("type", "integer");
    }

    private void number(ObjectNode properties, String name) {
        properties.putObject(name).put("type", "double");
    }
}
