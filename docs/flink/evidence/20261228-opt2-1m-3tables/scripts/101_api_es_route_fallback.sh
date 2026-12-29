#!/usr/bin/env bash
# ============================================================================
# opt2 三表 API 查询实测：ES 路由 + PG 兜底（legacy）
#
# 接口（实测确认的真实路径）：
#   snapshot  GET /api/v1/internal/base/snapshotflow/list?platenumber=&applyTime1=&applyTime2=
#   feerecords GET /api/v1/internal/base/feerecords/list?vehicleplate=&inApplyTime1=&inApplyTime2=
#              （注意：收费流水的时间参数名是 inApplyTime1/2；传 applyTime1/2 会被忽略，
#                ES 分支会退回「近 7 天」默认窗口，实测见 logs/30-api-summary.txt 与补充说明）
#   trail     GET /api/v1/internal/base/sysutil/carTrackQueryByCarNo?carNo=&applyTime1=&applyTime2=
#
# 场景：
#   A. engine=legacy（默认）三表接口基线（PG 直查）；
#   B. POST /api/v3/es/activate 切 ES → 三表接口走 ES；
#   C. 停 ES → ES 引擎下查询（设计为不回退，返回错误码/503，防雪崩）；
#   D. 切回 legacy → 三表接口 200，PG 兜底；
#   E. ES 宕机 + TRAFFIC_QUERY_ENGINE=es 重启 API → 启动自愈回退 legacy（WARN）；
#   F. 恢复 ES → 再切 es，确认 ES 路由恢复。
# 前置：99/100 已完成；ES 容器 es9、API jar 已构建。
# 证据：docs/flink/evidence/20261228-opt2-1m-3tables
# ============================================================================
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
EV="${OUT_DIR:-$REPO_ROOT/docs/flink/evidence/20261228-opt2-1m-3tables}"
API="http://127.0.0.1:9902"
TOKEN="${TRAFFIC_INTERNAL_TOKEN:-a08e8ef20cadddf0ce381b6115bb8817b6498802fc05acd8}"
JAVA_HOME="${JAVA_HOME:-/usr/lib/jvm/java-21}"
JAR="$REPO_ROOT/pro-business-api/target/pro-business-api-1.0.jar"
export PGPASSWORD="${PG_PASS:-pg-test-2026}"
PSQL=(psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -Atc)
H=(-H "X-Internal-Token: $TOKEN")
mkdir -p "$EV/logs" "$EV/scripts"
cp "$REPO_ROOT"/deploy/repro/101_api_es_route_fallback.sh "$EV/scripts/" 2>/dev/null || true

start_api() {  # $1=engine $2=logname
  pkill -f 'server.port=9902' > /dev/null 2>&1 || true
  sleep 4
  SPRING_DATASOURCE_DRUID_MASTER_URL='jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=carmonit&stringtype=unspecified&ApplicationName=carmonit-backend' \
  SPRING_DATASOURCE_DRUID_MASTER_USERNAME=postgres SPRING_DATASOURCE_DRUID_MASTER_PASSWORD="$PGPASSWORD" \
  SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_URL='jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=jl_data01&characterEncoding=UTF-8&useUnicode=true&useSSL=false&serverTimezone=Asia/Shanghai' \
  SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_USERNAME=postgres SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_PASSWORD="$PGPASSWORD" \
  TRAFFIC_AUTH_ENABLED=false TRAFFIC_INTERNAL_TOKEN="$TOKEN" TRAFFIC_API_INTERNAL_TOKEN="$TOKEN" \
  TRAFFIC_QUERY_ENGINE="$1" ELASTICSEARCH_HOST=127.0.0.1 ELASTICSEARCH_PORT=9200 \
  SUSPICIOUS_SYNC_SECRET=b9fd73b0abeb6c8fdfb95df75c58cb6fff70ad69b00b3193ded44fcce6e5b248 \
  SYNC_FULL_SYNC_ENABLED=false LOG_ROOT_LEVEL=info \
  nohup "$JAVA_HOME/bin/java" -Xms256m -Xmx768m -Dserver.port=9902 -Duser.timezone=Asia/Shanghai \
    -Dsync.full-sync-enabled=false -Ddetection.interval-minutes=1800 \
    -jar "$JAR" > "$EV/logs/$2" 2>&1 &
  echo $! > /tmp/cdc-1m/api.pid
  for i in $(seq 1 90); do
    if curl -s -m 2 -o /dev/null -w '%{http_code}' "${H[@]}" "$API/api/v3/es/status" | grep -qE '200|503'; then
      echo "api_ready_after=${i}x2s"; return 0
    fi
    sleep 2
  done
  echo "api_start_timeout"; return 1
}

T1P=$(date -d '-7 days' '+%Y-%m-%d 00:00:00')
T2P=$(date '+%Y-%m-%d %H:%M:%S')
T1=${T1P// /%20}
T2=${T2P// /%20}

query3() {  # $1=tag
  local tag=$1
  # 车牌含中文，必须 percent-encode：Tomcat 按 RFC 7230 拒绝请求行里的裸 UTF-8 字节（HTTP 400）
  # 收费流水的时间参数名与另两张表不同：ES 分支 TrafficListFacade.queryFee() 读的是
  # q.getInApplyTime1()/getInApplyTime2()（legacy 的 Mapper 同样用 inApplyTime1/2），
  # 只传 applyTime1/2 会被忽略 → ES 退回默认「近 7 天」窗口，同参下就会和 legacy 对不上。
  for ep in "snapshot:/api/v1/internal/base/snapshotflow/list?platenumber=$PLATE_ENC&applyTime1=$T1&applyTime2=$T2&pageNum=1&pageSize=10" \
            "feerecords:/api/v1/internal/base/feerecords/list?vehicleplate=$PLATE_ENC&inApplyTime1=$T1&inApplyTime2=$T2&applyTime1=$T1&applyTime2=$T2&pageNum=1&pageSize=10" \
            "trail:/api/v1/internal/base/sysutil/carTrackQueryByCarNo?carNo=$PLATE_ENC&applyTime1=$T1&applyTime2=$T2&pageNum=1&pageSize=10"; do
    local name="${ep%%:*}" path="${ep#*:}"
    local out="$EV/logs/30-$tag-$name.json"
    local meta
    # /api/v1/internal/* 必须带 X-Internal-Token（缺省返回 {"code":403,"message":"内部端点需要有效的 X-Internal-Token"}）
    meta=$(curl -s -m 60 "${H[@]}" -o "$out" -w 'http=%{http_code} time=%{time_total}s' "$API$path")
    local summary
    summary=$(python3 - "$out" <<'PY' 2>/dev/null || echo "code=? msg=parse_error"
import json,sys
try:
    d=json.load(open(sys.argv[1],encoding='utf-8'))
    rows=d.get('rows') or []
    print("code=%s total=%s rows=%s msg=%s" % (d.get('code'), d.get('total'), len(rows), str(d.get('msg'))[:40]))
except Exception:
    print("code=? msg=not_json")
PY
)
    echo "$tag | $name | $meta | $summary" | tee -a "$EV/logs/30-api-summary.txt"
  done
}

: > "$EV/logs/30-api-summary.txt"
PLATE=$("${PSQL[@]}" "select plate from jl_data01.zdata_trail_fitting where extime > now() - interval '7 days' group by plate order by count(*) desc limit 1")
PLATE_ENC=$(python3 -c 'import sys,urllib.parse;print(urllib.parse.quote(sys.argv[1]))' "$PLATE")
echo "probe_plate=$PLATE (encoded=$PLATE_ENC)  window=[$T1, $T2]" | tee -a "$EV/logs/30-api-summary.txt"
# PG 基线用与接口完全相同的时间窗（T1P~T2P），否则「近 7 天」与「7 天前 00:00 起」差几小时会对不上
"${PSQL[@]}" "select 'pg_snapshot', count(*) from jl_data01.ods_rt_szdn_snapshot_flow_addcode where plate='$PLATE' and snapshottime between '$T1P' and '$T2P'
union all select 'pg_fee', count(*) from jl_data01.ods_lwzxsfsj_fee_records_01 where plate='$PLATE' and transtime between '$T1P' and '$T2P'
union all select 'pg_trail', count(*) from jl_data01.zdata_trail_fitting where plate='$PLATE' and extime between '$T1P' and '$T2P'" \
  | tee -a "$EV/logs/30-api-summary.txt"

echo "== A. engine=legacy 基线（PG 直查） =="
start_api legacy 31-api-legacy.log
curl -s "${H[@]}" "$API/api/v3/es/status" | tee "$EV/logs/31-status-legacy.json"; echo
query3 legacy

echo "== B. 切 ES 并查询 =="
curl -s -m 30 -X POST "${H[@]}" "$API/api/v3/es/activate" | tee "$EV/logs/32-activate-es.json"; echo
sleep 2
curl -s "${H[@]}" "$API/api/v3/es/status" | tee "$EV/logs/32-status-es.json"; echo
curl -s "${H[@]}" "$API/api/v3/es/readiness" | tee "$EV/logs/32-readiness-es.json"; echo
query3 es
grep -E "查询引擎|engine|ES" "$EV/logs/31-api-legacy.log" | tail -5 | tee "$EV/logs/32-api-log-es.txt"

echo "== C. 停 ES → ES 引擎查询（设计：不回退，报错） =="
docker stop es9 > "$EV/logs/33-es-stop.log" 2>&1
sleep 5
query3 es_down
curl -s -m 10 -o /dev/null -w 'status_endpoint_http=%{http_code}\n' "${H[@]}" "$API/api/v3/es/status" | tee -a "$EV/logs/30-api-summary.txt"

echo "== D. 切回 legacy → PG 兜底 =="
curl -s -m 30 -X POST "${H[@]}" "$API/api/v3/es/activate?engine=legacy" | tee "$EV/logs/34-activate-legacy.json"; echo
sleep 2
query3 legacy_fallback

echo "== E. ES 宕机 + engine=es 重启 → 启动自愈回退 legacy =="
start_api es 35-api-restart-es-with-es-down.log
grep -E "回退|fallback|WARN|legacy" "$EV/logs/35-api-restart-es-with-es-down.log" | tail -8 | tee "$EV/logs/35-fallback-warn.txt"
curl -s "${H[@]}" "$API/api/v3/es/status" | tee "$EV/logs/35-status-after-autofallback.json"; echo
query3 autofallback

echo "== F. 恢复 ES，再切 es 验证路由恢复 =="
docker start es9 >> "$EV/logs/33-es-stop.log" 2>&1
for i in $(seq 1 60); do
  [ "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:9200/ 2>/dev/null)" = "200" ] && break
  sleep 2
done
start_api es 36-api-es-final.log
sleep 3
curl -s -m 30 -X POST "${H[@]}" "$API/api/v3/es/activate" | tee "$EV/logs/36-activate-es-final.json"; echo
query3 es_final
curl -s "${H[@]}" "$API/api/v3/es/status" | tee "$EV/logs/36-status-final.json"; echo
echo "[101_api_es_route_fallback] done, evidence=$EV/logs/30-api-summary.txt"
