#!/usr/bin/env python3
"""produce 模式最大吞吐压测：在独立 topic 上测量不同目标 trips/s 下的实际产出与 Kafka ACK。"""
import json, os, re, subprocess, time

JAR = "/workspace/car-monit-api/car-monit-flink/flink-trail-simulator/target/flink-trail-simulator-1.0.0.jar"
JAVA = "/usr/lib/jvm/java-21-openjdk-amd64/bin/java"
TOPIC = os.environ.get("BENCH_TOPIC", "device-raw-data-bench")
OUT = os.environ.get("BENCH_OUT", "/workspace/car-monit-api/docs/flink/evidence/20261230-opt3/logs/07_produce_throughput_bench.json")

results = []
for i, rate in enumerate([500, 1000, 2000, 4000]):
    dur = 15
    seed = 20270000 + rate
    log_path = f"/tmp/produce_bench_{rate}.log"
    cmd = [
        JAVA, "-XX:ActiveProcessorCount=4", "-Xms256m", "-Xmx512m",
        "-jar", JAR, "--mode=produce", "--bootstrap=127.0.0.1:9092", f"--topic={TOPIC}",
        f"--rate={rate}", f"--duration={dur}", f"--seed={seed}",
        "--time-scale=600", "--dup-rate=0", "--late-rate=0",
        "--vehicle-pool=300000", "--max-active-trips=500000", "--tick-ms=5", "--drain-seconds=30",
        "--jdbc-url=jdbc:postgresql://127.0.0.1:5433/traffic", "--jdbc-user=postgres", "--jdbc-password=pg-test-2026", "--schema=jl_data01",
    ]
    t0 = time.monotonic()
    cpu0 = os.sysconf("SC_CLK_TCK")
    with open(log_path, "w") as lf:
        p = subprocess.Popen(cmd, stdout=lf, stderr=subprocess.STDOUT)
        # 读取子进程 CPU 时间
        def cpu_sec(pid):
            s = open(f"/proc/{pid}/stat").read().split()
            return (int(s[13]) + int(s[14])) / float(cpu0)
        c0 = cpu_sec(p.pid)
        p.wait(timeout=180)
        c1 = cpu_sec(p.pid) if os.path.exists(f"/proc/{p.pid}/stat") else None
    wall = time.monotonic() - t0
    text = open(log_path).read()
    m = re.findall(r"模拟结束: trips=(\d+), 逻辑事件=(\d+), sentAck=(\d+), duplicatedAck=(\d+), failed=(\d+), 未投出\(迟到队列\)=(\d+), 剩余在途行程=(\d+), 冲突跳过=(\d+), 容量跳过=(\d+)", text)
    r = {"target_rate_trips_s": rate, "duration_s": dur, "wall_s": round(wall, 2), "rc": p.returncode, "log": log_path}
    if m:
        trips, ev, ack, dup, fail, late, active, skip_b, skip_c = [int(x) for x in m[-1]]
        r.update({"trips_created": trips, "logical_events": ev, "sent_ack": ack, "duplicated_ack": dup,
                  "failed": fail, "left_in_late_queue": late, "active_trips_left": active,
                  "skipped_busy": skip_b, "skipped_capacity": skip_c,
                  "wall_trips_per_s": round(trips / wall, 1), "ack_events_per_s": round(ack / wall, 1)})
    # 活跃生产阶段（5s 采样行）最大速率
    samples = re.findall(r"最近5s事件=(\d+)", text)
    if samples:
        r["max_5s_events_per_s"] = round(max(int(x) for x in samples) / 5.0, 1)
    results.append(r)
    print(json.dumps(r, ensure_ascii=False), flush=True)
    # 给 Kafka/磁盘一点喘息
    time.sleep(3)

with open(OUT, "w") as f:
    json.dump(results, f, ensure_ascii=False, indent=2)
