#!/usr/bin/env python3
"""PG INSERT/UPDATE/DELETE -> Debezium CDC -> Kafka -> SearchSync -> ES 实机验证。
同时用 ids 查询与 GET /<index>/_doc/<id> 直查交叉验证，并记录 _version(LSN)。
"""
import json
import os
import subprocess
import time
import urllib.error
import urllib.request

PG_PASS = "pg-test-2026"
ENV = dict(os.environ, PGPASSWORD=PG_PASS)
ES = "http://127.0.0.1:9200"
OUT = os.environ.get("CDC_ES_OUT", "/workspace/car-monit-api/docs/flink/evidence/20261230-opt3/logs/06_cdc_es_crud_v6.json")


def psql(sql):
    r = subprocess.run(
        ["psql", "-h", "127.0.0.1", "-p", "5433", "-U", "postgres", "-d", "traffic", "-v", "ON_ERROR_STOP=1", "-Atc", sql],
        env=ENV, capture_output=True, text=True, timeout=30,
    )
    if r.returncode != 0:
        raise RuntimeError(r.stderr)
    return r.stdout.strip()


def http(method, path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(ES + path, data=data, method=method, headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            raw = resp.read().decode()
            return resp.status, json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        raw = e.read().decode()
        try:
            return e.code, json.loads(raw)
        except Exception:
            return e.code, {"raw": raw}


def find_doc(prefix, doc_id):
    st, res = http("POST", f"/{prefix}-*/_search?size=2", {"version": True, "query": {"ids": {"values": [doc_id]}}})
    hits = res.get("hits", {}).get("hits", [])
    if st != 200 or not hits:
        return {"found": False, "search_status": st}
    h = hits[0]
    idx = h["_index"]
    st2, direct = http("GET", f"/{idx}/_doc/{doc_id}")
    return {
        "found": True,
        "index": idx,
        "id": h["_id"],
        "version": h.get("_version"),
        "source": h.get("_source", {}),
        "direct_get_status": st2,
        "direct_found": direct.get("found") if isinstance(direct, dict) else None,
    }


def dlq_count():
    # 用 topic 尾部 offset 观察 DLQ 消息量
    try:
        out = subprocess.check_output(
            ["docker", "exec", "cmt-kafka", "/opt/kafka/bin/kafka-get-offsets.sh",
             "--bootstrap-server", "127.0.0.1:9092", "--topic", "search-sync-v2-dlq"],
            text=True, timeout=20, stderr=subprocess.DEVNULL,
        )
        return sum(int(x.split(":")[-1]) for x in out.strip().splitlines() if ":" in x)
    except Exception as e:
        return f"unavailable: {type(e).__name__}"


CASES = [
    {
        "name": "snapshot",
        "table": "jl_data01.ods_rt_szdn_snapshot_flow_addcode",
        "prefix": "snapshot-flow-v2",
        "doc_id": "snapshot:989900000000011",
        "big_id": 989900000000011,
        "insert": "big_id, snapshottime, plate, plate_color, laneid, direction, gantry_id",
        "insert_vals": "989900000000011, now(), '测A00011', 1, 7, 1, (SELECT id FROM jl_data01.ods_szdn_gantry ORDER BY id LIMIT 1)",
        "insert_field": ("laneid", 7),
        "update_set": "laneid = 9",
        "update_field": ("laneid", 9),
    },
    {
        "name": "fee",
        "table": "jl_data01.ods_lwzxsfsj_fee_records_01",
        "prefix": "fee-records-v2",
        "doc_id": "fee:989900000000012",
        "big_id": 989900000000012,
        "insert": "big_id, transtime, plate, plate_color, fee, pay_fee, discount_fee, deal_status",
        "insert_vals": "989900000000012, now(), '测A00012', 1, 100, 88, 12, 1",
        "insert_field": ("payfee", 88),
        "update_set": "pay_fee = 66, fee = 75, discount_fee = 9",
        "update_field": ("payfee", 66),
    },
]

report = {
    "tested_at": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
    "precondition_orphan_cleanup": {
        "note": "历史孤儿测试文档核查（仅记录 HTTP 状态，不参与本轮 all_ok 判定）",
        "checked_at": time.strftime("%F %T%z"),
        "orphan_after": {k: http("GET", f"/{p}/_doc/{i}")[0] for k, p, i in [
            ("snapshot:989900000000001", "snapshot-flow-v2-202612", "snapshot:989900000000001"),
            ("fee:989900000000002", "fee-records-v2-202612", "fee:989900000000002"),
        ]},
    },
    "cases": [],
}

for c in CASES:
    entry = {"name": c["name"], "doc_id": c["doc_id"], "steps": {}}
    psql(f"DELETE FROM {c['table']} WHERE big_id={c['big_id']};")
    time.sleep(0.5)

    # 1. INSERT
    lsn0 = psql("SELECT pg_current_wal_insert_lsn();")
    t0 = time.monotonic()
    psql(f"INSERT INTO {c['table']} ({c['insert']}) VALUES ({c['insert_vals']});")
    # 观测窗口设为 45s：EsBulkSink 仅在「新事件到达且距上次 flush >=1s」或「30s checkpoint」时 flush，
    # 低流量孤立事件最坏需等待约一个 checkpoint 周期（30s）才落 ES，20s 超时会把仍在 buffer 的事件误判为丢失。
    step_timeout_ms = 45000
    lat_ms, doc = 0, None
    k, v = c["insert_field"]
    while (time.monotonic() - t0) * 1000 < step_timeout_ms:
        doc = find_doc(c["prefix"], c["doc_id"])
        if doc.get("found") and doc["source"].get(k) == v:
            lat_ms = round((time.monotonic() - t0) * 1000, 1)
            break
        time.sleep(0.15)
    entry["steps"]["insert"] = {"ok": bool(doc and doc.get("found") and doc["source"].get(k) == v), "latency_ms": lat_ms, "start_lsn": lsn0, "es": doc}

    # 2. UPDATE
    lsn_u = psql("SELECT pg_current_wal_insert_lsn();")
    t0 = time.monotonic()
    psql(f"UPDATE {c['table']} SET {c['update_set']} WHERE big_id={c['big_id']};")
    uk, uv = c["update_field"]
    u_ok, u_doc, u_lat = False, None, 0
    while (time.monotonic() - t0) * 1000 < step_timeout_ms:
        u_doc = find_doc(c["prefix"], c["doc_id"])
        if u_doc.get("found") and u_doc["source"].get(uk) == uv and u_doc.get("version", 0) > (doc or {}).get("version", 0):
            u_ok = True
            u_lat = round((time.monotonic() - t0) * 1000, 1)
            break
        time.sleep(0.15)
    entry["steps"]["update"] = {"ok": u_ok, "latency_ms": u_lat, "start_lsn": lsn_u, "es": u_doc}

    # 3. DELETE
    lsn_d = psql("SELECT pg_current_wal_insert_lsn();")
    t0 = time.monotonic()
    psql(f"DELETE FROM {c['table']} WHERE big_id={c['big_id']};")
    d_ok, d_lat, direct_st = False, 0, 200
    while (time.monotonic() - t0) * 1000 < step_timeout_ms:
        d_doc = find_doc(c["prefix"], c["doc_id"])
        known_index = (u_doc or {}).get("index") or (doc or {}).get("index") or f"{c['prefix']}-{time.strftime('%Y%m')}"
        st_code, direct = http("GET", f"/{known_index}/_doc/{c['doc_id']}")
        direct_st = st_code
        if not d_doc.get("found") and st_code == 404:
            d_ok = True
            d_lat = round((time.monotonic() - t0) * 1000, 1)
            break
        time.sleep(0.15)
    entry["steps"]["delete"] = {"ok": d_ok, "latency_ms": d_lat, "start_lsn": lsn_d, "ids_query_found": d_doc.get("found"), "direct_get_http": direct_st}
    report["cases"].append(entry)

report["dlq_topic_offsets_sum"] = dlq_count()
report["all_ok"] = all(s["ok"] for c in report["cases"] for s in c["steps"].values())
os.makedirs(os.path.dirname(OUT), exist_ok=True)
with open(OUT, "w") as f:
    json.dump(report, f, ensure_ascii=False, indent=2)
print(json.dumps({
    "all_ok": report["all_ok"],
    "orphan_after": report["precondition_orphan_cleanup"]["orphan_after"],
    "cases": [{"name": c["name"], **{k: {"ok": v["ok"], "ms": v["latency_ms"]} for k, v in c["steps"].items()}} for c in report["cases"]],
    "dlq_topic_offsets_sum": report["dlq_topic_offsets_sum"],
}, ensure_ascii=False, indent=2))
