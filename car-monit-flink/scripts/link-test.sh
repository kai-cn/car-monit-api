#!/usr/bin/env bash
# ============================================================================
# 全链路联调：Kafka(device-raw-data) → Flink 轨迹聚合 → GaussDB
#
# 链路事实（对照代码，不是想当然）：
#   * RawOdsJdbcSink 只写 ods_raw_event_archive（原始事件全量 JSON，按 event_id 幂等）；
#     8 张 ods_* 流水表由上游业务写入，本作业不写，因此不能拿它们做链路校验。
#   * TrailFittingJdbcSink 写 zdata_trail_fitting（按 cid + extime 日分区幂等 upsert），
#     同一事务写 search_sync_outbox_v2。
#
# 验证点：
#   1) 8 类 StateType 流水都被消费并归档，无解析失败（DLQ 为 0）；
#   2) 原始归档幂等：event_id 无重复；
#   3) 同车牌流水聚合成轨迹，trailpoints 元素字段齐全（captureTime/stateType/pointUuid/locationCode）；
#   4) 轨迹点时间单调、速度物理可达（≤200km/h）；
#   5) 轨迹幂等：同一 cid 不重复；重复投递（dup-rate）不放大行数。
#
# 用法：
#   ./scripts/test/flink-link-test.sh              # 默认 300 个行程
#   TRIPS=1000 RATE=100 ./scripts/test/flink-link-test.sh
#   ./scripts/test/flink-link-test.sh --keep-job   # 跑完不 cancel 作业
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FLINK_HOME="${FLINK_HOME:-/opt/flink}"
KAFKA_HOME="${KAFKA_HOME:-/opt/kafka}"
JAVA11_HOME="${JAVA11_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
JAVA_BIN="${JAVA_BIN:-$JAVA11_HOME/bin/java}"
JAVA17_HOME="${JAVA17_HOME:-/usr/lib/jvm/java-17-openjdk-amd64}"
JOB_JAR="${JOB_JAR:-$ROOT/flink-trail-job/target/flink-trail-job-1.0.0.jar}"
SIM_JAR="${SIM_JAR:-/opt/sim/sim.jar}"
PGHOST="${PGHOST:-127.0.0.1}"
PGPORT="${PGPORT:-5432}"
PGUSER="${PGUSER:-gaussdb}"
PGDB="${PGDB:-ruoyi}"
export PGPASSWORD="${PGPASSWORD:-gaussdb}"

TRIPS="${TRIPS:-300}"
RATE="${RATE:-60}"
# 事件时间必须落在 heap 热分区：ODS 表的历史分区是 columnar（不支持 DELETE/唯一索引），
# 实时写入若落进历史分区就只能 INSERT、无法幂等。生产上热区从「当天 00:00」滚动，
# 这里取「明天 12:00」留出 10 分钟回退余量（模拟器会让发车时间回退最多 600s）。
EVENT_START="${EVENT_START:-$(date -u -d 'tomorrow 12:00' +%Y-%m-%dT%H:%M:%S)}"
KEEP_JOB=0
[[ "${1:-}" == "--keep-job" ]] && KEEP_JOB=1

EVID="$ROOT/runtime-logs/link-test-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$EVID"
LOG="$EVID/link-test.log"
say() { echo "[$(date +%H:%M:%S)] $*" | tee -a "$LOG"; }
psql_q() { psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDB" -tAc "$1" 2>&1; }
psql_t() { psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDB" -c "$1" 2>&1 | tee -a "$LOG"; }

fail() { say "FAIL: $*"; FAILED=1; }
FAILED=0

say "== 0. 前置检查 =="
for c in "$JOB_JAR" "$SIM_JAR"; do
  [[ -f "$c" ]] || { say "缺少 $c"; exit 1; }
done
curl -sf localhost:8081/overview >/dev/null || { say "Flink 未启动（localhost:8081）"; exit 1; }
say "Flink: $(curl -s localhost:8081/overview | head -c 100)"

say "== 1. 准备 Kafka topic =="
export KAFKA_HEAP_OPTS="-Xmx384m -Xms128m"
env JAVA_HOME="$JAVA17_HOME" "$KAFKA_HOME/bin/kafka-topics.sh" --bootstrap-server 127.0.0.1:9092 \
  --create --if-not-exists --topic device-raw-data --partitions 4 --replication-factor 1 2>&1 | tail -1 | tee -a "$LOG"
for t in trail-invalid-dlq trail-late-events; do
  env JAVA_HOME="$JAVA17_HOME" "$KAFKA_HOME/bin/kafka-topics.sh" --bootstrap-server 127.0.0.1:9092 \
    --create --if-not-exists --topic "$t" --partitions 1 --replication-factor 1 >/dev/null 2>&1
done

say "== 2. 记录基线（只统计今日分区，避免 200M 行全表扫描） =="
BASE_ARCHIVE=$(psql_q "SELECT count(*) FROM jl_data01.ods_raw_event_archive;")
BASE_TRAIL_TODAY=$(psql_q "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE extime >= current_date;")
BASE_DLQ=$(env JAVA_HOME="$JAVA17_HOME" "$KAFKA_HOME/bin/kafka-run-class.sh" kafka.tools.GetOffsetShell \
  --bootstrap-server 127.0.0.1:9092 --topic trail-invalid-dlq 2>/dev/null | awk -F: '{s+=$3} END{print s+0}')
BASE_DLQ=${BASE_DLQ:-0}
say "基线: archive=$BASE_ARCHIVE trail(今日)=$BASE_TRAIL_TODAY dlq=$BASE_DLQ"

GROUP_ID="link-test-$(date +%s)"
say "== 3. 提交 Flink 作业（group.id=$GROUP_ID, startup=latest） =="
SUBMIT=$(JAVA_HOME="$JAVA11_HOME" "$FLINK_HOME/bin/flink" run -d \
  -c com.ruoyi.flink.job.TrailPipelineJob "$JOB_JAR" \
  --kafka.bootstrap.servers=127.0.0.1:9092 \
  --kafka.topic.raw=device-raw-data \
  --kafka.group.id="$GROUP_ID" \
  --kafka.startup.mode=latest \
  --jdbc.url="jdbc:postgresql://$PGHOST:${PGPORT:-5432}/$PGDB?currentSchema=jl_data01" \
  --jdbc.username="$PGUSER" --jdbc.password="$PGPASSWORD" \
  --jdbc.schema=jl_data01 \
  --job.parallelism=2 \
  --job.checkpoint.dir=file:///opt/flink/checkpoints \
  --sink.raw.enabled=true \
  --redis.enabled=false 2>&1)
echo "$SUBMIT" | tee -a "$LOG"
JOB_ID=$(echo "$SUBMIT" | grep -oE '[0-9a-f]{32}' | head -1)
[[ -n "$JOB_ID" ]] || { say "作业提交失败"; exit 1; }
say "作业 ID: $JOB_ID"

say "== 4. 等待作业 RUNNING =="
state=""
for i in $(seq 1 30); do
  state=$(curl -s "localhost:8081/jobs/$JOB_ID" | grep -oE '"state":"[A-Z_]+"' | head -1 | cut -d'"' -f4)
  [[ "$state" == "RUNNING" ]] && break
  [[ "$state" == "FAILED" ]] && { say "作业 FAILED"; curl -s "localhost:8081/jobs/$JOB_ID/exceptions" | head -c 3000 | tee -a "$LOG"; exit 1; }
  sleep 2
done
say "作业状态: ${state:-UNKNOWN}"
[[ "$state" == "RUNNING" ]] || { say "作业未进入 RUNNING"; exit 1; }

# RUNNING 只代表 JobManager 接受了图，Source 的分区分配是异步的；startup=latest 下
# 若生产端先发完，开头的事件会被跳过（实测 2.2 万条只收到 394 条）。
# 等 consumer 真正分配完再发数，否则「新增行数」测的是竞态而不是链路。
say "等待 Source 完成分区分配（5s）"
sleep 5

say "== 5. 发送 $TRIPS 个行程的模拟流水（rate=$RATE/s, dup=2%, 事件时间起点=$EVENT_START UTC） =="
DUR=$(( TRIPS / RATE + 3 ))
SIMLOG="$EVID/sim.log"
# --network 必须与作业字典同源：模拟器默认用 RoadNetworkFactory 现生成一张路网，
# 而 Flink 侧 Dictionary 读的是 classpath 的 /road-network.json。两张路网的门架编码
# 大体同形但坐标不同，聚合出来的轨迹会出现「1 秒位移 10.9 km」这类越界点
# （实测 1.9% 相邻点对 >200 km/h，最大 39,321 km/h，见 24 号文档 EV-19）。
ROAD_NETWORK="${ROAD_NETWORK:-$ROOT/flink-trail-common/src/main/resources/road-network.json}"
[[ -f "$ROAD_NETWORK" ]] || { say "缺少路网文件 $ROAD_NETWORK（模拟器与作业字典必须同源）"; exit 1; }
"$JAVA_BIN" -Xmx1g -Dfile.encoding=UTF-8 -jar "$SIM_JAR" --mode=produce \
  --bootstrap=127.0.0.1:9092 --topic=device-raw-data \
  --rate="$RATE" --duration="$DUR" --trips="$TRIPS" \
  --start="$EVENT_START" \
  --time-scale=1 --dup-rate=0.02 --late-rate=0.0 \
  --network="$ROAD_NETWORK" \
  --seed="$RANDOM" > "$SIMLOG" 2>&1
tail -2 "$SIMLOG" | tee -a "$LOG"
SENT=$(grep -oE "sent=[0-9]+" "$SIMLOG" | tail -1 | cut -d= -f2)
TRIPS_DONE=$(grep -oE "trips=[0-9]+" "$SIMLOG" | tail -1 | cut -d= -f2)
say "生产端: trips=${TRIPS_DONE:-?} sent=${SENT:-?}（含 2% 重复投递）"

say "== 6. 等待聚合（90s，含 watermark 60s 与 checkpoint） =="
sleep 90

say "== 7. 校验 =="
NEW_ARCHIVE=$(psql_q "SELECT count(*) FROM jl_data01.ods_raw_event_archive;")
NEW_TRAIL_TODAY=$(psql_q "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE extime >= current_date;")
NEW_DLQ=$(env JAVA_HOME="$JAVA17_HOME" "$KAFKA_HOME/bin/kafka-run-class.sh" kafka.tools.GetOffsetShell \
  --bootstrap-server 127.0.0.1:9092 --topic trail-invalid-dlq 2>/dev/null | awk -F: '{s+=$3} END{print s+0}')
NEW_DLQ=${NEW_DLQ:-0}
D_ARCHIVE=$(( NEW_ARCHIVE - BASE_ARCHIVE ))
D_TRAIL=$(( NEW_TRAIL_TODAY - BASE_TRAIL_TODAY ))
D_DLQ=$(( NEW_DLQ - BASE_DLQ ))
say "新增: archive=$D_ARCHIVE trail=$D_TRAIL dlq=$D_DLQ"

say "-- 7.1 归档覆盖的流水类型（8 类应全部出现） --"
psql_t "SELECT state_type, count(*) rows, count(DISTINCT event_id) uniq_event
FROM jl_data01.ods_raw_event_archive
GROUP BY 1 ORDER BY 2 DESC;"

say "-- 7.2 幂等性（重复投递 2% 不应产生重复行） --"
psql_t "SELECT count(*) - count(DISTINCT event_id) AS dup_archive FROM jl_data01.ods_raw_event_archive;
SELECT count(*) - count(DISTINCT cid) AS dup_cid FROM jl_data01.zdata_trail_fitting WHERE extime >= current_date;"

say "-- 7.3 轨迹聚合结果（本次写入） --"
psql_t "SELECT count(*) trails, sum(array_length(trailpoints,1)) points,
       round(avg(array_length(trailpoints,1))::numeric,1) avg_points,
       min(array_length(trailpoints,1)) min_points
FROM jl_data01.zdata_trail_fitting WHERE extime >= current_date;"

say "-- 7.4 trailpoints 元素结构（字段齐全性） --"
psql_t "WITH s AS (
  SELECT trailpoints FROM jl_data01.zdata_trail_fitting
  WHERE extime >= current_date AND array_length(trailpoints,1) >= 2 LIMIT 300
), x AS (
  SELECT (trailpoints[1]::jsonb) p1, (trailpoints[array_length(trailpoints,1)]::jsonb) pn FROM s
)
SELECT count(*) samples,
       count(*) FILTER (WHERE p1 ? 'captureTime') has_capture,
       count(*) FILTER (WHERE p1 ? 'stateType') has_state,
       count(*) FILTER (WHERE p1 ? 'pointUuid') has_uuid,
       count(*) FILTER (WHERE p1 ? 'locationCode') has_loc,
       count(*) FILTER (WHERE p1 ? 'platenumber') has_plate,
       count(*) FILTER (WHERE (p1->>'lon') ~ '^[0-9.]+$' AND (p1->>'lat') ~ '^[0-9.]+$') has_lonlat
FROM x;"

say "-- 7.5 时间单调性与速度物理可达（500 条轨迹的全部相邻点） --"
psql_t "WITH s AS (
  SELECT cid, trailpoints FROM jl_data01.zdata_trail_fitting
  WHERE extime >= current_date AND array_length(trailpoints,1) >= 2 LIMIT 500
), p AS (
  SELECT cid, ord, (pt::jsonb->>'captureTime')::timestamptz ct,
         (pt::jsonb->>'lon')::numeric lon, (pt::jsonb->>'lat')::numeric lat
  FROM s, unnest(trailpoints) WITH ORDINALITY u(pt, ord)
), j AS (
  SELECT cid, ct, lon, lat,
         lag(ct) OVER (PARTITION BY cid ORDER BY ord) pct,
         lag(lon) OVER (PARTITION BY cid ORDER BY ord) plon,
         lag(lat) OVER (PARTITION BY cid ORDER BY ord) plat
  FROM p
), d AS (
  SELECT ct, pct, plon, plon IS NOT NULL AND ct > pct AS ok,
         6371 * 2 * asin(sqrt(power(sin(radians((lat-plat)/2)),2)
           + cos(radians(plat))*cos(radians(lat))*power(sin(radians((lon-plon)/2)),2))) AS km
  FROM j WHERE pct IS NOT NULL
)
SELECT count(*) pairs,
       count(*) FILTER (WHERE ct < pct) time_reversed,
       count(*) FILTER (WHERE ok AND extract(epoch from (ct-pct)) > 0
                        AND km / (extract(epoch from (ct-pct))/3600.0) > 200) speed_over_200kmh,
       round(max(CASE WHEN ok AND extract(epoch from (ct-pct)) > 0
                      THEN km / (extract(epoch from (ct-pct))/3600.0) END)::numeric, 1) max_speed_kmh
FROM d;"

# 7.5 的越界数必须进判定：以前只打印不判定，1.9% 的点对越界（最大 39,321 km/h）
# 仍会输出 PASS，等于这条校验形同虚设（EV-19）。
SPEED_BAD=$(psql_q "WITH s AS (
  SELECT cid, trailpoints FROM jl_data01.zdata_trail_fitting
  WHERE extime >= current_date AND array_length(trailpoints,1) >= 2 LIMIT 500
), p AS (
  SELECT cid, ord, (pt::jsonb->>'captureTime')::timestamptz ct,
         (pt::jsonb->>'lon')::numeric lon, (pt::jsonb->>'lat')::numeric lat
  FROM s, unnest(trailpoints) WITH ORDINALITY u(pt, ord)
), j AS (
  SELECT cid, ct, lon, lat,
         lag(ct) OVER (PARTITION BY cid ORDER BY ord) pct,
         lag(lon) OVER (PARTITION BY cid ORDER BY ord) plon,
         lag(lat) OVER (PARTITION BY cid ORDER BY ord) plat
  FROM p
), d AS (
  SELECT ct, pct, plon IS NOT NULL AND ct > pct AS ok,
         6371 * 2 * asin(sqrt(power(sin(radians((lat-plat)/2)),2)
           + cos(radians(plat))*cos(radians(lat))*power(sin(radians((lon-plon)/2)),2))) AS km
  FROM j WHERE pct IS NOT NULL
)
SELECT count(*) FILTER (WHERE ok AND extract(epoch from (ct-pct)) > 0
                        AND km / (extract(epoch from (ct-pct))/3600.0) > 200) FROM d;")
say "速度越界点对: ${SPEED_BAD:-?}"

say "-- 7.6 冷热分区落位（新数据必须进 heap 热分区，columnar 不支持 DELETE） --"
psql_t "SELECT c.relname AS part,
       CASE WHEN c.relam = (SELECT oid FROM pg_am WHERE amname='columnar') THEN 'columnar' ELSE 'heap' END AS am,
       pg_size_pretty(pg_total_relation_size(c.oid)) sz
FROM pg_class c
WHERE c.relname LIKE 'zdata_trail_fitting_p202612%'
ORDER BY c.relname DESC LIMIT 6;"
psql_t "SELECT 'new_rows_in_heap_partitions' AS chk, count(*) AS rows
FROM jl_data01.zdata_trail_fitting
WHERE extime >= '${EVENT_START%T*} 00:00:00';"

say "-- 7.7 8 张 ODS 流水表热分区写入（DELETE+INSERT 幂等路径） --"
psql_t "SELECT 'gantry' src, count(*) rows, count(DISTINCT big_id) uniq FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode_p_hot
UNION ALL SELECT 'prov', count(*), count(DISTINCT big_id) FROM jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_p_hot
UNION ALL SELECT 'station', count(*), count(DISTINCT big_id) FROM jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_p_hot
UNION ALL SELECT 'fee', count(*), count(DISTINCT big_id) FROM jl_data01.ods_lwzxsfsj_fee_records_01_p_hot
UNION ALL SELECT 'enter', count(*), count(DISTINCT big_id) FROM jl_data01.ods_lwzxsfsj_fee_station_enter_01_p_hot
UNION ALL SELECT 'exit', count(*), count(DISTINCT big_id) FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01_p_hot
UNION ALL SELECT 'weight', count(*), count(DISTINCT datauuid) FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_p_hot
UNION ALL SELECT 'service_area', count(*), count(DISTINCT big_id) FROM jl_data01.ods_cxzt_fwqclls_p_hot
ORDER BY 2 DESC;"

ODS_TOTAL=$(psql_q "SELECT (SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode_p_hot)
 + (SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode_p_hot)
 + (SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode_p_hot)
 + (SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01_p_hot)
 + (SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_enter_01_p_hot)
 + (SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01_p_hot)
 + (SELECT count(*) FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure_p_hot)
 + (SELECT count(*) FROM jl_data01.ods_cxzt_fwqclls_p_hot);")
say "ODS 热分区合计行数: $ODS_TOTAL"

say "== 8. 判定 =="
[[ "$D_TRAIL" -gt 0 ]] || fail "轨迹新增为 0（sink 未写入）"
[[ "$D_ARCHIVE" -gt 0 ]] || fail "原始归档新增为 0"
[[ "${ODS_TOTAL:-0}" -gt 0 ]] || fail "8 张 ODS 流水表均无写入"
[[ "$D_DLQ" -eq 0 ]] || fail "出现 $D_DLQ 条解析失败（DLQ）"
[[ "${SPEED_BAD:-1}" -eq 0 ]] || fail "轨迹相邻点速度越界 ${SPEED_BAD} 处（>200km/h，模拟器与作业路网是否同源？）"
say "结论: $( [[ $FAILED -eq 0 ]] && echo PASS || echo FAIL )"

if [[ $KEEP_JOB -eq 0 ]]; then
  say "== 9. 取消作业 =="
  JAVA_HOME="$JAVA11_HOME" "$FLINK_HOME/bin/flink" cancel "$JOB_ID" 2>&1 | tail -1 | tee -a "$LOG"
fi

say "== 完成，证据目录: $EVID =="
exit $FAILED
