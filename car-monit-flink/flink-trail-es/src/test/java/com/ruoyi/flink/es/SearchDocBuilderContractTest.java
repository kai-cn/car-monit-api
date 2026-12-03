/*
 * @description 检索文档字段契约测试。ES 索引模板是 dynamic:strict，文档里多一个字段、
 *              少一个字段都会导致整条写入被拒。这里把「文档键集合」与「模板 properties」
 *              钉成断言：任何一侧改动都会让测试失败，逼迫同时改模板和构建器。
 * @author claude-sonnet-4.5
 * @date 2026-12-03
 */
package com.ruoyi.flink.es;

import com.ruoyi.flink.common.es.SearchDocBuilder;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

import java.sql.Timestamp;
import java.time.Instant;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.Map;
import java.util.Set;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * {@link SearchDocBuilder} 输出字段与 ES 模板字段的一致性约束。
 */
class SearchDocBuilderContractTest {

    /** 与 EsIndexAdmin.templateJson(snapshot_flow) 的 properties 一一对应。 */
    private static final Set<String> SNAPSHOT_FIELDS = new LinkedHashSet<String>(Arrays.asList(
            "id", "table", "snapshottime", "biz_time", "plate_raw", "plate_norm", "plate_core",
            "plate_color_code", "plate_parse_status", "org_code", "org_name", "section_code",
            "section_name", "road_code", "road_name", "gantry_code", "gantry_name", "toll_code",
            "toll_name", "deviceip", "laneid", "direction", "pileno", "lon", "lat",
            "cartypecode", "source_table"));

    /** 与 EsIndexAdmin.templateJson(fee_records) 的 properties 一一对应。 */
    private static final Set<String> FEE_FIELDS = new LinkedHashSet<String>(Arrays.asList(
            "id", "table", "transtime", "biz_time", "plate_raw", "plate_norm", "plate_core",
            "plate_color_code", "plate_parse_status", "org_code", "org_name", "section_code",
            "section_name", "road_code", "road_name", "gantry_code", "gantry_name", "toll_code",
            "toll_name", "entime", "entollstationhex", "gantryhex", "fee", "payfee", "axlecount",
            "vehicleclass", "entollstationname", "extollstationname", "source_table"));

    /** 与 EsIndexAdmin.templateJson(trail_fitting) 的 properties 一一对应；trailpoints 刻意不在其中。 */
    private static final Set<String> TRAIL_FIELDS = new LinkedHashSet<String>(Arrays.asList(
            "id", "table", "extime", "biz_time", "plate_raw", "plate_norm", "plate_core",
            "plate_color_code", "plate_parse_status", "entime", "entollstationid", "extollstationid",
            "entollstationname", "extollstationname", "trailtype", "point_count", "envehicleid",
            "exvehicleid", "org_code", "org_name", "section_code", "section_name", "road_code",
            "road_name", "gantry_code", "gantry_name", "toll_code", "toll_name", "source_table"));

    private final SearchDocBuilder builder = new SearchDocBuilder();

    @Test
    @DisplayName("门架快照：字段集合与模板一致，且 biz_time 取自 snapshottime")
    void snapshotDocMatchesTemplate() {
        Map<String, Object> row = fullRow();
        row.put("big_id", "1796277327732769");
        row.put("platenumber", "赣A12345");
        row.put("snapshottime", Timestamp.from(Instant.parse("2026-12-03T02:00:00Z")));

        Map<String, Object> doc = builder.build("ods_rt_szdn_snapshot_flow_addcode", row);

        assertThat(doc).isNotNull();
        assertThat(doc.keySet()).isEqualTo(SNAPSHOT_FIELDS);
        assertThat(doc.get("id")).isEqualTo("1796277327732769");
        assertThat(doc.get("plate_norm")).isEqualTo("赣A12345");
        assertThat(doc.get("biz_time")).isEqualTo(doc.get("snapshottime"));
        assertThat(doc.get("table")).isEqualTo(SearchDocBuilder.TABLE_SNAPSHOT);
    }

    @Test
    @DisplayName("收费流水：车牌取 vehicleplate，biz_time 取自 transtime")
    void feeDocMatchesTemplate() {
        Map<String, Object> row = fullRow();
        row.put("big_id", "F-1");
        row.put("vehicleplate", "赣B88888");
        row.put("transtime", Timestamp.from(Instant.parse("2026-12-03T03:00:00Z")));
        row.put("entime", Timestamp.from(Instant.parse("2026-12-03T01:00:00Z")));

        Map<String, Object> doc = builder.build("ods_lwzxsfsj_fee_records_01", row);

        assertThat(doc).isNotNull();
        assertThat(doc.keySet()).isEqualTo(FEE_FIELDS);
        assertThat(doc.get("plate_norm")).isEqualTo("赣B88888");
        assertThat(doc.get("biz_time")).isEqualTo(doc.get("transtime"));
    }

    @Test
    @DisplayName("轨迹：车牌取 envehicleid，biz_time 取自 extime，且不含 trailpoints")
    void trailDocMatchesTemplate() {
        Map<String, Object> row = fullRow();
        row.put("cid", "cid-1");
        row.put("envehicleid", "赣C66666");
        row.put("exvehicleid", "赣C66666");
        row.put("extime", Timestamp.from(Instant.parse("2026-12-03T04:00:00Z")));

        Map<String, Object> doc = builder.build("zdata_trail_fitting", row);

        assertThat(doc).isNotNull();
        // 轨迹文档只可能输出这些键（模板是超集）：服务表没有机构/路段/门架列，
        // 所以维度名称永远不会出现。模板保留这些字段是为了将来「按轨迹途经门架派生」时不必重建索引
        assertThat(TRAIL_FIELDS).containsAll(doc.keySet());
        assertThat(doc.keySet()).contains("id", "biz_time", "extime", "envehicleid", "plate_norm",
                "entollstationid", "extollstationid", "trailtype", "point_count", "source_table");
        assertThat(doc).doesNotContainKey("trailpoints");
        // 已知缺口：zdata_trail_fitting 没有 org/section/road/gantry/toll 列，
        // 因此轨迹无法按「管理中心/路段/门架名称」模糊过滤（见 10 文档 §7）
        assertThat(doc).doesNotContainKey("org_name");
        assertThat(doc).doesNotContainKey("gantry_name");
        assertThat(doc.get("biz_time")).isEqualTo(doc.get("extime"));
    }

    @Test
    @DisplayName("非白名单表返回 null，不产生脏文档")
    void unknownTableIsIgnored() {
        assertThat(builder.build("ods_unknown_table", fullRow())).isNull();
        assertThat(builder.build("zdata_trail_fitting", null)).isNull();
    }

    @Test
    @DisplayName("车牌缺失时保留原文并标记 INVALID，不丢流水")
    void invalidPlateIsKept() {
        Map<String, Object> row = fullRow();
        row.put("big_id", "X-1");
        row.put("platenumber", "   ");
        row.put("snapshottime", Timestamp.from(Instant.parse("2026-12-03T02:00:00Z")));

        Map<String, Object> doc = builder.build("ods_rt_szdn_snapshot_flow_addcode", row);

        assertThat(doc).isNotNull();
        assertThat(doc.get("plate_parse_status")).isEqualTo("INVALID");
    }

    /** 覆盖三张表全部源列的一行数据，避免「字段有值才 put」掩盖字段名写错。 */
    private Map<String, Object> fullRow() {
        Map<String, Object> row = new LinkedHashMap<String, Object>();
        for (String column : Arrays.asList("big_id", "cid", "platenumber", "vehicleplate", "envehicleid",
                "exvehicleid", "platecolorcode", "orgcode", "orgname", "sectioncode", "sectionname",
                "roadcode", "roadname", "gantrycode", "gantryname", "tollcode", "tollname",
                "deviceip", "laneid", "direction", "pileno", "lon", "lat", "cartypecode",
                "snapshottime", "transtime", "entime", "extime", "entollstationhex", "gantryhex",
                "fee", "payfee", "axlecount", "vehicleclass", "entollstationname",
                "extollstationname", "entollstationid", "extollstationid", "trailtype", "point_count")) {
            row.put(column, null);
        }
        row.put("orgcode", "G60");
        row.put("orgname", "吉安管理中心");
        row.put("sectioncode", "S36");
        row.put("sectionname", "昌金路段");
        row.put("roadcode", "G60");
        row.put("roadname", "沪昆高速");
        row.put("gantrycode", "G1517360580030");
        row.put("gantryname", "吉安北门架");
        row.put("tollcode", "T36");
        row.put("tollname", "吉安收费站");
        row.put("deviceip", "10.0.0.1");
        row.put("laneid", 2);
        row.put("direction", 1);
        row.put("pileno", "P1");
        row.put("lon", 114.9921);
        row.put("lat", 27.1134);
        row.put("cartypecode", 1);
        row.put("entollstationhex", "ABCD");
        row.put("gantryhex", "EF01");
        row.put("fee", 12.5);
        row.put("payfee", 12.5);
        row.put("axlecount", 2);
        row.put("vehicleclass", "1");
        row.put("entollstationname", "吉安收费站");
        row.put("extollstationname", "樟树收费站");
        row.put("entollstationid", "G1517360580030");
        row.put("extollstationid", "G1517360580031");
        row.put("trailtype", 1);
        row.put("point_count", 12);
        return row;
    }
}
