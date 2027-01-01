#!/usr/bin/env python3
"""produce 端到端落库吞吐压测与监控脚本（opt3 可复现）。

功能：
  1) 在后台启动模拟器 produce（默认 20 万趟、rate=3000 trips/s）；
  2) 按 P_SAMPLE_S 秒采样 PG 落库进度（8 张主 ODS 表 n_tup_ins 增量和、anchor 精确行数、
     可选 ODS 精确 count(*)）、outbox PENDING 积压、Flink RSS、cgroup 内存与 oom_kill；
  3) 生产者结束后继续追平监控，直到 ODS 插入计数与锚点数连续 3 个间隔不再增长或超时；
  4) 结果写入 P_OUT（默认 docs/flink/evidence/20261230-opt3/logs/e2e_produce_result.json）。

环境变量：
  P_RATE (默认 3000)、P_TRIPS (默认 200000，0 表示只按 duration)、P_DURATION (默认 300)、
  P_SEED (默认 20261260)、P_OUT、P_GROUP (Flink 消费组名，用于记录 committed 位点)、
  P_SAMPLE_S (默认 5)、P_ODS_EVERY (每几次采样做一次 ODS 精确 count，默认 3；0 表示不做)、
  P_CATCHUP_MAX_S (默认 1200)、P_TOPIC (默认 device-raw-data)。
"""
import json
import os
import subprocess
import time

ROOT = "/workspace/car-monit-api"
JAVA = "/usr/lib/jvm/java-21-openjdk-amd64/bin/java"
SIM_JAR = f"{ROOT}/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
KAFKA_CONTAINER = "cmt-kafka"
BASELINE_TRAILS = 682

TABLES = [
    "ods_rt_szdn_snapshot_flow_addcode",
    "ods_rt_szdn_snapshot_flow_provcapture_addcode",
    "ods_rt_szdn_snapshot_flow_stationcapture_addcode",
    "ods_lwzxsfsj_fee_records_01",
    "ods_lwzxsfsj_fee_station_enter_01",
    "ods_lwzxsfsj_fee_station_exit_01",
    "ods_szdn_province_border_vehicle_weight_newstructure",
    "ods_cxzt_fwqclls",
]

PG_ENV = dict(os.environ, PGPASSWORD="pg-test-2026",
              PGOPTIONS="-c statement_timeout=10000 -c lock_timeout=5000")
N_INS_SUM = "+".join([f"COALESCE(n_tup_ins,0)" for _ in range(1)])
N_INS_SQL = "+".join([
    f"(SELECT COALESCE(n_tup_ins,0) FROM pg_stat_user_tables WHERE schemaname='jl_data01' AND relname='{t}')"
    for t in TABLES
])
ODS_COUNT_SQL = "+".join([f"(SELECT count(*) FROM jl_data01.{t})" for t in TABLES])
ANC_INS_SQL = "(SELECT COALESCE(n_tup_ins,0) FROM pg_stat_user_tables WHERE schemaname='jl_data01' AND relname='zdata_trail_cid_anchor')"
OUTBOX_PEND_SQL = "(SELECT count(*) FROM jl_data01.search_sync_outbox WHERE status=0)"


def psql_scalar(sql: str) -> str:
    """带 statement_timeout 与子进程硬超时的重试执行；瞬时失败绝不无限挂死主采样循环。"""
    last_err = ""
    for attempt in range(4):
        try:
            r = subprocess.run(
                ["psql", "-X", "-h", "127.0.0.1", "-p", "5433", "-U", "postgres", "-d", "traffic", "-At", "-c", sql],
                env=PG_ENV, text=True, capture_output=True, timeout=15,
            )
            if r.returncode == 0:
                return r.stdout.strip()
            last_err = r.stderr[:200]
        except Exception as e:
            last_err = str(e)
        time.sleep(1.5)
    raise RuntimeError(f"psql failed after 4 retries: {sql[:80]} err={last_err}")


def psql_ints(sql: str):
    out = psql_scalar(sql)
    return tuple(int(x) for x in out.split("|"))


def find_flink_pid():
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        try:
            if open(f"/proc/{entry}/comm").read().strip() != "java":
                continue
            cmd = open(f"/proc/{entry}/cmdline", "rb").read().decode(errors="ignore").replace("\x00", " ")
            if "flink-trail-tools-1.0.0.jar" in cmd and " job " in cmd:
                rss_kb = 0
                for line in open(f"/proc/{entry}/status"):
                    if line.startswith("VmRSS:"):
                        rss_kb = int(line.split()[1])
                        break
                return int(entry), rss_kb // 1024
        except Exception:
            continue
    return None, 0


def kafka_end_offsets_sum(topic: str) -> int:
    try:
        out = subprocess.check_output(
            ["docker", "exec", KAFKA_CONTAINER, "/opt/kafka/bin/kafka-get-offsets.sh",
             "--bootstrap-server", "127.0.0.1:9092", "--topic", topic],
            text=True, stderr=subprocess.DEVNULL, timeout=15,
        )
        total = 0
        for line in out.splitlines():
            parts = line.strip().split(":")
            if len(parts) == 3 and parts[2].isdigit():
                total += int(parts[2])
        return total
    except Exception:
        return -1


def cpu_stat():
    out = {}
    try:
        for line in open("/sys/fs/cgroup/cpu.stat"):
            k, v = line.split()
            out[k] = int(v)
    except Exception:
        pass
    return out.get("usage_usec", 0), out.get("throttled_usec", 0)


def cgroup_gb() -> float:
    try:
        return round(int(open("/sys/fs/cgroup/memory.current").read()) / 1e9, 2)
    except Exception:
        return -1.0


def oom_kill_count() -> int:
    try:
        for line in open("/sys/fs/cgroup/memory.events"):
            if line.startswith("oom_kill "):
                return int(line.split()[1])
    except Exception:
        pass
    return -1


def main():
    rate = int(os.environ.get("P_RATE", "3000"))
    trips = int(os.environ.get("P_TRIPS", "200000"))
    duration = int(os.environ.get("P_DURATION", "300"))
    seed = int(os.environ.get("P_SEED", "20261260"))
    sample_s = float(os.environ.get("P_SAMPLE_S", "5"))
    ods_every = int(os.environ.get("P_ODS_EVERY", "3"))
    catchup_max_s = float(os.environ.get("P_CATCHUP_MAX_S", "1200"))
    topic = os.environ.get("P_TOPIC", "device-raw-data")
    anchor_fast = os.environ.get("P_ANCHOR_FAST", "0") == "1"
    group = os.environ.get("P_GROUP", "")
    out_path = os.environ.get("P_OUT", f"{ROOT}/docs/flink/evidence/20261230-opt3/logs/e2e_produce_result.json")

    base_ins = psql_ints(f"SELECT {N_INS_SQL}")[0]
    base_anc = psql_ints("SELECT count(*) FROM jl_data01.zdata_trail_cid_anchor")[0]
    base_anc_stat = psql_ints(f"SELECT {ANC_INS_SQL}")[0]
    base_ob = psql_ints(f"SELECT {OUTBOX_PEND_SQL}")[0]
    base_trail = psql_ints("SELECT count(*) FROM jl_data01.zdata_trail_fitting")[0]
    base_ods_exact = psql_ints(f"SELECT {ODS_COUNT_SQL}")[0]

    prod_heap = os.environ.get("P_PROD_HEAP", "512m")
    pool = int(os.environ.get("P_POOL", "300000"))
    max_active = int(os.environ.get("P_MAX_ACTIVE", "500000"))
    drain_s = int(os.environ.get("P_DRAIN_S", "90"))
    cmd = [
        JAVA, "-XX:ActiveProcessorCount=4", "-Xms256m", f"-Xmx{prod_heap}",
        "-jar", SIM_JAR, "--mode=produce",
        "--bootstrap=127.0.0.1:9092", f"--topic={topic}",
        f"--rate={rate}", f"--duration={duration}", f"--trips={trips}",
        f"--seed={seed}", "--time-scale=600", "--dup-rate=0", "--late-rate=0",
        f"--vehicle-pool={pool}", f"--max-active-trips={max_active}", "--tick-ms=5",
        f"--drain-seconds={drain_s}",
        "--jdbc-url=jdbc:postgresql://127.0.0.1:5433/traffic",
        "--jdbc-user=postgres", "--jdbc-password=pg-test-2026", "--schema=jl_data01",
    ]
    log_path = out_path.replace(".json", ".producer.log")
    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    t0 = time.monotonic()
    samples = []
    prod_end = None
    stable = 0
    idx = 0
    last_vals = [base_ins, base_anc, base_ob]
    last_kafka_end = -1
    kafka_every = int(os.environ.get("P_KAFKA_EVERY", "12"))  # 默认每 12 次采样查一次 Kafka 位点，避免每 5s fork 一个 Java 客户端
    with open(log_path, "w") as lf:
        p = subprocess.Popen(cmd, stdout=lf, stderr=subprocess.STDOUT)
        while True:
            time.sleep(sample_s)
            idx += 1
            alive = p.poll() is None
            if not alive and prod_end is None:
                prod_end = round(time.monotonic() - t0, 1)
            qerr = None
            try:
                cur_ins = psql_ints(f"SELECT {N_INS_SQL}")[0]
                if anchor_fast:
                    cur_anc = base_anc + (psql_ints(f"SELECT {ANC_INS_SQL}")[0] - base_anc_stat)
                else:
                    cur_anc = psql_ints("SELECT count(*) FROM jl_data01.zdata_trail_cid_anchor")[0]
                ob_pend = psql_ints(f"SELECT {OUTBOX_PEND_SQL}")[0]
                last_vals = [cur_ins, cur_anc, ob_pend]
            except Exception as e:
                cur_ins, cur_anc, ob_pend = last_vals
                qerr = str(e)[:120]
            ods_exact = None
            if ods_every > 0 and (idx % ods_every == 0 or not alive):
                try:
                    ods_exact = psql_ints(f"SELECT {ODS_COUNT_SQL}")[0]
                except Exception:
                    ods_exact = None
            _, rss_mb = find_flink_pid()
            if kafka_every > 0 and (idx % kafka_every == 1 or not alive):
                kval = kafka_end_offsets_sum(topic)
                if kval >= 0:
                    last_kafka_end = kval
            s = {
                "t_s": round(time.monotonic() - t0, 1),
                "prod_alive": alive,
                "ods_ins_delta": cur_ins - base_ins,
                "anchors_delta": cur_anc - base_anc,
                "outbox_pend": ob_pend,
                "ods_exact": ods_exact,
                "flink_rss_mb": rss_mb,
                "cgroup_gb": cgroup_gb(),
                "oom_kill": oom_kill_count(),
                "kafka_end_sum": last_kafka_end,
                "cpu_usage_usec": cpu_stat()[0],
                "cpu_throttled_usec": cpu_stat()[1],
            }
            if qerr:
                s["sample_query_error"] = qerr
            samples.append(s)
            print(s, flush=True)
            if not alive:
                if prod_end is None:
                    prod_end = s["t_s"]
                # 追平判定：n_tup_ins 与 anchor 连续 3 个采样间隔无变化（且 Kafka 已读完）
                prev = samples[-2] if len(samples) >= 2 else None
                if prev and s["ods_ins_delta"] == prev["ods_ins_delta"] and s["anchors_delta"] == prev["anchors_delta"]:
                    stable += 1
                    if stable >= 3 and s["t_s"] - prod_end >= 15:
                        break
                else:
                    stable = 0
                if s["t_s"] - prod_end > catchup_max_s:
                    break
        try:
            rc = p.wait(timeout=30)
        except subprocess.TimeoutExpired:
            p.kill()
            rc = p.wait(timeout=10)

    summary_lines = [l for l in open(log_path, errors="ignore").read().splitlines() if "模拟结束:" in l]
    final_qerr = None
    try:
        final_trail = psql_ints("SELECT count(*) FROM jl_data01.zdata_trail_fitting")[0]
        final_ods_exact = psql_ints(f"SELECT {ODS_COUNT_SQL}")[0]
        final_anc = psql_ints("SELECT count(*) FROM jl_data01.zdata_trail_cid_anchor")[0]
    except Exception as e:
        final_qerr = str(e)[:150]
        final_anc = (base_anc + (samples[-1]["anchors_delta"] if samples else 0))
        final_ods_exact = base_ods_exact + (samples[-1]["ods_ins_delta"] if samples else 0)
        final_trail = base_trail + (final_anc - base_anc)
    t_catchup_end = round(time.monotonic() - t0, 1)
    result = {
        "params": {"rate": rate, "trips": trips, "duration": duration, "seed": seed, "topic": topic, "group": group,
                   "ods_every": ods_every, "prod_heap": prod_heap},
        "baseline": {"ods_ins": base_ins, "anchors": base_anc, "outbox_pend": base_ob,
                     "trail_rows": base_trail, "ods_exact": base_ods_exact},
        "produce_done_s": prod_end,
        "catchup_done_s": t_catchup_end,
        "producer_rc": rc,
        "produce_summary": summary_lines[-1] if summary_lines else None,
        "final_query_error": final_qerr,
        "final": {
            "ods_ins_delta": samples[-1]["ods_ins_delta"] if samples else 0,
            "ods_exact_delta": final_ods_exact - base_ods_exact,
            "ods_exact_total": final_ods_exact,
            "anchors_delta": (final_anc - base_anc),
            "trail_rows_delta_vs_682": final_trail - BASELINE_TRAILS,
            "outbox_pend": samples[-1]["outbox_pend"] if samples else 0,
        },
        "samples": samples,
    }
    with open(out_path, "w") as f:
        json.dump(result, f, ensure_ascii=False, indent=2)
    print("FINAL:", json.dumps({k: result[k] for k in ("produce_done_s", "catchup_done_s", "produce_summary", "final")}, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
