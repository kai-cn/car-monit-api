#!/usr/bin/env bash
# ============================================================================
# 106_trail_backfill_bench.sh
#
# 度量 trail（jl_data01.zdata_trail_fitting）回填的取数成本，解释「为什么慢 / 现在有多快」：
#   旧路径：Opt2ProjectionSource 在 SQL 里调 jl_data01.opt2_trailpoints_json() 解出首末点时间
#           （plpgsql 逐点解码 + 每点查位置字典），且首/末点两列各调一次函数；
#           实测单日 11,303 行要 52.8s（≈4.7ms/行），折算 100 万行约 78 分钟；
#   新路径：SQL 只取 trailpoints_bin（21ms/11,303 行），首末点时间由 Java
#           TrailPointBinaryCodec.decodeAny() 解（11,303 行/142,332 点 仅 13ms），
#           100 万行整表回填实测 74s（logs/14-es-backfill-trail-elapsed.txt）。
#
# 本脚本只用 PG + 本地 CPU，不写 ES，可独立复现。
# 证据：docs/flink/evidence/20261228-opt2-1m-3tables/logs/22-trail-bench.txt
# ============================================================================
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
EV="${OUT_DIR:-$REPO_ROOT/docs/flink/evidence/20261228-opt2-1m-3tables}"
JAVA_HOME="${JAVA_HOME:-/usr/lib/jvm/java-21}"
COMMON_CLASSES="$REPO_ROOT/car-monit-flink/flink-trail-common/target/classes"
mkdir -p "$EV/logs" "$EV/scripts" /tmp/trailbench
cp "$REPO_ROOT/deploy/repro/106_trail_backfill_bench.sh" "$EV/scripts/" 2>/dev/null || true
OUT="$EV/logs/22-trail-bench.txt"
: > "$OUT"
exec >> "$OUT" 2>&1

DAY_START="${DAY_START:-2026-12-10}"
DAY_END="${DAY_END:-2026-12-11}"
export PGPASSWORD="${PG_PASS:-pg-test-2026}"
PSQL=(psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -X -Atc)

echo "== trail 回填取数成本对比（单日 $DAY_START ~ $DAY_END）"
echo "-- 行数"
"${PSQL[@]}" "select count(*) from jl_data01.zdata_trail_fitting where extime >= '$DAY_START' and extime < '$DAY_END'"

echo
echo "-- 旧路径：SQL 内解轨迹（改动前 Opt2ProjectionSource 的原样列表达式，函数每行要被调两次）"
"${PSQL[@]}" "explain (analyze, timing off, summary on)
select t.cid,
       (((jl_data01.opt2_trailpoints_json(t.trailpoints_bin, t.plate))::jsonb) -> 0) ->> 'captureTime' as first_capture_time,
       (((jl_data01.opt2_trailpoints_json(t.trailpoints_bin, t.plate))::jsonb) -> (COALESCE(t.point_count,0) - 1)) ->> 'captureTime' as last_capture_time
from jl_data01.zdata_trail_fitting t
where t.extime >= '$DAY_START' and t.extime < '$DAY_END'" | grep -E 'Execution Time|Planning Time'

echo
echo "-- 新路径：SQL 只取 bin（首末点时间在 Java 解）"
"${PSQL[@]}" "explain (analyze, timing off, summary on)
select t.cid, t.trailpoints_bin
from jl_data01.zdata_trail_fitting t
where t.extime >= '$DAY_START' and t.extime < '$DAY_END'" | grep -E 'Execution Time|Planning Time'

echo
echo "-- Java 解码基准（TrailPointBinaryCodec.decodeAny）"
"${PSQL[@]}" "select encode(trailpoints_bin,'hex') from jl_data01.zdata_trail_fitting where extime >= '$DAY_START' and extime < '$DAY_END' and trailpoints_bin is not null" > /tmp/trailbench/bins.hex
wc -l /tmp/trailbench/bins.hex
cat > /tmp/trailbench/DecodeBench.java <<'EOF'
import com.ruoyi.flink.common.codec.TrailPointBinaryCodec;
import java.io.BufferedReader;
import java.io.FileReader;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;

public class DecodeBench {
    public static void main(String[] a) throws Exception {
        List<byte[]> bins = new ArrayList<byte[]>();
        try (BufferedReader r = new BufferedReader(new FileReader(a[0]))) {
            String line;
            while ((line = r.readLine()) != null) {
                line = line.trim();
                if (!line.isEmpty()) {
                    bins.add(hexToBytes(line));
                }
            }
        }
        // 预热
        for (int i = 0; i < Math.min(500, bins.size()); i++) {
            TrailPointBinaryCodec.decodeAny(bins.get(i));
        }
        long t0 = System.nanoTime();
        long points = 0;
        long first = 0, last = 0;
        for (byte[] b : bins) {
            List<TrailPointBinaryCodec.BinaryPoint> ps = TrailPointBinaryCodec.decodeAny(b);
            points += ps.size();
            if (!ps.isEmpty()) {
                first = ps.get(0).getTMs();
                last = ps.get(ps.size() - 1).getTMs();
            }
        }
        long ms = (System.nanoTime() - t0) / 1_000_000L;
        System.out.println("rows=" + bins.size() + " points=" + points + " decode_ms=" + ms
                + " first=" + Instant.ofEpochMilli(first) + " last=" + Instant.ofEpochMilli(last));
    }

    private static byte[] hexToBytes(String s) {
        byte[] out = new byte[s.length() / 2];
        for (int i = 0; i < out.length; i++) {
            out[i] = (byte) Integer.parseInt(s.substring(i * 2, i * 2 + 2), 16);
        }
        return out;
    }
}
EOF
if [ -d "$COMMON_CLASSES" ]; then
  "$JAVA_HOME/bin/javac" -cp "$COMMON_CLASSES" -d /tmp/trailbench /tmp/trailbench/DecodeBench.java \
    && "$JAVA_HOME/bin/java" -cp "/tmp/trailbench:$COMMON_CLASSES" DecodeBench /tmp/trailbench/bins.hex
else
  echo "缺少 $COMMON_CLASSES，先 mvn -pl flink-trail-common compile"
fi

echo
echo "-- 结论：旧路径把「每行解全部轨迹点」放进 SQL（plpgsql 逐点 + 字典查询，且首末两列各调一次），
--       单日 11,303 行 52.8s；新路径只搬二进制 + Java 解一遍（21ms + 13ms），
--       整表 100 万行回填由「预计 ~78 分钟」降到实测 74 秒
--       （见 logs/14-es-backfill-trail-elapsed.txt）。"
