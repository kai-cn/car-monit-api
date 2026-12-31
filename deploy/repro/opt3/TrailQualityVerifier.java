import com.ruoyi.flink.common.codec.TrailPointBinaryCodec;
import com.ruoyi.flink.common.util.Hashing;

import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.sql.*;
import java.time.Instant;
import java.util.*;

/**
 * opt3 大规模 produce 落库质量抽检器（离线一次性运行）。
 *
 * 用法：
 *   java -cp car-monit-flink/flink-trail-tools/target/flink-trail-tools-1.0.0.jar \
 *        deploy/repro/opt3/TrailQualityVerifier.java <outJsonPath> [sampleRows]
 */
public class TrailQualityVerifier {

    private static String esc(String s) {
        if (s == null) return "null";
        return "\"" + s.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n") + "\"";
    }

    private static String hex(byte[] b) {
        StringBuilder sb = new StringBuilder(b.length * 2);
        for (byte x : b) sb.append(String.format("%02x", x & 0xff));
        return sb.toString();
    }

    public static void main(String[] args) throws Exception {
        String outPath = args.length > 0 ? args[0] : "/tmp/trail_quality.json";
        int sampleRows = args.length > 1 ? Integer.parseInt(args[1]) : 30000;
        String url = "jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=jl_data01";
        Properties p = new Properties();
        p.setProperty("user", "postgres");
        p.setProperty("password", "pg-test-2026");

        StringBuilder sb = new StringBuilder();
        sb.append("{\n");

        try (Connection c = DriverManager.getConnection(url, p)) {
            c.setAutoCommit(true);
            try (Statement st = c.createStatement()) {
                st.setQueryTimeout(600);
                st.execute("SET statement_timeout = '600s'");
                st.execute("SET max_parallel_workers_per_gather = 0");
            }

            // 1. 基础总量与完整性
            Map<String, Object> basic = new LinkedHashMap<>();
            try (Statement st = c.createStatement(); ResultSet rs = st.executeQuery(
                    "SELECT count(*), count(*) FILTER (WHERE entime IS NULL OR extime IS NULL), " +
                    "count(*) FILTER (WHERE extime < entime), min(entime), max(entime), min(extime), max(extime), " +
                    "round(avg(point_count), 2), min(point_count), max(point_count) " +
                    "FROM jl_data01.zdata_trail_fitting")) {
                rs.next();
                basic.put("total_rows_incl_legacy", rs.getLong(1));
                basic.put("rows_minus_682_legacy", rs.getLong(1) - 682);
                basic.put("incomplete_entime_or_extime_null", rs.getLong(2));
                basic.put("extime_before_entime", rs.getLong(3));
                basic.put("min_entime", String.valueOf(rs.getTimestamp(4)));
                basic.put("max_entime", String.valueOf(rs.getTimestamp(5)));
                basic.put("min_extime", String.valueOf(rs.getTimestamp(6)));
                basic.put("max_extime", String.valueOf(rs.getTimestamp(7)));
                basic.put("avg_point_count", rs.getBigDecimal(8));
                basic.put("min_point_count", rs.getInt(9));
                basic.put("max_point_count", rs.getInt(10));
            }
            System.out.println("basic done: " + basic);

            // 2. version_no 分布
            Map<String, Long> verDist = new TreeMap<>();
            try (Statement st = c.createStatement(); ResultSet rs = st.executeQuery(
                    "SELECT version_no, count(*) FROM jl_data01.zdata_trail_fitting GROUP BY 1 ORDER BY 1")) {
                while (rs.next()) verDist.put(String.valueOf(rs.getInt(1)), rs.getLong(2));
            }

            // 3. trail_type 分布
            Map<String, Long> typeDist = new TreeMap<>();
            try (Statement st = c.createStatement(); ResultSet rs = st.executeQuery(
                    "SELECT trail_type, count(*) FROM jl_data01.zdata_trail_fitting GROUP BY 1 ORDER BY 1")) {
                while (rs.next()) typeDist.put(String.valueOf(rs.getObject(1)), rs.getLong(2));
            }

            // 4. patch 与锚点、cid 唯一性
            Map<String, Object> integrity = new LinkedHashMap<>();
            try (Statement st = c.createStatement(); ResultSet rs = st.executeQuery(
                    "SELECT (SELECT count(*) FROM jl_data01.zdata_trail_fitting_patch), " +
                    "(SELECT count(*) FROM jl_data01.zdata_trail_cid_anchor), " +
                    "(SELECT count(*) FROM (SELECT cid FROM jl_data01.zdata_trail_fitting GROUP BY cid HAVING count(*) > 1) d)")) {
                rs.next();
                integrity.put("patch_total_rows", rs.getLong(1));
                integrity.put("anchor_total_rows", rs.getLong(2));
                integrity.put("distinct_cid_with_multiple_rows", rs.getLong(3));
            }
            try (Statement st = c.createStatement(); ResultSet rs = st.executeQuery(
                    "SELECT count(*) FROM jl_data01.zdata_trail_fitting t WHERE t.version_no >= 2 AND NOT EXISTS " +
                    "(SELECT 1 FROM jl_data01.zdata_trail_fitting_patch p WHERE p.cid = t.cid AND p.version_no = t.version_no)")) {
                rs.next();
                integrity.put("version_ge2_without_matching_patch", rs.getLong(1));
            }

            // 5. 分区分布
            Map<String, Long> partDist = new TreeMap<>();
            try (Statement st = c.createStatement(); ResultSet rs = st.executeQuery(
                    "SELECT table_name FROM information_schema.tables WHERE table_schema='jl_data01' " +
                    "AND table_name LIKE 'zdata_trail_fitting_v3_p%' ORDER BY 1")) {
                List<String> names = new ArrayList<>();
                while (rs.next()) names.add(rs.getString(1));
                for (String name : names) {
                    try (Statement st2 = c.createStatement(); ResultSet r2 = st2.executeQuery(
                            "SELECT count(*) FROM jl_data01." + name)) {
                        r2.next();
                        partDist.put(name, r2.getLong(1));
                    }
                }
            }

            // 6. 抽样逐点二进制解码核验（point_count 一致、uuid 点内唯一、时间非降序、超速/坐标检查）
            int sampled = 0, decodeErr = 0, countMismatch = 0, dupUuidInTrail = 0, nonMonotonic = 0;
            long totalPointsDecoded = 0, over200Points = 0, missingSpeedPoints = 0, badCoordPoints = 0;
            Set<String> sampledCids = new HashSet<>();
            String sql = "SELECT cid, plate, point_count, trailpoints_bin, version_no FROM (" +
                    "SELECT cid, plate, point_count, trailpoints_bin, version_no FROM jl_data01.zdata_trail_fitting " +
                    "WHERE big_id > (SELECT max(big_id) - 200000000 FROM jl_data01.zdata_trail_fitting) ORDER BY big_id DESC LIMIT ?" +
                    ") x";
            try (PreparedStatement ps = c.prepareStatement(sql)) {
                ps.setQueryTimeout(300);
                ps.setInt(1, sampleRows);
                try (ResultSet rs = ps.executeQuery()) {
                    while (rs.next()) {
                        sampled++;
                        sampledCids.add(rs.getString(1));
                        byte[] blob = rs.getBytes(4);
                        int pc = rs.getInt(3);
                        try {
                            List<TrailPointBinaryCodec.BinaryPoint> pts = TrailPointBinaryCodec.decodeAny(blob);
                            if (pts.size() != pc) countMismatch++;
                            totalPointsDecoded += pts.size();
                            Set<String> uuids = new HashSet<>();
                            long prevT = Long.MIN_VALUE;
                            for (TrailPointBinaryCodec.BinaryPoint bp : pts) {
                                String u = hex(bp.getUuid16());
                                if (!uuids.add(u)) dupUuidInTrail++;
                                if (bp.getTMs() < prevT) nonMonotonic++;
                                prevT = bp.getTMs();
                                int spd = bp.getSpeed();
                                if (spd < 0) missingSpeedPoints++;
                                else if (spd > 200) over200Points++;
                                int lon = bp.getLonI(), lat = bp.getLatI();
                                if (lon < -180_000_000 || lon > 180_000_000 || lat < -90_000_000 || lat > 90_000_000) {
                                    badCoordPoints++;
                                }
                            }
                        } catch (Exception e) {
                            decodeErr++;
                        }
                    }
                }
            }

            // 7. 锚点表与轨迹 extime_anchor 一致性（抽样内对比 cid_anchor 覆盖）
            int anchorCoveredInSample = 0, anchorSampleChecked = 0;
            if (!sampledCids.isEmpty()) {
                List<String> cids = new ArrayList<>(sampledCids).subList(0, Math.min(sampledCids.size(), 10000));
                try (PreparedStatement ps = c.prepareStatement(
                        "SELECT count(DISTINCT cid) FROM jl_data01.zdata_trail_cid_anchor WHERE cid = ANY(?)")) {
                    UUID[] arr = new UUID[cids.size()];
                    for (int i = 0; i < cids.size(); i++) arr[i] = UUID.fromString(cids.get(i));
                    ps.setArray(1, ps.getConnection().createArrayOf("uuid", arr));
                    try (ResultSet rs = ps.executeQuery()) {
                        rs.next();
                        anchorCoveredInSample = rs.getInt(1);
                        anchorSampleChecked = cids.size();
                    }
                }
            }

            // 8. 8 张主 ODS 表精确行数
            Map<String, Long> odsCounts = new LinkedHashMap<>();
            String[] odsTables = {
                    "ods_rt_szdn_snapshot_flow_addcode", "ods_rt_szdn_snapshot_flow_provcapture_addcode",
                    "ods_rt_szdn_snapshot_flow_stationcapture_addcode", "ods_lwzxsfsj_fee_records_01",
                    "ods_lwzxsfsj_fee_station_enter_01", "ods_lwzxsfsj_fee_station_exit_01",
                    "ods_szdn_province_border_vehicle_weight_newstructure", "ods_cxzt_fwqclls"
            };
            for (String t : odsTables) {
                try (Statement st = c.createStatement(); ResultSet rs = st.executeQuery("SELECT count(*) FROM jl_data01." + t)) {
                    rs.next();
                    odsCounts.put(t, rs.getLong(1));
                }
            }

            sb.append("  \"basic\": {\n");
            int i = 0;
            for (Map.Entry<String, Object> e : basic.entrySet()) {
                sb.append("    ").append(esc(e.getKey())).append(": ")
                  .append(e.getValue() instanceof Number ? e.getValue() : esc(String.valueOf(e.getValue())))
                  .append(++i < basic.size() ? ",\n" : "\n");
            }
            sb.append("  },\n  \"version_distribution\": {");
            i = 0;
            for (Map.Entry<String, Long> e : verDist.entrySet()) {
                sb.append(esc(e.getKey())).append(":").append(e.getValue()).append(++i < verDist.size() ? "," : "");
            }
            sb.append("},\n  \"trail_type_distribution\": {");
            i = 0;
            for (Map.Entry<String, Long> e : typeDist.entrySet()) {
                sb.append(esc(e.getKey())).append(":").append(e.getValue()).append(++i < typeDist.size() ? "," : "");
            }
            sb.append("},\n  \"integrity\": {\n");
            i = 0;
            for (Map.Entry<String, Object> e : integrity.entrySet()) {
                sb.append("    ").append(esc(e.getKey())).append(": ").append(e.getValue())
                  .append(++i < integrity.size() ? ",\n" : "\n");
            }
            sb.append("  },\n  \"partition_rows\": {");
            i = 0;
            for (Map.Entry<String, Long> e : partDist.entrySet()) {
                sb.append(esc(e.getKey())).append(":").append(e.getValue()).append(++i < partDist.size() ? ",\n    " : "");
            }
            sb.append("},\n  \"binary_sample\": {\n")
              .append("    \"sampled_rows\": ").append(sampled).append(",\n")
              .append("    \"decode_errors\": ").append(decodeErr).append(",\n")
              .append("    \"point_count_mismatches\": ").append(countMismatch).append(",\n")
              .append("    \"duplicate_point_uuid_within_trail\": ").append(dupUuidInTrail).append(",\n")
              .append("    \"non_monotonic_point_time\": ").append(nonMonotonic).append(",\n")
              .append("    \"total_points_decoded\": ").append(totalPointsDecoded).append(",\n")
              .append("    \"over200_speed_points\": ").append(over200Points).append(",\n")
              .append("    \"missing_speed_points\": ").append(missingSpeedPoints).append(",\n")
              .append("    \"bad_coordinate_points\": ").append(badCoordPoints).append(",\n")
              .append("    \"anchor_covered_in_sample\": ").append(anchorCoveredInSample).append(",\n")
              .append("    \"anchor_sample_checked\": ").append(anchorSampleChecked).append("\n  },\n")
              .append("  \"ods_exact_counts\": {");
            i = 0;
            for (Map.Entry<String, Long> e : odsCounts.entrySet()) {
                sb.append(esc(e.getKey())).append(":").append(e.getValue()).append(++i < odsCounts.size() ? ",\n  " : "");
            }
            sb.append("\n  }\n}\n");
        }

        java.nio.file.Files.writeString(java.nio.file.Path.of(outPath), sb.toString(), StandardCharsets.UTF_8);
        System.out.println("Wrote " + outPath);
        System.out.println(sb);
    }
}
