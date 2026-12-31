#!/usr/bin/env python3
import json, os, subprocess, time, sys

rate = int(os.environ.get("P_RATE", "3000"))
dur = int(os.environ.get("P_DURATION", "30"))
seed = os.environ.get("P_SEED", "20261243")
out_path = os.environ.get("P_OUT", "/tmp/e2e_native_bulk_rate.json")
topic = os.environ.get("P_TOPIC", "device-raw-data")

env = dict(os.environ, PGPASSWORD="pg-test-2026")
TABLES = [
 "ods_rt_szdn_snapshot_flow_addcode", "ods_rt_szdn_snapshot_flow_provcapture_addcode",
 "ods_rt_szdn_snapshot_flow_stationcapture_addcode", "ods_lwzxsfsj_fee_records_01",
 "ods_lwzxsfsj_fee_station_enter_01", "ods_lwzxsfsj_fee_station_exit_01",
 "ods_szdn_province_border_vehicle_weight_newstructure", "ods_cxzt_fwqclls",
]
def q(sql):
    return subprocess.check_output(["psql","-h","127.0.0.1","-p","5433","-U","postgres","-d","traffic","-Atc",sql], env=env, text=True).strip()
def snap_metrics():
    ods_sql = "+".join([f"(select count(*) from jl_data01.{t})" for t in TABLES])
    row = q(f"select ({ods_sql}), (select count(*) from jl_data01.zdata_trail_cid_anchor)")
    return tuple(int(x) for x in row.split("|"))

ods0, anc0 = snap_metrics()
JAR = "/workspace/car-monit-api/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
JAVA = "/usr/lib/jvm/java-21-openjdk-amd64/bin/java"
log = f"/tmp/produce_probe_{seed}.log"
cmd = [JAVA,"-XX:ActiveProcessorCount=4","-Xms256m","-Xmx512m","-jar",JAR,"--mode=produce","--bootstrap=127.0.0.1:9092",
       f"--topic={topic}",f"--rate={rate}",f"--duration={dur}",f"--seed={seed}","--time-scale=600",
       "--dup-rate=0","--late-rate=0","--vehicle-pool=300000","--max-active-trips=500000","--tick-ms=5","--drain-seconds=60",
       "--jdbc-url=jdbc:postgresql://127.0.0.1:5433/traffic","--jdbc-user=postgres","--jdbc-password=pg-test-2026","--schema=jl_data01"]
t0 = time.monotonic()
samples = []
with open(log, "w") as lf:
    p = subprocess.Popen(cmd, stdout=lf, stderr=subprocess.STDOUT)
    while p.poll() is None:
        time.sleep(5)
        ods, anc = snap_metrics()
        samples.append({"t_s": round(time.monotonic()-t0,1), "ods_delta": ods-ods0, "anchor_delta": anc-anc0})
prod_end = round(time.monotonic()-t0, 2)
print(f"baseline ods={ods0} anc={anc0} | produce_done_s={prod_end} ods={samples[-1]['ods_delta']} anc={samples[-1]['anchor_delta']}", flush=True)
prev = samples[-1]
catch_end = None
for i in range(60):
    time.sleep(5)
    ods, anc = snap_metrics()
    el = round(time.monotonic()-t0, 1)
    s = {"t_s": el, "ods_delta": ods-ods0, "anchor_delta": anc-anc0,
         "ods_rate_5s": round(((ods-ods0)-prev["ods_delta"])/5.0), "anchor_rate_5s": round(((anc-anc0)-prev["anchor_delta"])/5.0)}
    prev = s
    samples.append(s)
    print(s, flush=True)
    if i >= 2 and s["ods_delta"] == samples[-2]["ods_delta"] and s["anchor_delta"] == samples[-2]["anchor_delta"]:
        catch_end = el
        break
txt = open(log).read()
last_line = [l for l in txt.splitlines() if "模拟结束:" in l]
res = {"baseline": {"ods": ods0, "anchor": anc0}, "prod_end_s": prod_end, "catchup_done_t_s": catch_end,
       "produce_summary": last_line[-1] if last_line else None, "samples": samples}
json.dump(res, open(out_path, "w"), ensure_ascii=False, indent=2)
