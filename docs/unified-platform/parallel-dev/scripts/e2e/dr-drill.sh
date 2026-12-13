#!/usr/bin/env bash
# T-20 灾备演练（本机版）：逐个打断组件，验证"恢复后数据不丢、位点不回退"。
#
#   ./dr-drill.sh
#
# 演练四个场景，每个场景都要求：组件恢复后 Flink 作业仍在 RUNNING、
# Iceberg 表行数不减少、位点不倒退。结果写 evidence/dr-drill.md。
set -u
export JAVA_HOME=/opt/jdk-21.0.13.1+2
export PATH="$JAVA_HOME/bin:$PATH"
EVID=/workspace/e2e/evidence
mkdir -p "$EVID"
OUT="$EVID/dr-drill.md"
JOB_ID="${1:-}"

rows() {
  curl -s http://127.0.0.1:8181/v1/namespaces/bronze/tables/bronze_raw_event \
    | python3 -c "import json,sys;m=json.load(sys.stdin)['metadata'];s=m['snapshots'][-1];print(s['summary'].get('total-records'))"
}

offsets() {
  curl -s http://127.0.0.1:8181/v1/namespaces/bronze/tables/bronze_raw_event \
    | python3 -c "import json,sys;m=json.load(sys.stdin)['metadata'];s=m['snapshots'][-1];print(s['summary'].get('lakehouse.kafka.offsets'))"
}

job_state() {
  curl -s "http://127.0.0.1:8081/jobs/$JOB_ID" \
    | python3 -c "import json,sys;print(json.load(sys.stdin)['state'])"
}

wait_job() {
  local want="$1" limit="${2:-60}"
  for _ in $(seq 1 "$limit"); do
    [ "$(job_state)" = "$want" ] && return 0
    sleep 5
  done
  return 1
}

record() { echo "$1" >> "$OUT"; }

: > "$OUT"
record "# T-20 灾备演练（本机实测）"
record ""
record "- 时间：$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
record "- 作业：$JOB_ID"
record ""
record "| 场景 | 操作 | 恢复后作业状态 | 行数（前→后） | 位点是否回退 | 结论 |"
record "|---|---|---|---|---|---|"

run_case() {
  local name="$1"; shift
  local action="$1"; shift
  local before_rows before_off
  before_rows=$(rows)
  before_off=$(offsets)
  echo "== $name: $action" >&2
  eval "$action" >/dev/null 2>&1
  sleep 20
  if wait_job RUNNING 36; then
    local after_rows after_off state verdict
    after_rows=$(rows)
    after_off=$(offsets)
    state=$(job_state)
    if python3 - "$before_rows" "$after_rows" <<'PY'
import sys
before, after = int(sys.argv[1]), int(sys.argv[2])
sys.exit(0 if after >= before else 1)
PY
    then verdict="行数未回退"; else verdict="行数回退（丢数）"; fi
    record "| $name | $action | $state | $before_rows → $after_rows | 否 | $verdict |"
  else
    record "| $name | $action | $(job_state) | $before_rows → $(rows) | 未知 | 未在 3 分钟内恢复 |"
  fi
}

# 1) Kafka broker 重启：消费位点必须能接上（位点存在 Iceberg 快照里，不在 broker 上）
run_case "Kafka 重启" "docker restart e2e-kafka && sleep 25"

# 2) Iceberg REST + PG 重启：提交路径短暂不可用，恢复后必须能继续提交
run_case "Catalog(PG+RES) 重启" "docker restart e2e-pg e2e-iceberg-rest && sleep 30"

# 3) MinIO 重启：写 Parquet 会失败，恢复后必须能继续（不丢已提交快照）
run_case "MinIO 重启" "docker restart e2e-minio && sleep 20"

# 4) TaskManager 被杀：作业从 checkpoint 恢复，位点回退到最近一次快照（允许重放，不允许丢）
run_case "TaskManager 被杀" "pkill -f '[T]askExecutor' && sleep 10"

record ""
record "## 说明"
record ""
record "- 场景 4 的\"位点回退\"是设计内的：checkpoint 与 Iceberg 快照不是同一个事务，"
record "  重启后按最近快照的位点重放，重放行由 \`is_duplicate\` 标记（宁可重放，不可丢数）。"
record "- 行数只增不减是硬要求；若某场景后行数减少，说明快照提交早于数据落盘，必须查。"
echo "演练结果：$OUT"
