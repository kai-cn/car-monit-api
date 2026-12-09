#!/usr/bin/env bash
# ============================================================================
# openGauss 全链路测试编排（Kafka → Flink → openGauss → 对抗断言）
#
# 与 scripts/link-test.sh 的区别：
#   1) 目标库是 openGauss 容器 cmt-og（不是 compose 里的 postgres）；
#   2) 走 docker exec 提交作业（宿主无 Flink 客户端），容器内用 cmt-og:5432 访问；
#   3) 默认 schema=jl_oltp（行存 + 唯一索引）。**不要指向 jl_data01**：
#      那是 2 亿行列存表，openGauss 列存不能建唯一索引，Sink 会退化到
#      DELETE+INSERT 全表扫描（BUG-28，单条 DELETE 15 分钟不返回）。
#
# 用法：
#   ./scripts/opengauss/link-test-og.sh                    # 默认 jl_oltp，跑全部非毒丸用例
#   SCHEMA=jl_oltp ./scripts/opengauss/link-test-og.sh --case noentry
#   ./scripts/opengauss/link-test-og.sh --poison           # 单独跑毒丸（会重启作业）
# ============================================================================
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
SCHEMA=${SCHEMA:-jl_oltp}
PGHOST=${PGHOST:-127.0.0.1}
PGPORT=${PGPORT:-5432}
PGUSER=${PGUSER:-gaussdb}
PGPASSWORD=${PGPASSWORD:-Gauss@2026og}
PGDATABASE=${PGDATABASE:-ruoyi}
JM=${JM:-cmt-flink-jm}
JAR=/opt/flink/usrlib/flink-trail-job-1.0.0.jar
CASE=all
MODE=send-assert
EVID="$ROOT/docs/flink/evidence/$(date +%Y%m%d-%H%M)-og-link"
mkdir -p "$EVID"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --case) CASE="$2"; shift 2 ;;
    --poison) CASE=poison; shift ;;
    --send-only) MODE=send; shift ;;
    --evidence) EVID="$2"; mkdir -p "$EVID"; shift 2 ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
done

say() { echo "[$(date +%H:%M:%S)] $*" | tee -a "$EVID/link.log"; }
psql_q() { PGPASSWORD="$PGPASSWORD" psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" -tAc "$1" 2>&1; }

say "== 0. 环境检查 =="
curl -sf localhost:8081/overview >/dev/null || { say "Flink 未启动"; exit 1; }
[[ "$(psql_q "select 1")" == "1" ]] || { say "openGauss 连不上"; exit 1; }
say "openGauss: $(psql_q "select version()" | head -c 80)"
say "schema=$SCHEMA 行数: $(psql_q "select count(*) from $SCHEMA.ods_rt_szdn_snapshot_flow_addcode")"

say "== 1. 建 Kafka topic =="
docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:29092 \
  --create --if-not-exists --topic device-raw-data --partitions 4 --replication-factor 1 2>&1 | tail -1 | tee -a "$EVID/link.log"
for t in trail-invalid-dlq trail-late-events; do
  docker exec cmt-kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:29092 \
    --create --if-not-exists --topic "$t" --partitions 1 --replication-factor 1 >/dev/null 2>&1
done

say "== 2. 取消旧作业 =="
for j in $(curl -s localhost:8081/jobs/overview | python3 -c "import json,sys;[print(x['jid']) for x in json.load(sys.stdin)['jobs'] if x['state'] in ('RUNNING','RESTARTING')]"); do
  docker exec "$JM" /opt/flink/bin/flink cancel "$j" 2>&1 | tail -1
done

say "== 3. 提交作业（schema=$SCHEMA） =="
SUBMIT=$(docker exec "$JM" /opt/flink/bin/flink run -d \
  -c com.ruoyi.flink.job.TrailPipelineJob "$JAR" \
  --kafka.bootstrap.servers=kafka:29092 \
  --kafka.topic.raw=device-raw-data \
  --kafka.group.id="og-link-$(date +%s)" \
  --kafka.startup.mode=latest \
  --jdbc.url="jdbc:postgresql://cmt-og:5432/$PGDATABASE?currentSchema=$SCHEMA" \
  --jdbc.username="$PGUSER" --jdbc.password="$PGPASSWORD" \
  --jdbc.schema="$SCHEMA" \
  --job.parallelism=2 \
  --job.checkpoint.dir=file:///opt/flink/checkpoints \
  --sink.raw.enabled=true \
  --redis.enabled=false 2>&1)
echo "$SUBMIT" | tee -a "$EVID/link.log"
JOB_ID=$(echo "$SUBMIT" | grep -oE '[0-9a-f]{32}' | head -1)
[[ -n "$JOB_ID" ]] || { say "作业提交失败"; exit 1; }

say "== 4. 等 RUNNING =="
for i in $(seq 1 40); do
  st=$(curl -s "localhost:8081/jobs/$JOB_ID" | python3 -c "import json,sys;print(json.load(sys.stdin)['state'])" 2>/dev/null)
  [[ "$st" == "RUNNING" ]] && break
  [[ "$st" == "FAILED" ]] && { curl -s "localhost:8081/jobs/$JOB_ID/exceptions" | head -c 3000 | tee -a "$EVID/link.log"; exit 1; }
  sleep 2
done
say "作业 $JOB_ID 状态: ${st:-UNKNOWN}"

say "== 5. 跑对抗用例（case=$CASE） =="
cd "$ROOT/scripts/adversarial"
PGHOST="$PGHOST" PGPORT="$PGPORT" PGUSER="$PGUSER" PGPASSWORD="$PGPASSWORD" PGDATABASE="$PGDATABASE" \
  PGSCHEMA="$SCHEMA" timeout 420 python3 producer.py "$MODE" --case "$CASE" --wait 180 2>&1 \
  | tee "$EVID/adv-$CASE.log" | grep -v Deprecation | tail -30
RC=${PIPESTATUS[0]}

say "== 6. 作业存活检查 =="
st2=$(curl -s "localhost:8081/jobs/$JOB_ID" | python3 -c "import json,sys;print(json.load(sys.stdin)['state'])" 2>/dev/null)
say "作业最终状态: ${st2:-UNKNOWN}"
say "证据目录: $EVID"
echo "JOB_ID=$JOB_ID" > "$EVID/job-id.txt"
exit $RC
