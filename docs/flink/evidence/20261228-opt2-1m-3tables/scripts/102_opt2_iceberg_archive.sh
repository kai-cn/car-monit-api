#!/usr/bin/env bash
# ============================================================================
# Iceberg Bronze 归档实测：模拟器 produce 原始信封 → Kafka device-raw-data
#                        → Flink ArchiveJob → Iceberg(hadoop catalog, 本地 warehouse)
#
# 说明：ArchiveJob 归档的是「设备原始信封」（traffic/device-raw-data），
#       与 PG 三表 CDC→ES 链路并列，用于验证 Bronze 冷备落盘可运行。
# 证据：docs/flink/evidence/20261228-opt2-1m-3tables
# ============================================================================
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLINK_ROOT="$REPO_ROOT/car-monit-flink"
EV="${OUT_DIR:-$REPO_ROOT/docs/flink/evidence/20261228-opt2-1m-3tables}"
JAVA_HOME="${JAVA_HOME:-/usr/lib/jvm/java-21}"
JAVA="$JAVA_HOME/bin/java"
SIM_JAR="$FLINK_ROOT/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
ARCH_CLASSES="$FLINK_ROOT/flink-trail-archive/target/classes"
CP_FILE="${ARCH_CP:-/tmp/archive.cp}"
# Flink 运行时时 provided 依赖，dependency:build-classpath 不会带出来；
# tools 的 fat jar 里已 shade 了完整的 Flink/Iceberg/Hadoop 运行时，放在 classes 之后兜底。
FLINK_RUNTIME_JAR="$FLINK_ROOT/flink-trail-tools/target/flink-trail-tools-1.0.0.jar"
TOPIC="${TOPIC:-device-raw-data}"
WAREHOUSE="${WAREHOUSE:-/srv/car-monit/iceberg-warehouse}"
KAFKA="${KAFKA_BOOTSTRAP:-127.0.0.1:9092}"
mkdir -p "$EV/logs" "$EV/scripts" "$WAREHOUSE"
cp "$REPO_ROOT"/deploy/repro/102_opt2_iceberg_archive.sh "$EV/scripts/" 2>/dev/null || true
export JAVA_HOME PATH="$JAVA_HOME/bin:$PATH"

echo "== 1. 生产原始信封（模拟器 produce，40s） =="
timeout 45 "$JAVA" -Xmx1g -jar "$SIM_JAR" --mode=produce \
  --bootstrap "$KAFKA" --topic "$TOPIC" --rate 300 --duration 40 --seed 20261228 \
  > "$EV/logs/40-produce-raw.log" 2>&1 || true
grep -E "开始按业务节拍|已发送|sent" "$EV/logs/40-produce-raw.log" | tail -3 | tee "$EV/logs/40-produce-tail.log"
docker exec kafka4.4 /opt/kafka/bin/kafka-get-offsets.sh --bootstrap-server 127.0.0.1:9092 \
  --topic "$TOPIC" --time -1 2>/dev/null | tee "$EV/logs/40-topic-offsets.log"

echo "== 2. 运行 ArchiveJob（Kafka → Iceberg，120s） =="
timeout 120 "$JAVA" -Xmx2g -cp "$ARCH_CLASSES:$FLINK_RUNTIME_JAR:$(cat "$CP_FILE")" com.ruoyi.flink.archive.ArchiveJob \
  --kafka.bootstrap "$KAFKA" --kafka.topic "$TOPIC" --kafka.group "flink-trail-archive-1m" \
  --kafka.offset-reset earliest \
  --catalog.type hadoop --catalog.warehouse "$WAREHOUSE" --catalog.name lake \
  --registry.path "docs/unified-platform/appendix/D-来源注册表.json" \
  --crypto.payload.mode none --contract.strict-hash false \
  --dq.max-event-age-days 30 --write.max-buffer-rows 5000 \
  --checkpoint.interval-ms 15000 \
  > "$EV/logs/41-archive-job.log" 2>&1 || true
grep -E "checkpoint|Iceberg|bronze|ERROR|Exception" "$EV/logs/41-archive-job.log" | tail -12 | tee "$EV/logs/41-archive-tail.log"

echo "== 3. Iceberg warehouse 落盘核验 =="
find "$WAREHOUSE" -maxdepth 4 -type d | tee "$EV/logs/42-iceberg-dirs.log"
find "$WAREHOUSE" -name '*.parquet' | head -5 | tee "$EV/logs/42-iceberg-parquet.log"
echo "parquet_files=$(find "$WAREHOUSE" -name '*.parquet' | wc -l)" | tee -a "$EV/logs/42-iceberg-parquet.log"
ls -la "$WAREHOUSE"/*/metadata/*.json 2>/dev/null | tail -3 | tee "$EV/logs/42-iceberg-metadata.log"
META=$(find "$WAREHOUSE" -path '*metadata*' -name '*.metadata.json' | head -1)
if [ -n "$META" ]; then
  python3 - "$META" <<'PY' | tee "$EV/logs/42-iceberg-summary.log"
import json,sys
m=json.load(open(sys.argv[1]))
print("table_uuid=",m.get("table-uuid"))
print("location=",m.get("location"))
print("current_snapshot=",m.get("current-snapshot-id"))
for s in (m.get("snapshots") or [])[-3:]:
    print("snapshot=",s.get("snapshot-id"),"op=",s.get("summary",{}).get("operation"),
          "added_records=",s.get("summary",{}).get("added-records"),
          "total_records=",s.get("summary",{}).get("total-records"),
          "added_files=",s.get("summary",{}).get("added-data-files"))
PY
fi
echo "[102_opt2_iceberg_archive] done"
