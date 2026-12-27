/*
 * @description Opt2OdsMapper 单元测试：主表维表/码表/分口径/hex/IP/经纬度转换、
 *              39 号 ext 列转换与稀疏写、opt2 归档 zlib 压缩回环与确定性主键幂等。
 * @author WorkBuddy AI
 * @date 2026-12-26
 */
package com.ruoyi.flink.common.jdbc;

import com.ruoyi.flink.common.enumtype.StateType;
import org.junit.jupiter.api.Test;

import java.nio.charset.StandardCharsets;
import java.sql.Timestamp;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;

class Opt2OdsMapperTest {

    private static Opt2OdsMapper.Dictionaries dict() {
        Opt2OdsMapper.Dictionaries d = new Opt2OdsMapper.Dictionaries();
        d.gantryByCode.put("G151736058000810010", 101);
        d.gantryLonLat.put(101, new int[]{116017576, 26701669});
        d.roadByCode.put("G70", 3);
        d.sectionByCode.put("S1", 5);
        d.tollByCode.put("G1517360580030", 494);
        d.orgByCode.put("360000009", 77);
        d.obuBySn.put("OBUSN001", 88);
        d.locByName.put("宜春管理中心金山省界", 1394);
        d.locByCode.put("bwlocation:1394", 1394);
        Map<String, Integer> cc = new HashMap<String, Integer>();
        cc.put("BYD", 12);
        d.codeMap.put("car_brand", cc);
        Map<String, Integer> ds = new HashMap<String, Integer>();
        ds.put("ZdTrails:GantryCapture", 1);
        ds.put("ZdTrails:BorderWeighing", 4);
        d.codeMap.put("datasource", ds);
        Map<String, Integer> vc = new HashMap<String, Integer>();
        vc.put("Z", 0);
        d.codeMap.put("vehicle_color", vc);
        Map<String, Integer> vt = new HashMap<String, Integer>();
        vt.put("X99", 0);
        d.codeMap.put("vehicle_type", vt);
        Map<String, Integer> dt = new HashMap<String, Integer>();
        dt.put("weigh", 1);
        d.codeMap.put("data_type", dt);
        return d;
    }

    private static Map<String, TableSchema> extSchemas() {
        Map<String, TableSchema> m = new HashMap<String, TableSchema>();
        List<TableSchema.Column> feeCols = new ArrayList<TableSchema.Column>();
        feeCols.add(new TableSchema.Column("big_id", "bigint", false));
        feeCols.add(new TableSchema.Column("balance_after", "bigint", true));
        feeCols.add(new TableSchema.Column("tac", "varchar(8)", true));
        feeCols.add(new TableSchema.Column("discount_fee_group", "varchar(64)", true));
        m.put("ods_lwzxsfsj_fee_records_01_ext",
                TableSchema.of("jl_data01", "fee_ext", feeCols, "big_id"));

        List<TableSchema.Column> exitCols = new ArrayList<TableSchema.Column>();
        exitCols.add(new TableSchema.Column("big_id", "bigint", false));
        exitCols.add(new TableSchema.Column("split_province", "jsonb", true));
        exitCols.add(new TableSchema.Column("prov_fee", "integer", true));
        m.put("ods_lwzxsfsj_fee_station_exit_01_ext",
                TableSchema.of("jl_data01", "exit_ext", exitCols, "big_id"));
        return m;
    }

    @Test
    void gantryMappingMatchesOpt2Rules() {
        Map<String, Object> p = new LinkedHashMap<String, Object>();
        p.put("big_id", "legacy-1");
        p.put("snapshottime", "2025-10-01 10:05:45");
        p.put("lon", 116.017576D);
        p.put("lat", 26.701669D);
        p.put("deviceip", "36.101.174.42");
        p.put("gantrycode", "G151736058000810010");
        p.put("roadcode", "G70");
        p.put("orgcode", "360000009");
        p.put("laneid", 3);
        p.put("platenumber", "赣K05828");
        p.put("carbrand", "BYD");
        p.put("datasource", "ZdTrails:GantryCapture");
        p.put("datauuid", "a9735934-c7a2-4151-9fc8-d15fbe6a2c76");

        Opt2OdsMapper mapper = new Opt2OdsMapper(dict());
        Opt2OdsMapper.Row row = mapper.map(StateType.GANTRY_CAPTURE, p,
                Timestamp.valueOf("2025-10-01 10:05:45").getTime(), extSchemas());
        assertThat(row.main.get("lon")).isEqualTo(116017576);
        assertThat(row.main.get("lat")).isEqualTo(26701669);
        assertThat(row.main.get("device_ip")).isEqualTo(610643498);
        assertThat(row.main.get("gantry_id")).isEqualTo(101);
        assertThat(row.main.get("org_id")).isEqualTo(77);
        assertThat(row.main.get("car_brand")).isEqualTo(12);
        assertThat(row.main.get("datasource")).isEqualTo(1);
        assertThat(row.main.get("plate")).isEqualTo("赣K05828");
        assertThat(row.main.get("datauuid")).isEqualTo("a9735934-c7a2-4151-9fc8-d15fbe6a2c76");
        assertThat(row.bigId).isPositive();
        assertThat(row.ext).isNull();
    }

    @Test
    void feeMoneyIsFenAndExtColumnsConverted() {
        Map<String, Object> p = new HashMap<String, Object>();
        p.put("vehicleplate", "鲁H63V17_1");
        p.put("fee", "694.00");
        p.put("payfee", 730);
        p.put("discountfee", 36);
        p.put("transfee", 694);
        p.put("terminalno", "21360007FE91");
        p.put("terminaltransno", "3D65A4");
        p.put("enlanetype", "0F");
        p.put("transtime", "2025-10-01 11:00:00");
        p.put("tac", "A2ADE92B");
        p.put("balanceafter", "4294967295.00");

        Opt2OdsMapper mapper = new Opt2OdsMapper(dict());
        Opt2OdsMapper.Row row = mapper.map(StateType.FEE_RECORD, p,
                System.currentTimeMillis(), extSchemas());
        assertThat(row.main.get("fee")).isEqualTo(694);
        assertThat(row.main.get("pay_fee")).isEqualTo(730);
        assertThat(row.main.get("trans_fee")).isEqualTo(694);
        assertThat(row.main.get("plate_color")).isEqualTo(1);
        assertThat(row.main.get("plate")).isEqualTo("鲁H63V17");
        assertThat(row.main.get("terminal_no")).isEqualTo(36515812474513L);
        assertThat(row.main.get("terminal_trans_no")).isEqualTo(4023716L);
        assertThat(row.main.get("entry_lane_type")).isEqualTo(15);
        assertThat(row.ext).isNotNull();
        assertThat(row.ext.get("balance_after")).isEqualTo(4294967295L);
        assertThat(row.ext.get("tac")).isEqualTo("A2ADE92B");
        assertThat(row.ext.get("big_id")).isEqualTo(row.bigId);
    }

    @Test
    void sparseExtSkipsAllNullRowAndExitJsonb() {
        Opt2OdsMapper mapper = new Opt2OdsMapper(dict());
        Map<String, Object> p = new HashMap<String, Object>();
        p.put("vehicleplate", "赣K05828");
        Opt2OdsMapper.Row feeEmpty = mapper.map(StateType.FEE_RECORD, p, System.currentTimeMillis(), extSchemas());
        assertThat(feeEmpty.ext).isNull();

        p.put("splitprovince", "[{\"province\":\"36\"}]");
        p.put("provfee", 655);
        Opt2OdsMapper.Row exitRow = mapper.map(StateType.FEE_STATION_EXIT, p, System.currentTimeMillis(), extSchemas());
        assertThat(exitRow.ext).isNotNull();
        assertThat(exitRow.ext.get("split_province")).isEqualTo("[{\"province\":\"36\"}]");
        assertThat(exitRow.ext.get("prov_fee")).isEqualTo(655);
    }

    @Test
    void weightAndArchiveEncodingRoundTrip() {
        Map<String, Object> p = new LinkedHashMap<String, Object>();
        p.put("datauuid", "18f8e2af-6ebe-4b33-8f37-a688f441de37");
        p.put("location", "宜春管理中心金山省界");
        p.put("vehicleColorCode", "Z");
        p.put("vehicleTypeCode", "X99");
        p.put("dataSource", "ZdTrails:BorderWeighing");
        p.put("dataType", "weigh");
        p.put("loadRate", "0.0745");
        p.put("plateNo", "车牌图片未匹配");
        p.put("axleArray", "[{\"axleInfo\":7140},{\"axleInfo\":7657}]");
        p.put("weighingImagesArry", "[{\"snapPictureIndex\":1}]");

        Opt2OdsMapper mapper = new Opt2OdsMapper(dict());
        Opt2OdsMapper.Row row = mapper.map(StateType.BORDER_WEIGHING, p, System.currentTimeMillis(), extSchemas());
        assertThat(row.main.get("location_id")).isEqualTo(1394);
        assertThat(row.main.get("vehicle_color")).isEqualTo(0);
        assertThat(row.main.get("load_rate")).isEqualTo(745);
        assertThat(row.main.get("plate")).isNull(); // 脏车牌按迁移口径置 NULL
        assertThat(row.main.get("weighing_images")).isInstanceOf(String.class);
        byte[] axle = (byte[]) row.main.get("axle_weights_bin");
        assertThat(axle.length).isEqualTo(5);
        assertThat(axle[0] & 0xFF).isEqualTo(2);
        assertThat(((axle[1] & 0xFF) << 8) | (axle[2] & 0xFF)).isEqualTo(7140);

        Map<String, Object> a = mapper.archiveRow(StateType.BORDER_WEIGHING, p,
                1759284345000L, 1759284346000L, "device-raw-data", 2, 99L,
                "gantry:G151736058000810010", "evt-1");
        assertThat(a.get("state_type")).isEqualTo(4);
        assertThat(a.get("source_table")).isEqualTo(7);
        assertThat(a.get("payload_codec")).isEqualTo((short) 1);
        assertThat(a.get("event_id")).isInstanceOf(String.class);
        byte[] z = (byte[]) a.get("payload_z");
        try {
            String json = new String(Opt2OdsMapper.inflate(z), StandardCharsets.UTF_8);
            assertThat(json).contains("18f8e2af-6ebe-4b33-8f37-a688f441de37");
            assertThat(json).contains("车牌图片未匹配");
        } catch (Exception e) {
            throw new AssertionError(e);
        }
    }

    @Test
    void feeFastPathMatchesMapLowerColumnByColumn() {
        Map<String, Object> p = new HashMap<String, Object>();
        p.put("vehicleplate", "鲁H63V17_ 1 ");
        p.put("fee", "694.5");
        p.put("payfee", 730);
        p.put("discountfee", 36);
        p.put("transfee", 694);
        p.put("feemileage", 23.45);
        p.put("totalweight", "18500.6");
        p.put("terminalno", "21360007FE91");
        p.put("terminaltransno", "3D65A4");
        p.put("enlanetype", " 0f ");
        p.put("transtime", "2025-10-01T11:00:00");
        p.put("gantrytype", "1");
        p.put("gantryordernum", " 42 ");
        p.put("rateversion", "2025.1");
        p.put("tax", "unused");

        Opt2OdsMapper mapper = new Opt2OdsMapper(dict());
        Opt2OdsMapper.Row row = mapper.map(StateType.FEE_RECORD, p,
                1760000000000L, extSchemas());
        Payload fast = new Payload(StateType.FEE_RECORD.table());
        fast.put("big_id", 710000000000000123L);
        mapper.mapFeeFields(p, fast);

        for (Map.Entry<String, Object> e : row.main.entrySet()) {
            if ("big_id".equals(e.getKey())) {
                continue;
            }
            assertThat(fast.get(e.getKey()))
                    .as("mapFeeFields 列 %s 与通用路径一致", e.getKey())
                    .isEqualTo(e.getValue());
        }
        long nonNull = 0;
        for (Object v : row.main.values()) {
            if (v != null) {
                nonNull++;
            }
        }
        assertThat(fast.size()).isEqualTo(nonNull);
    }

    @Test
    void deterministicBigIdIsStableAndSnowflakeShaped() {
        long t1 = 1760000000000L;
        long a1 = Opt2OdsMapper.deterministicBigId(t1, "k1");
        long a2 = Opt2OdsMapper.deterministicBigId(t1, "k1");
        long b = Opt2OdsMapper.deterministicBigId(t1, "k2");
        assertThat(a1).isEqualTo(a2).isPositive().isNotEqualTo(b);
        long decodedMs = (a1 >>> 22) + 1_704_067_200_000L;
        assertThat(decodedMs).isEqualTo(t1);
    }
}
