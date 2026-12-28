/*
 * @description V2 同步表注册表：逻辑表 → 物理表 / 主键 / 业务时间 / 索引前缀 / 字段投影。
 *              字段名严格对齐 pro-business-api 的 es/v3 模板（snapshottime/platenumber/...），
 *              保证 v2 切换后 API 查询 DSL 不用改；新增 source_table 区分 5 类抓拍。
 *              9 张表的列名/类型差异全部收敛在这里，捕获/回灌/对账共用。
 * @author deepseek-v4.1-flash
 * @date 2026-12-05
 */
package com.ruoyi.flink.common.search;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 表规格注册表（不可变、线程安全）。
 */
public final class SearchTables {

    private static final List<TableSpec> BASE;
    private static final Map<String, TableSpec> BASE_BY_LOGICAL;
    private static final Map<String, TableSpec> BASE_BY_PHYSICAL;

    /** 当前生效的规格（可被部署期前缀覆盖重建，见 {@link #applyIndexPrefixOverrides(Map)}）。 */
    private static volatile List<TableSpec> ALL;
    private static volatile Map<String, TableSpec> BY_LOGICAL;
    private static volatile Map<String, TableSpec> BY_PHYSICAL;

    static {
        List<TableSpec> specs = new ArrayList<TableSpec>();

        specs.add(spec("snapshot", "ods_rt_szdn_snapshot_flow_addcode",
                "big_id", "snapshottime", "snapshot-flow-v2", "platenumber", "platecolorcode",
                map("big_id", "big_id",
                        "datauuid", "datauuid",
                        "platenumber", "platenumber",
                        "platecolorcode", "platecolorcode",
                        "snapshottime", "snapshottime",
                        "receivedtime", "receivedtime",
                        "loadtime", "loadtime",
                        "orgcode", "orgcode",
                        "orgname", "orgname",
                        "gantrycode", "gantrycode",
                        "gantryname", "gantryname",
                        "roadcode", "roadcode",
                        "roadname", "roadname",
                        "sectioncode", "sectioncode",
                        "sectionname", "sectionname",
                        "tollcode", "tollcode",
                        "tollname", "tollname",
                        "hexcode", "hexcode",
                        "pileno", "pileno",
                        "deviceid", "deviceid",
                        "direction", "direction",
                        "laneid", "laneid",
                        "cartypecode", "cartypecode",
                        "carcolorcode", "carcolorcode",
                        "datasource", "datasource",
                        "lon", "lon",
                        "lat", "lat"),
                none()));

        specs.add(spec("prov", "ods_rt_szdn_snapshot_flow_provcapture_addcode",
                "big_id", "headcapturetime", "snapshot-flow-v2", "platenumber", "platecolorcode",
                map("big_id", "big_id",
                        "platenumber", "platenumber",
                        "platecolorcode", "platecolorcode",
                        "headcapturetime", "snapshottime",
                        "gantryid", "gantrycode",
                        "devicecode", "deviceid",
                        "datasource", "datasource"),
                none()));

        specs.add(spec("station", "ods_rt_szdn_snapshot_flow_stationcapture_addcode",
                "big_id", "snapshottime", "snapshot-flow-v2", "platenumber", "platecolorcode",
                map("big_id", "big_id",
                        "platenumber", "platenumber",
                        "platecolorcode", "platecolorcode",
                        "snapshottime", "snapshottime",
                        "tollcode", "tollcode",
                        "tollname", "tollname",
                        "orgcode", "orgcode",
                        "laneid", "laneid",
                        "datasource", "datasource"),
                none()));

        specs.add(spec("service", "ods_cxzt_fwqclls",
                "big_id", "crosstime", "snapshot-flow-v2", "plateno", null,
                map("big_id", "big_id",
                        "plateno", "platenumber",
                        "crosstime", "snapshottime",
                        "servicename", "gantryname"),
                none()));

        specs.add(spec("weight", "ods_szdn_province_border_vehicle_weight_newstructure",
                "datauuid", "checkTime", "snapshot-flow-v2", "plateNo", "plateColorCode",
                map("datauuid", "big_id",
                        "datauuid", "datauuid",
                        "plateNo", "platenumber",
                        "plateColorCode", "platecolorcode",
                        "checkTime", "snapshottime",
                        "dataSource", "datasource",
                        // 实测取值 X9/X30/X31/X11/X20 全为非数值，不能映射到 short cartypecode（会被逐条丢弃）
                        "vehicleTypeCode", "vehicletypecode",
                        "siteId", "siteid"),
                none()));

        // 收费流水表只有「入口侧」信息：extime/ex* 系列、站点 id/名称这些列在
        // ods_lwzxsfsj_fee_records_01 里**根本不存在**（该表用 entollstationhex 表示入口站）。
        // 早先按模板字段名硬映射了 10 个不存在的列，投影时被 null 跳过 → ES 里这些字段永远为空、
        // 且没有任何报错（strict 模板只拒多不拒少）。这里只映射真实存在的列。
        specs.add(spec("fee", "ods_lwzxsfsj_fee_records_01",
                "big_id", "transtime", "fee-records-v2", "vehicleplate", "plate_color",
                map("big_id", "big_id",
                        "vehicleplate", "vehicleplate",
                        "transtime", "transtime",
                        "entime", "entime",
                        "lastgantrytime", "lastgantrytime",
                        "fee", "fee",
                        "payfee", "payfee",
                        "discountfee", "discountfee",
                        "feemileage", "feemileage",
                        "entolllaneid", "entolllaneid",
                        "gantryid", "gantryid",
                        "dealstatus", "dealstatus",
                        "passstate", "passstate"),
                none()));

        specs.add(spec("fee_enter", "ods_lwzxsfsj_fee_station_enter_01",
                "big_id", "entime", "fee-records-v2", "vehicleid", null,
                map("big_id", "big_id",
                        "vehicleid", "vehicleplate",
                        "entime", "entime",
                        "entollstationid", "entollstationid",
                        "entolllaneid", "entolllaneid",
                        "enweight", "enweight",
                        "enaxlecount", "axlecount"),
                none()));

        specs.add(spec("fee_exit", "ods_lwzxsfsj_fee_station_exit_01",
                "big_id", "extime", "fee-records-v2", "envehicleid", null,
                map("big_id", "big_id",
                        "envehicleid", "vehicleplate",
                        "extime", "extime",
                        "entime", "entime",
                        "entollstationid", "entollstationid",
                        "entollstationname", "entollstationname",
                        "extollstationid", "extollstationid",
                        "extollstationname", "extollstationname",
                        "entolllaneid", "entolllaneid",
                        "extolllaneid", "extolllaneid",
                        "envehicleclass", "envehicleclass",
                        "exvehicleclass", "exvehicleclass",
                        "enweight", "enweight",
                        "exweight", "exweight",
                        "fee", "fee",
                        "payfee", "payfee",
                        "discountfee", "discountfee"),
                none()));

        specs.add(spec("trail", "zdata_trail_fitting",
                "cid", "extime", "trail-fitting-v2", "envehicleid", null,
                map("cid", "cid",
                        "envehicleid", "envehicleid",
                        "exvehicleid", "exvehicleid",
                        "extime", "extime",
                        "entime", "entime",
                        "enaxlecount", "enaxlecount",
                        "envehicleclass", "envehicleclass",
                        "exvehicleclass", "exvehicleclass",
                        "enweight", "enweight",
                        "exweight", "exweight",
                        "entolllaneid", "entolllaneid",
                        "extolllaneid", "extolllaneid",
                        "entollstationid", "entollstationid",
                        "extollstationid", "extollstationid",
                        "entollstationname", "entollstationname",
                        "extollstationname", "extollstationname",
                        "trailtype", "trailtype"),
                Arrays.asList("point_count", "first_capture_time", "last_capture_time",
                        "route_gantries", "route_sections", "route_roads", "route_orgs",
                        "route_truncated")));

        ALL = Collections.unmodifiableList(specs);
        Map<String, TableSpec> byLogical = new LinkedHashMap<String, TableSpec>();
        Map<String, TableSpec> byPhysical = new LinkedHashMap<String, TableSpec>();
        for (TableSpec spec : specs) {
            byLogical.put(spec.logicalName(), spec);
            byPhysical.put(spec.physicalTable(), spec);
        }
        BASE = ALL;
        BASE_BY_LOGICAL = Collections.unmodifiableMap(byLogical);
        BASE_BY_PHYSICAL = Collections.unmodifiableMap(byPhysical);
        BY_LOGICAL = BASE_BY_LOGICAL;
        BY_PHYSICAL = BASE_BY_PHYSICAL;
    }

    private SearchTables() {
    }

    public static List<TableSpec> all() {
        return ALL;
    }

    public static TableSpec byLogical(String name) {
        return BY_LOGICAL.get(name);
    }

    public static TableSpec byPhysical(String table) {
        return BY_PHYSICAL.get(table);
    }

    /** 需要在 ES 建索引的逻辑表（去重）。 */
    public static List<String> logicalNames() {
        List<String> names = new ArrayList<String>();
        for (TableSpec spec : ALL) {
            if (!names.contains(spec.logicalName())) {
                names.add(spec.logicalName());
            }
        }
        return names;
    }

    // ============================================================
    // 部署期索引前缀覆盖（新旧链路切换用）
    // ============================================================

    /**
     * 解析 {@code --index-prefix=...}，两种键都接受：
     * <ul>
     *   <li>逻辑表名：{@code snapshot=snapshot-flow}（只切这一类抓拍）</li>
     *   <li>旧索引前缀：{@code snapshot-flow-v2=snapshot-flow}（一次覆盖该前缀下所有逻辑表）</li>
     * </ul>
     *
     * <p>空串/null 返回空 Map（表示不覆盖）。解析失败直接抛 IllegalArgumentException：
     * 索引前缀写错的后果是「数据写进没人读的索引」，静默降级比启动失败危险得多。</p>
     */
    public static Map<String, String> parseIndexPrefixOverrides(String spec) {
        Map<String, String> overrides = new LinkedHashMap<String, String>();
        if (spec == null || spec.trim().isEmpty()) {
            return overrides;
        }
        for (String pair : spec.split(",")) {
            String item = pair.trim();
            if (item.isEmpty()) {
                continue;
            }
            int eq = item.indexOf('=');
            if (eq <= 0 || eq == item.length() - 1) {
                throw new IllegalArgumentException("--index-prefix 项格式应为 逻辑表=前缀 或 旧前缀=新前缀，实际: " + item
                        + "（整串示例: snapshot-flow-v2=snapshot-flow,fee-records-v2=fee-records,trail-fitting-v2=trail-fitting）");
            }
            String key = item.substring(0, eq).trim();
            String prefix = item.substring(eq + 1).trim();
            checkIndexPrefix(key, prefix);
            if (BASE_BY_LOGICAL.containsKey(key)) {
                overrides.put(key, prefix);
                continue;
            }
            // 也接受「旧前缀=新前缀」：snapshot-flow-v2 下有 5 个逻辑表（snapshot/prov/station/service/weight），
            // 按逻辑表逐个写容易漏；按前缀写一次覆盖全部，漏配的风险小得多。
            int matched = 0;
            for (TableSpec base : BASE) {
                if (base.indexPrefix().equals(key)) {
                    overrides.put(base.logicalName(), prefix);
                    matched++;
                }
            }
            if (matched == 0) {
                throw new IllegalArgumentException("未知逻辑表或索引前缀 " + key + "，可选逻辑表: "
                        + BASE_BY_LOGICAL.keySet() + "，可选前缀: " + basePrefixes());
            }
        }
        return overrides;
    }

    /** 代码里默认的索引前缀集合（诊断/报错提示用）。 */
    public static java.util.Set<String> basePrefixes() {
        java.util.Set<String> prefixes = new java.util.LinkedHashSet<String>();
        for (TableSpec base : BASE) {
            prefixes.add(base.indexPrefix());
        }
        return prefixes;
    }

    /** ES 索引名前缀合法性：小写、不以 {@code - _ +} 开头、不含 {@code \ / * ? " < > | , # :} 与空格。 */
    private static void checkIndexPrefix(String key, String prefix) {
        if (prefix.isEmpty()) {
            throw new IllegalArgumentException(key + " 的索引前缀不能为空");
        }
        if (!prefix.equals(prefix.toLowerCase(java.util.Locale.ROOT))) {
            throw new IllegalArgumentException("索引前缀必须小写: " + prefix);
        }
        char first = prefix.charAt(0);
        if (first == '-' || first == '_' || first == '+') {
            throw new IllegalArgumentException("索引前缀不能以 " + first + " 开头: " + prefix);
        }
        if (prefix.matches(".*[\\\\/*?\"<>|,#:\\s].*")) {
            throw new IllegalArgumentException("索引前缀含非法字符: " + prefix);
        }
        if (prefix.length() + 7 > 255) {
            throw new IllegalArgumentException("索引前缀过长（加 -YYYYMM 后超过 255 字节）: " + prefix);
        }
    }

    /**
     * 应用前缀覆盖（进程级，一次性设置；重复调用以最后一次为准）。
     *
     * <p>切换场景：v2 默认写 {@code snapshot-flow-v2-YYYYMM}，v3 API 读 {@code snapshot-flow-YYYYMM}。
     * 生产切换时把作业参数设成 {@code --index-prefix=snapshot=snapshot-flow,...}，
     * 写入、回灌、对账、DLQ 重放就都落在 v3 索引上，不用改代码、不用重新打包。</p>
     *
     * @return 覆盖后的 逻辑表 → 前缀 全量映射（含未被覆盖的默认值），便于启动日志核对
     */
    public static synchronized Map<String, String> applyIndexPrefixOverrides(Map<String, String> overrides) {
        List<TableSpec> resolved = new ArrayList<TableSpec>(BASE.size());
        Map<String, TableSpec> byLogical = new LinkedHashMap<String, TableSpec>();
        Map<String, TableSpec> byPhysical = new LinkedHashMap<String, TableSpec>();
        for (TableSpec spec : BASE) {
            String prefix = overrides == null ? null : overrides.get(spec.logicalName());
            TableSpec effective = prefix == null ? spec : spec.withIndexPrefix(prefix);
            resolved.add(effective);
            byLogical.put(effective.logicalName(), effective);
            byPhysical.put(effective.physicalTable(), effective);
        }
        ALL = Collections.unmodifiableList(resolved);
        BY_LOGICAL = Collections.unmodifiableMap(byLogical);
        BY_PHYSICAL = Collections.unmodifiableMap(byPhysical);

        Map<String, String> effective = new LinkedHashMap<String, String>();
        for (TableSpec spec : resolved) {
            if (!effective.containsKey(spec.logicalName())) {
                effective.put(spec.logicalName(), spec.indexPrefix());
            }
        }
        return effective;
    }

    /** 撤销覆盖，恢复代码里的默认前缀（单测用；生产进程不会调用）。 */
    public static synchronized void resetIndexPrefixOverrides() {
        ALL = BASE;
        BY_LOGICAL = BASE_BY_LOGICAL;
        BY_PHYSICAL = BASE_BY_PHYSICAL;
    }

    /** 当前生效的 逻辑表 → 索引前缀（启动日志/诊断用）。 */
    public static Map<String, String> currentIndexPrefixes() {
        Map<String, String> current = new LinkedHashMap<String, String>();
        for (TableSpec spec : ALL) {
            if (!current.containsKey(spec.logicalName())) {
                current.put(spec.logicalName(), spec.indexPrefix());
            }
        }
        return current;
    }

    private static TableSpec spec(String logical, String physical, String key, String time,
                                  String indexPrefix, String plateColumn, String colorCodeColumn,
                                  Map<String, String> fields, List<String> passthrough) {
        return new TableSpec(logical, physical, key, time, indexPrefix, plateColumn, colorCodeColumn,
                fields, passthrough);
    }

    private static Map<String, String> map(String... kv) {
        Map<String, String> m = new LinkedHashMap<String, String>();
        for (int i = 0; i + 1 < kv.length; i += 2) {
            m.put(kv[i], kv[i + 1]);
        }
        return m;
    }

    private static List<String> none() {
        return Collections.emptyList();
    }
}
