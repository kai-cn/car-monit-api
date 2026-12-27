import com.ruoyi.flink.common.jdbc.Opt2ExtMappings;
import com.ruoyi.flink.common.jdbc.Opt2OdsMapper;
import com.ruoyi.flink.common.jdbc.Payload;
import com.ruoyi.flink.simulator.bulk.Opt2ExtFiller;
import com.ruoyi.flink.common.enumtype.StateType;

import java.sql.Connection;
import java.sql.DriverManager;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;

public class EquivCheck {
    static final long FIXED_BIG_ID = 710000000000000123L;
    static final String MAIN_TABLE = StateType.FEE_RECORD.table();
    static final String EXT_TABLE = Opt2OdsMapper.extTableOf(StateType.FEE_RECORD);

    public static void main(String[] args) throws Exception {
        String mode = args[0];
        try (Connection conn = DriverManager.getConnection(
                "jdbc:postgresql://127.0.0.1:5433/traffic", "postgres", "pg-test-2026")) {
            Opt2OdsMapper.Dictionaries dict = Opt2OdsMapper.Dictionaries.load(conn, "jl_verify");
            Opt2OdsMapper mapper = new Opt2OdsMapper(dict);
            MAIN_COLS = columns(conn, MAIN_TABLE);
            EXT_COLS = columns(conn, EXT_TABLE);
            for (int v = 0; v < variants().size(); v++) {
                Map<String, Object> input = variants().get(v);
                Map<String, Object> main;
                if ("old".equals(mode)) {
                    Opt2OdsMapper.Row row = mapper.mapLower(StateType.FEE_RECORD, input, 1764518399000L, null);
                    main = row.main;
                    main.put("big_id", FIXED_BIG_ID);
                } else {
                    Payload p = new Payload(MAIN_TABLE);
                    p.put("big_id", FIXED_BIG_ID);
                    mapper.mapFeeFields(input, p);
                    main = p;
                }
                Map<String, Object> ext;
                if ("old".equals(mode)) {
                    ext = Opt2ExtFiller.fill(EXT_TABLE, FIXED_BIG_ID, main);
                } else {
                    Payload p = new Payload(EXT_TABLE);
                    Opt2ExtFiller.fillInto(p, EXT_TABLE, FIXED_BIG_ID, main);
                    ext = p;
                }
                System.out.println("### VARIANT " + v);
                dump("MAIN", main, MAIN_COLS);
                dump("EXT", ext, EXT_COLS);
            }
        }
    }

    static List<String> MAIN_COLS;
    static List<String> EXT_COLS;

    static List<String> columns(Connection conn, String table) throws Exception {
        List<String> cols = new ArrayList<String>();
        try (java.sql.ResultSet rs = conn.getMetaData().getColumns(null, "jl_verify", table, null)) {
            while (rs.next()) {
                cols.add(rs.getString("COLUMN_NAME"));
            }
        }
        java.util.Collections.sort(cols);
        return cols;
    }

    static void dump(String tag, Map<String, Object> m, List<String> cols) {
        System.out.println("--- " + tag + " (" + cols.size() + ") ---");
        for (String key : cols) {
            Object val = m.get(key);
            String type = val == null ? "NULL" : val.getClass().getSimpleName();
            System.out.println(key + "\t" + type + ":" + String.valueOf(val));
        }
    }

    static List<Map<String, Object>> variants() {
        List<Map<String, Object>> list = new ArrayList<Map<String, Object>>();
        Map<String, Object> base = new LinkedHashMap<String, Object>();
        base.put("big_id", "1001");
        base.put("gantryid", "G003536000001");
        base.put("gantryhex", "0A1B2C3D4E5F");
        base.put("lon", 114.1234);
        base.put("lat", 22.5678);
        base.put("gantrytype", "1");
        base.put("gantryordernum", "12");
        base.put("transtime", "2025-11-30 15:00:00");
        base.put("vehicleplate", "赣A12345_1");
        base.put("entime", "2025-11-30 14:00:00");
        base.put("entolllaneid", "G001201");
        base.put("entollstationhex", "G0012");
        base.put("fee", 12.5);
        base.put("payfee", 12.5);
        base.put("discountfee", 0);
        base.put("feemileage", 23.45);
        base.put("mediatype", "1");
        base.put("tradetype", "1");
        base.put("transtype", "1");
        base.put("servicetype", "1");
        base.put("passid", "P1001");
        base.put("tradeid", "T1001");
        base.put("axlecount", 2);
        base.put("totalweight", 18500.6);
        base.put("obuvehicleplate", "赣A12345");
        base.put("obuvehicletype", "1");
        base.put("feevehicletype", "1");
        base.put("vehicleclass", 1);
        base.put("vehicletype", 3);
        base.put("cpuvehicleplate", "赣A12345");
        base.put("cpuvehicletype", "1");
        base.put("obuid", "142321000000001");
        base.put("obusn", "OBU-SN-001");
        base.put("obumac", "AABBCCDDEEFF");
        base.put("receivetime", "2025-11-30 15:00:02");
        base.put("stationdbtime", "2025-11-30 15:00:02");
        base.put("stationdealtime", "2025-11-30 15:00:01");
        base.put("stationmatchtime", "2025-11-30 15:00:01");
        base.put("stationvalidtime", "2025-11-30 15:00:02");
        base.put("lastgantrytime", "2025-11-30 14:50:00");
        base.put("obulastgantrytime", "2025-11-30 14:50:00");
        base.put("hourbatchno", "2025113015");
        base.put("pathfitflag", "1");
        base.put("matchstatus", "1");
        base.put("dealstatus", "1");
        base.put("passstate", "1");
        base.put("obupassstate", "1");
        base.put("traderesult", "1");
        base.put("obutraderesult", "1");
        base.put("ratefitcount", 1);
        base.put("rateversion", "2025.1");
        base.put("params", "{}");
        base.put("terminalno", "A1B2C3D4E5F6");
        base.put("terminaltransno", "001122AABBCC");
        base.put("enlanetype", "0A");
        base.put("cid", "  cid-123456789012345678901234567890123456  ");
        list.add(base);

        // variant 1: hex uppercase / lowercase, whitespace, negative, overflow, null-ish
        Map<String, Object> v1 = new HashMap<String, Object>(base);
        v1.put("transtime", "2025-11-30T15:00:00");
        v1.put("vehicleplate", "粤B99999_ 9 ");
        v1.put("terminalno", "abcdef123456");
        v1.put("terminaltransno", "ZZZZ");
        v1.put("enlanetype", "  a ");
        v1.put("totalweight", "12345.5");
        v1.put("fee", "-12.5");
        v1.put("payfee", "99999999999999999999");
        v1.put("gantryordernum", " 42 ");
        v1.put("gantrytype", "bad");
        v1.put("cid", "  x ");
        list.add(v1);

        // variant 2: sparse / null
        Map<String, Object> v2 = new HashMap<String, Object>();
        v2.put("vehicleplate", "沪C00000_bad");
        v2.put("fee", 0);
        v2.put("transtime", "1764518399000");
        v2.put("terminalno", "1234567890ABCDEF");
        v2.put("enlanetype", "FF");
        list.add(v2);

        return list;
    }
}
