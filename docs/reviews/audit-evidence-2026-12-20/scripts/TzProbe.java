import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.Statement;
import java.time.Instant;
import java.time.ZoneId;
import java.util.TimeZone;

/**
 * 复现 Flink sink 的时区问题：
 * 同一个 Instant（2026-12-19T17:00:00Z = 北京时间 2026-12-20 01:00），
 * 用 Timestamp.from(instant) 写 timestamp without time zone 时，
 * pgjdbc 按 JVM 默认时区渲染 → JVM=UTC 与 JVM=Asia/Shanghai 得到不同墙钟值。
 */
public class TzProbe {
    public static void main(String[] args) throws Exception {
        Instant instant = Instant.parse("2026-12-19T17:00:00Z");
        try (Connection c = DriverManager.getConnection(
                "jdbc:postgresql://127.0.0.1:5432/lh_test", "lh_test", "lhtest123");
             Statement s = c.createStatement()) {
            s.execute("DROP TABLE IF EXISTS repro.tz_probe");
            s.execute("CREATE TABLE repro.tz_probe(ts timestamp(6))");
            try (PreparedStatement ps = c.prepareStatement("INSERT INTO repro.tz_probe VALUES (?)")) {
                ps.setTimestamp(1, java.sql.Timestamp.from(instant));
                ps.executeUpdate();
            }
            try (ResultSet rs = s.executeQuery("SELECT ts::text FROM repro.tz_probe")) {
                rs.next();
                System.out.println("JVM tz=" + TimeZone.getDefault().getID()
                        + " | ZoneId=" + ZoneId.systemDefault()
                        + " | instant=" + instant
                        + " | stored=" + rs.getString(1));
            }
        }
    }
}
