#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""车辆轨迹 Flink 压测：生产事件 -> 查询 version 表点增量/Redis/latest。"""
import argparse, json, os, sys, time
from datetime import datetime, timedelta, timezone

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen_trail_events import iter_events

CST = timezone(timedelta(hours=8))
SQL_TIME = "%Y-%m-%d %H:%M:%S"


def plate_of(line):
    obj = json.loads(line)
    if "data" in obj:
        d = obj["data"]
        for k in ("vehicleid", "platenumber", "vehicleplate", "exvehicleid", "envehicleid"):
            if d.get(k):
                return d[k]
        return "unknown"
    return obj.get("plateRaw", "unknown")


def ensure_topic(topic, bootstrap, partitions, replication):
    from kafka.admin import KafkaAdminClient, NewTopic
    from kafka.errors import TopicAlreadyExistsError
    admin = KafkaAdminClient(bootstrap_servers=bootstrap, client_id="trail-load-test")
    try:
        admin.create_topics([NewTopic(name=topic, num_partitions=partitions, replication_factor=replication)])
    except TopicAlreadyExistsError:
        pass
    finally:
        admin.close()


def produce(topic, bootstrap, count, rate, fmt, late_ratio, seed):
    from kafka import KafkaProducer
    producer = KafkaProducer(bootstrap_servers=bootstrap, acks="all", linger_ms=10, retries=5,
                             max_in_flight_requests_per_connection=5)
    started = time.time()
    sent = 0
    try:
        for line in iter_events(count, 0, None, late_ratio, fmt, seed):
            producer.send(topic, key=plate_of(line).encode("utf-8"), value=line.encode("utf-8"))
            sent += 1
            if sent % 5000 == 0:
                producer.flush()
            if rate > 0:
                target = started + sent / rate
                if time.time() < target:
                    time.sleep(target - time.time())
        producer.flush()
    finally:
        producer.close()
    return sent, started, time.time()


def query_processed(conn_info, since):
    import psycopg2
    with psycopg2.connect(host=conn_info[0], port=conn_info[1], dbname=conn_info[2],
                          user=conn_info[3], password=conn_info[4]) as conn:
        with conn.cursor() as cur:
            cur.execute(
                "SELECT COALESCE(SUM(GREATEST(delta,0)),0), COUNT(DISTINCT trajectory_id) FROM ("
                " SELECT trajectory_id, point_count - LAG(point_count,1,0) OVER ("
                " PARTITION BY trajectory_id ORDER BY version_no) delta"
                " FROM jl_data01.zdata_trail_fitting_version WHERE created_at >= %s) t", (since,))
            return cur.fetchone()


def count_latest(conn_info):
    import psycopg2
    with psycopg2.connect(host=conn_info[0], port=conn_info[1], dbname=conn_info[2],
                          user=conn_info[3], password=conn_info[4]) as conn:
        with conn.cursor() as cur:
            cur.execute("SELECT count(*) FROM jl_data01.zdata_trail_fitting")
            return cur.fetchone()[0]


def count_outbox(conn_info):
    import psycopg2
    with psycopg2.connect(host=conn_info[0], port=conn_info[1], dbname=conn_info[2],
                          user=conn_info[3], password=conn_info[4]) as conn:
        with conn.cursor() as cur:
            cur.execute("SELECT count(*) FROM jl_data01.search_sync_outbox")
            return cur.fetchone()[0]


def redis_keys(uri):
    import redis
    r = redis.Redis.from_url(uri)
    return sum(1 for _ in r.scan_iter(match="trail:realtime:*", count=1000))


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--count", type=int, default=10000)
    p.add_argument("--topic", default="device-raw-data")
    p.add_argument("--kafka", default="127.0.0.1:9092")
    p.add_argument("--rate", type=int, default=0)
    p.add_argument("--timeout", type=int, default=300)
    p.add_argument("--settle", type=int, default=5)
    p.add_argument("--format", choices=["legacy", "standard"], default="legacy")
    p.add_argument("--late-ratio", type=float, default=0.0)
    p.add_argument("--seed", type=int, default=7)
    p.add_argument("--partitions", type=int, default=4)
    p.add_argument("--replication", type=int, default=1)
    p.add_argument("--jdbc-host", default=os.getenv("E2E_DB_HOST", "127.0.0.1"))
    p.add_argument("--jdbc-port", type=int, default=int(os.getenv("E2E_DB_PORT", "5432")))
    p.add_argument("--jdbc-db", default=os.getenv("E2E_DB_NAME", "car_monit_test"))
    p.add_argument("--db-user", default=os.getenv("E2E_DB_USER", "car_monit"))
    p.add_argument("--db-pass", default=os.getenv("E2E_DB_PASS", "car_monit"))
    p.add_argument("--redis", default=os.getenv("E2E_REDIS", "redis://127.0.0.1:6379/0"))
    args = p.parse_args()

    run_start = datetime.now(CST).strftime(SQL_TIME)
    ensure_topic(args.topic, args.kafka, args.partitions, args.replication)
    print("开始压测: topic=%s count=%d" % (args.topic, args.count), flush=True)
    sent, started, finished = produce(args.topic, args.kafka, args.count, args.rate,
                                      args.format, args.late_ratio, args.seed)
    print("生产: %d 条, %.1f events/s" % (sent, sent / max(0.001, finished - started)), flush=True)
    conn_info = (args.jdbc_host, args.jdbc_port, args.jdbc_db, args.db_user, args.db_pass)
    deadline = time.time() + args.timeout
    processed = 0
    trails = 0
    time.sleep(args.settle)
    while time.time() < deadline:
        processed, trails = query_processed(conn_info, run_start)
        processed = int(processed or 0)
        if processed >= sent:
            break
        print("  已处理 %d/%d" % (processed, sent), flush=True)
        time.sleep(2)
    # 事件处理完成后等待空闲关闭触发最终版本与 outbox，避免把“尚未关单”误判为数据缺失。
    trails = int(trails or 0)
    outbox = 0
    close_deadline = time.time() + 30
    while time.time() < close_deadline:
        outbox = count_outbox(conn_info)
        if outbox >= trails:
            break
        time.sleep(2)
    elapsed = max(0.001, time.time() - started)
    print("-" * 60)
    print("生产事件数        : %d" % sent)
    print("已处理轨迹点      : %d" % processed)
    print("处理吞吐          : %.1f points/s" % (processed / elapsed))
    print("轨迹数            : %d" % trails)
    print("Redis key         : %d" % redis_keys(args.redis))
    print("latest 行数       : %d" % count_latest(conn_info))
    print("outbox 行数       : %d" % outbox)
    print("-" * 60)
    if processed < sent:
        print("FAIL")
        sys.exit(1)
    if outbox < trails:
        print("WARN 仍有 %d 条轨迹未关闭（未写 outbox）" % (trails - outbox))
    print("PASS")


if __name__ == "__main__":
    main()
