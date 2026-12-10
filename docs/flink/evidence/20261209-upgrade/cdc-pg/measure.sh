#!/usr/bin/env bash
# CDC 全链路吞吐测量：快照阶段 + binlog 增量阶段
# 用法: ./measure.sh <label>
set -uo pipefail
cd "$(dirname "$0")"
LABEL=${1:-run}
SQL_FILE=${SQL_FILE:-bridge.sql}
INC_TOTAL=${INC_TOTAL:-20000}   # 增量总行数
INC_CHUNK=${INC_CHUNK:-20000}   # 每事务行数
OUT="out-${LABEL}"
mkdir -p "$OUT"

cancel_all() {
  for jid in $(curl -s localhost:8081/jobs/overview | python3 -c \
      "import json,sys; d=json.load(sys.stdin); print(' '.join(j['jid'] for j in d['jobs'] if j['state'] in ('RUNNING','RESTARTING')))"); do
    curl -s -X PATCH "localhost:8081/jobs/$jid?mode=cancel" >/dev/null
  done
  for i in $(seq 1 30); do
    avail=$(curl -s localhost:8081/overview | grep -oE '"slots-available":[0-9]+' | cut -d: -f2)
    [ "${avail:-0}" -ge 2 ] && break
    sleep 1
  done
}

pg_count() {
  docker exec car-monit-pg19 psql -U gaussdb -d routechk2 -tAc "select count(*) from cdcbench.t_trail" 2>/dev/null | tr -d ' '
}

echo "[$(date +%T)] 复位：取消作业 + 清空 PG 镜像表"
cancel_all
docker exec car-monit-pg19 psql -U gaussdb -d routechk2 -qc "truncate cdcbench.t_trail" >/dev/null
# MySQL 回到恰好 20 万（上一轮的增量行要删掉，否则主键冲突）
docker exec cmt-mysql mysql --default-character-set=utf8mb4 -uroot -proot cdcbench -e \
  "DELETE FROM t_trail WHERE id > 200000" 2>/dev/null
MC=$(docker exec cmt-mysql mysql -uroot -proot cdcbench -N -e "select count(*) from t_trail" 2>/dev/null)
echo "[$(date +%T)] MySQL 复位到 $MC 行"

echo "[$(date +%T)] 提交作业"
docker rm -f cdc-bridge >/dev/null 2>&1
docker run -d --name cdc-bridge --network cmt-bench -v "$PWD":/cdc flink:2.2.1-java21 \
  bash -lc "/opt/flink/bin/sql-client.sh gateway -e cmt-sqlgw:8083 -Drest.address=cmt-flink-jm -Drest.port=8081 -f /cdc/$SQL_FILE" >/dev/null

# 等作业 RUNNING，取 REST 的 start-time 作为 t0（不含客户端提交与调度前的空转）
JID=""
for i in $(seq 1 90); do
  JID=$(curl -s localhost:8081/jobs/overview | python3 -c \
    "import json,sys; d=json.load(sys.stdin); print(next((j['jid'] for j in d['jobs'] if j['state']=='RUNNING' and j['name']=='cdc-pg-bridge'), ''))" 2>/dev/null)
  [ -n "$JID" ] && break
  sleep 1
done
[ -z "$JID" ] && { echo "作业未启动"; docker logs cdc-bridge | tail -20; exit 1; }
T0=$(curl -s "localhost:8081/jobs/$JID" | python3 -c "import json,sys; print(json.load(sys.stdin)['start-time']//1000)")
echo "[$(date +%T)] 作业 $JID RUNNING，t0=$T0"

# ---- 阶段一：快照 ----
echo "[$(date +%T)] 快照阶段开始（目标 200000 行）"
: > "$OUT/snapshot.csv"
SNAP_END=""
while true; do
  NOW=$(date +%s)
  C=$(pg_count)
  echo "$((NOW-T0)),${C:-0}" >> "$OUT/snapshot.csv"
  if [ "${C:-0}" -ge 200000 ]; then SNAP_END=$NOW; break; fi
  [ $((NOW-T0)) -ge 900 ] && { echo "快照超时"; break; }
  sleep 1
done
SNAP_S=$(( ${SNAP_END:-$(date +%s)} - T0 ))
echo "[$(date +%T)] 快照完成: ${SNAP_S}s, $((200000 / (SNAP_S>0?SNAP_S:1))) 行/s"

# ---- 阶段二：binlog 增量（可切成多个事务，避免「单事务 2 万行」把测量变成事务边界测量）----
echo "[$(date +%T)] 灌入 ${INC_TOTAL} 行增量（每事务 ${INC_CHUNK} 行）"
INC_T0=$(date +%s)
FROM=200001
while [ $((FROM - 200000)) -lt "$INC_TOTAL" ]; do
  TO=$((FROM + INC_CHUNK - 1))
  [ $((TO - 200000)) -gt "$INC_TOTAL" ] && TO=$((200000 + INC_TOTAL))
  docker exec cmt-mysql mysql --default-character-set=utf8mb4 -uroot -proot cdcbench -e "
SET SESSION cte_max_recursion_depth = 1000000;
INSERT INTO t_trail (id, plate_no, trail_type, lng, lat, collect_time, payload)
WITH RECURSIVE seq AS (SELECT ${FROM} AS n UNION ALL SELECT n+1 FROM seq WHERE n < ${TO})
SELECT n, CONCAT('京B', LPAD(n % 100000, 6, '0')), n % 4,
       117.0 + n/100000, 40.0 + n/100000, TIMESTAMP('2026-12-02 08:00:00') + INTERVAL n SECOND,
       CONCAT('inc-', n)
FROM seq;" 2>&1 | grep -v Warning
  FROM=$((TO + 1))
done
INC_WRITE_S=$(( $(date +%s) - INC_T0 ))
TARGET=$((200000 + INC_TOTAL))
echo "[$(date +%T)] 增量写入 MySQL 用时 ${INC_WRITE_S}s，开始计时追增（目标 ${TARGET}）"

: > "$OUT/incremental.csv"
INC_END=""
while true; do
  NOW=$(date +%s)
  C=$(pg_count)
  echo "$((NOW-INC_T0)),${C:-0}" >> "$OUT/incremental.csv"
  if [ "${C:-0}" -ge "$TARGET" ]; then INC_END=$NOW; break; fi
  [ $((NOW-INC_T0)) -ge 900 ] && { echo "追增超时"; break; }
  sleep 1
done
INC_S=$(( ${INC_END:-$(date +%s)} - INC_T0 - INC_WRITE_S ))
echo "[$(date +%T)] 追增完成: 端到端 ${INC_S}s（已扣除 MySQL 写入 ${INC_WRITE_S}s）, $((INC_TOTAL / (INC_S>0?INC_S:1))) 行/s"

# ---- 一致性：两库都可移植的表达式（字节长度用 octet_length 对齐）----
{
  echo "=== MySQL（左） vs PG19（右）: count|min|max|sum(id)|sum(lng*1e6)|sum(lat*1e6)|sum(bytes of plate)|sum(chars of payload)|sum(bytes of payload) ==="
  echo -n "MySQL: "
  docker exec cmt-mysql mysql --default-character-set=utf8mb4 -uroot -proot cdcbench -N -e \
    "select concat_ws('|', count(*), min(id), max(id), sum(id), sum(round(lng*1000000)), sum(round(lat*1000000)), \
            sum(length(plate_no)), sum(char_length(payload)), sum(length(payload))) from t_trail" 2>/dev/null
  echo -n "PG19 : "
  docker exec car-monit-pg19 psql -U gaussdb -d routechk2 -tAc \
    "select concat_ws('|', count(*), min(id), max(id), sum(id), sum(round(lng*1000000)), sum(round(lat*1000000)), \
            sum(octet_length(plate_no)), sum(char_length(payload)), sum(octet_length(payload))) from cdcbench.t_trail"
  echo -n "中文抽样 PG: "
  docker exec car-monit-pg19 psql -U gaussdb -d routechk2 -tAc \
    "select string_agg(id || '=' || plate_no || '/' || payload, ' ') from (select id, plate_no, payload from cdcbench.t_trail order by id limit 2) t"
} > "$OUT/consistency.txt"
cat "$OUT/consistency.txt"
echo "$JID" > "$OUT/job-id.txt"
echo "[$(date +%T)] 完成，产物在 $OUT"
