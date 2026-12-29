#!/usr/bin/env bash
# ============================================================================
# API 侧 E2E（新 jar，v3 验收库）：三表接口 ES 路由 vs PG 一致性 + 8 态轨迹点回查
# 前置：115_activate_v3_schema.sh on（jl_data01 = v3 验收库）
# 用法：bash deploy/repro/117_api_route_e2e_v3.sh [结果文件]
# ============================================================================
set -uo pipefail
export PGPASSWORD="${PGPASSWORD:-pg-test-2026}"
PG="postgresql://${PGUSER:-postgres}@127.0.0.1:${PGPORT:-5433}/traffic"
TOKEN="${TRAFFIC_INTERNAL_TOKEN:-a08e8ef20cadddf0ce381b6115bb8817b6498802fc05acd8}"
ROOT="${ROOT:-/mnt/d/work/IdeaProjects/car-monit-api}"
EV="$ROOT/docs/flink/evidence/20261229-v3-schema-e2e"
OUT="${1:-$EV/results/08_api_route_e2e_v3.txt}"
JAVA="/usr/lib/jvm/java-21/bin/java"
API_JAR="$ROOT/pro-business-api/target/pro-business-api-1.0.jar"
WORK=/tmp/api-e2e-v3
mkdir -p "$WORK" "$EV/results" "$EV/logs"

pkill -f 'server.port=9902' >/dev/null 2>&1 || true
sleep 2
env \
  SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_URL="jdbc:postgresql://127.0.0.1:5433/traffic?currentSchema=jl_data01&stringtype=unspecified" \
  SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_USERNAME=postgres \
  SPRING_DATASOURCE_DYNAMIC_DATASOURCE_MASTER_PASSWORD="$PGPASSWORD" \
  TRAFFIC_INTERNAL_TOKEN="$TOKEN" TRAFFIC_AUTH_ENABLED=false TRAFFIC_SYNC_ENABLED=false \
  "$JAVA" -Xms384m -Xmx1024m -jar "$API_JAR" --server.port=9902 > "$WORK/api.log" 2>&1 &
API_PID=$!
for _ in $(seq 1 100); do
  code=$(curl -s -o /dev/null -w '%{http_code}' -H "X-Internal-Token: $TOKEN" \
    "http://127.0.0.1:9902/api/v1/internal/base/feerecords/list?pageNum=1&pageSize=1" || true)
  [ "$code" = "200" ] && break
  sleep 2
done
[ "$code" = "200" ] || { echo "API 未就绪" >&2; tail -30 "$WORK/api.log" >&2; exit 2; }

python3 - "$PG" "$TOKEN" "$WORK" "$EV" <<'PY' | tee "$OUT"
import json, subprocess, sys, urllib.request, urllib.parse
pg, token, work, ev = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
def psql(sql):
    return subprocess.run(["psql", pg, "-Atc", sql], capture_output=True, text=True,
                          env={"PGPASSWORD": "pg-test-2026", "PATH": "/usr/bin:/bin"}).stdout.strip()
def call(path, method="GET", body=None):
    req = urllib.request.Request(f"http://127.0.0.1:9902{path}", method=method,
                                 headers={"X-Internal-Token": token,
                                          "Content-Type": "application/json"},
                                 data=None if body is None else json.dumps(body).encode())
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read())
        except Exception:
            return e.code, None
def total(body):
    if not isinstance(body, dict):
        return None
    for k in ("total", "count"):
        if k in body:
            return body[k]
    d = body.get("data")
    if isinstance(d, dict) and "total" in d:
        return d["total"]
    if isinstance(d, list):
        return len(d)
    return None

print("== API 三表 ES 路由 vs PG 一致性（v3 验收库） ==")
plate = psql("select plate from jl_data01.zdata_trail_fitting group by plate order by count(*) desc limit 1")
tmin, tmax = psql("select to_char(min(coalesce(entime,extime)),'YYYY-MM-DD HH24:MI:SS')||'|'||to_char(max(coalesce(entime,extime)),'YYYY-MM-DD HH24:MI:SS') from jl_data01.zdata_trail_fitting").split("|")
enc = urllib.parse.quote
print(f"样本车牌={plate} 窗口={tmin} ~ {tmax}")

pg_trail = int(psql(f"select count(*) from jl_data01.zdata_trail_fitting where plate='{plate}' and extime between '{tmin}' and '{tmax}'"))
pg_snap = int(psql(f"select count(*) from jl_data01.ods_rt_szdn_snapshot_flow_addcode where plate='{plate}' and snapshottime between '{tmin}' and '{tmax}'"))
pg_fee = int(psql(f"select count(*) from jl_data01.ods_lwzxsfsj_fee_records_01 where plate='{plate}' and transtime between '{tmin}' and '{tmax}'"))
print(f"PG 基线: trail={pg_trail} snapshot={pg_snap} fee={pg_fee}")

q_trail = f"/api/v1/internal/base/sysutil/carTrackQueryByCarNo?carNo={enc(plate)}&applyTime1={enc(tmin)}&applyTime2={enc(tmax)}&pageNum=1&pageSize=5&flag=bannian"
q_snap = f"/api/v1/internal/base/snapshotflow/list?platenumber={enc(plate)}&applyTime1={enc(tmin)}&applyTime2={enc(tmax)}&pageNum=1&pageSize=5"
q_fee = (f"/api/v1/internal/base/feerecords/list?vehicleplate={enc(plate)}&inApplyTime1={enc(tmin)}"
         f"&inApplyTime2={enc(tmax)}&applyTime1={enc(tmin)}&applyTime2={enc(tmax)}&pageNum=1&pageSize=5")

result = {}
for engine in ("legacy", "es"):
    st, body = call(f"/api/v3/es/activate" + ("" if engine == "es" else "?engine=legacy"), "POST")
    print(f"\n-- 切引擎 {engine}: POST /api/v3/es/activate -> {st}")
    _, status = call("/api/v3/es/status")
    print(f"   /api/v3/es/status activeEngine={(status or {}).get('data', status) if isinstance(status, dict) else status}")
    for name, q, base in (("trail", q_trail, pg_trail), ("snapshot", q_snap, pg_snap), ("fee", q_fee, pg_fee)):
        st, body = call(q)
        tot = total(body)
        rows = (body or {}).get("rows") or ((body or {}).get("data") or {}).get("rows") if isinstance(body, dict) else None
        n = len(rows) if isinstance(rows, list) else None
        result[(engine, name)] = (st, tot, base, n)
        print(f"   {name}: http={st} total={tot} PG={base} 一致={'Y' if tot == base else 'N'} 返回行={n}")

print("\n== 8 态轨迹点回查（/trail/point/{pointUuid}?stateType=） ==")
# 说明：getByTrailBo 的契约是回填「图片/车牌颜色/设备编号」等展示字段，不回传整行流水对象，
#       因此这里按 devCode / platecolor / imagesArry 是否落值判断是否命中；
#       收费站入口/出口两类实现里只置 imagesArry=""（无展示字段），以 SQL 命中矩阵为准。
rows = psql("""select distinct on (p->>'stateType') p->>'stateType', p->>'pointUuid', t.plate
                 from jl_data01.zdata_trail_fitting t,
                      lateral jsonb_array_elements(jl_data01.opt2_trailpoints_json(t.trailpoints_bin,t.plate)::jsonb) p
                order by p->>'stateType'""")
okcnt = 0
for line in rows.splitlines():
    state, pu, tplate = line.split("|")
    # 轨迹点 JSON 的 stateType 带 ZdTrails: 前缀（codec 契约），API 回查入参用短码
    short = state.split(":", 1)[1] if state.startswith("ZdTrails:") else state
    st, body = call(f"/trail/point/{pu}?stateType={enc(short)}")
    data = (body or {}).get("data") or {}
    dev, color, imgs = data.get("devCode"), data.get("platecolor"), data.get("imagesArry")
    hit = any(bool(v) for v in (dev, color, imgs))
    okcnt += 1 if (st == 200 and hit) else 0
    print(f"  - {state}: pointUuid={pu} http={st} devCode={dev} platecolor={color} images={'有' if imgs else '空'} 轨迹车牌={tplate}")
print(f"8 态回查（有展示字段落值）: {okcnt}/{len([r for r in rows.splitlines() if r])}；"
      f"收费站出入口两类按契约无展示字段，命中以 SQL 矩阵为准")
PY

echo "== 结束，关闭 API =="
kill "$API_PID" >/dev/null 2>&1 || true
pkill -f 'server.port=9902' >/dev/null 2>&1 || true
cp "$WORK/api.log" "$EV/logs/08_api_v3.log"
