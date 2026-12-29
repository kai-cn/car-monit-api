#!/usr/bin/env bash
# @description WSL 内运行 Flink Iceberg ArchiveJob 实测（模拟器 produce → Kafka device-raw-data →
#              ArchiveJob → Iceberg hadoop catalog 本地 warehouse `/srv/car-monit/iceberg-warehouse`）。
#              使用 build-flink.sh 部署到 /srv/car-monit/runtime/flink 的 jar/archive classes/archive.cp，
#              日志与证据写入 /srv/car-monit/logs/flink/iceberg-archive-<timestamp>/。
# @author Tencent Hunyuan Hy
# @date 2026-12-29 14:40:00
# @usage bash /srv/car-monit/runtime/flink/run-iceberg-archive.sh
set -uo pipefail

FLINK_RUNTIME_DIR="${FLINK_RUNTIME_DIR:-/srv/car-monit/runtime/flink}"
FLINK_LOG_DIR="${FLINK_LOG_DIR:-/srv/car-monit/logs/flink}"
ROOT_API="${ROOT_API:-/mnt/d/work/IdeaProjects/car-monit-api}"
EV="${OUT_DIR:-$FLINK_LOG_DIR/iceberg-archive-$(date +%Y%m%d-%H%M%S)}"
JAVA_HOME="${JAVA_HOME:-/usr/lib/jvm/java-21}"
JAVA="$JAVA_HOME/bin/java"
SIM_JAR="$FLINK_RUNTIME_DIR/flink-trail-simulator-1.0.0.jar"
ARCH_CLASSES="$FLINK_RUNTIME_DIR/archive-classes"
CP_FILE="$FLINK_RUNTIME_DIR/archive.cp"
FLINK_RUNTIME_JAR="$FLINK_RUNTIME_DIR/flink-trail-tools-1.0.0.jar"
TOPIC="${TOPIC:-device-raw-data}"
WAREHOUSE="${WAREHOUSE:-/srv/car-monit/iceberg-warehouse}"
KAFKA="${KAFKA_BOOTSTRAP:-127.0.0.1:9092}"
REGISTRY_PATH="${REGISTRY_PATH:-$ROOT_API/docs/unified-platform/appendix/D-来源注册表.json}"

for f in "$SIM_JAR" "$FLINK_RUNTIME_JAR" "$CP_FILE" "$REGISTRY_PATH"; do
  [ -e "$f" ] || { echo "缺少运行依赖: $f（先执行 build-flink.sh）" >&2; exit 2; }
done
[ -d "$ARCH_CLASSES" ] || { echo "缺少 archive classes: $ARCH_CLASSES" >&2; exit 2; }
mkdir -p "$EV/logs" "$EV/scripts" "$WAREHOUSE"
cp "$0" "$EV/scripts/" 2>/dev/null || true
export JAVA_HOME PATH="$JAVA_HOME/bin:$PATH"

echo "== 1. 生产原始信封（模拟器 produce，40s） =="
timeout 45 "$JAVA" -Xmx1g -jar "$SIM_JAR" --mode=produce \
  --bootstrap "$KAFKA" --topic "$TOPIC" --rate 300 --duration 40 --seed 20261228 \
  > "$EV/logs/40-produce-raw.log" 2>&1 || true
grep -E "开始按业务节拍|已发送|sent" "$EV/logs/40-produce-raw.log" | tail -3 | tee "$EV/logs/40-produce-tail.log" || true
docker exec kafka4.4 /opt/kafka/bin/kafka-get-offsets.sh --bootstrap-server 127.0.0.1:9092 \
  --topic "$TOPIC" --time -1 2>/dev/null | tee "$EV/logs/40-topic-offsets.log" || true

echo "== 2. 运行 ArchiveJob（Kafka → Iceberg，120s） =="
timeout 120 "$JAVA" -Xmx2g -cp "$ARCH_CLASSES:$FLINK_RUNTIME_JAR:$(cat "$CP_FILE")" com.ruoyi.flink.archive.ArchiveJob \
  --kafka.bootstrap "$KAFKA" --kafka.topic "$TOPIC" --kafka.group "flink-trail-archive-1m" \
  --kafka.offset-reset earliest \
  --catalog.type hadoop --catalog.warehouse "$WAREHOUSE" --catalog.name lake \
  --registry.path "$REGISTRY_PATH" \
  --crypto.payload.mode none --contract.strict-hash false \
  --dq.max-event-age-days 30 --write.max-buffer-rows 5000 \
  --checkpoint.interval-ms 15000 \
  > "$EV/logs/41-archive-job.log" 2>&1 || true
grep -E "checkpoint|Iceberg|bronze|ERROR|Exception" "$EV/logs/41-archive-job.log" | tail -12 | tee "$EV/logs/41-archive-tail.log" || true

echo "== 3. Iceberg warehouse 落盘核验 =="
find "$WAREHOUSE" -maxdepth 4 -type d | tee "$EV/logs/42-iceberg-dirs.log"
find "$WAREHOUSE" -name '*.parquet' | head -5 | tee "$EV/logs/42-iceberg-parquet.log"
echo "parquet_files=$(find "$WAREHOUSE" -name '*.parquet' | wc -l)" | tee -a "$EV/logs/42-iceberg-parquet.log"
ls -la "$WAREHOUSE"/*/metadata/*.json 2>/dev/null | tail -3 | tee "$EV/logs/42-iceberg-metadata.log" || true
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
echo "[run-iceberg-archive] done, evidence=$EV"
