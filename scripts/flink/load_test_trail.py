#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""车辆轨迹 Flink 作业压测脚本。

前置条件：
  pip3 install kafka-python psycopg2-binary redis
  已启动 Kafka、Redis、PostgreSQL（GaussDB 兼容），且 Flink 作业正在运行并消费 --topic。

示例：
  python3 scripts/flink/load_test_trail.py --count 100000 --topic device-raw-data
  python3 scripts/flink/load_test_trail.py --count 10000 --rate 500 --timeout 300
  python3 scripts/flink/load_test_trail.py --generate-only --count 100000 --out /tmp/e.jsonl

指标：
  - 生产吞吐：produced / produce_seconds
  - 处理吞吐：version 表点增量 / 从开始生产到追平的耗时
  - 轨迹数、Redis 实时 key 数、latest 表行数
"""
import argparse
import json
import os
import sys
import time
from datetime import datetime, timedelta, timezone

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen_trail_events import iter_events  # noqa: E402

CST = timezone(timedelta(hours=8))
SQL_TIME = "%Y-%m-%d %H:%M:%S"


def plate_of(line):
    obj = json.loads(line)
    if "data" in obj:
        data = obj["data"]
        for key in ("vehicleid", "platenumber", "vehicleplate", "exvehicleid", "envehicleid"):
            if data.get(key):
                return data[key]
        return "unknown"
    return obj.get("plateRaw", "unknown")


def ensure_topic(topic, bootstrap, partitions, replication):
    from kafka.admin import KafkaAdminClient, NewTopic
    from kafka.errors import TopicAlreadyExistsError
    admin = KafkaAdminClient(bootstrap_servers=bootstrap, client_id="trail-load-test")
    try:
        admin.create_topics(
            [NewTopic(name=topic, num_partitions=partitions, replication_factor=replication)],
            validate_only=False,
        )
        print("  已创建 Topic: %s (partitions=%d, replication=%d)"
              % (topic, partitions, replication), flush=True)
    except TopicAlreadyExistsError:
        pass
    except Exception as e:
        if "TopicAlreadyExists" not in type(e).__name__:
            raise
    finally:
        admin.close()


def produce(topic, bootstrap, count, rate, fmt, late_ratio, seed):
    from kafka import KafkaProducer

    producer = KafkaProducer(
        bootstrap_servers=bootstrap,
        acks="all",
        linger_ms=10,
        retries=5,
        max_in_flight_requests_per_connection=5,
    )
    started = time.time()
    last_rate_tick = started
    sent = 0
    batch = []
    try:
        for line in iter_events(count, 0, None, late_ratio, fmt, seed):
            producer.send(topic, key=plate_of(line).encode("utf-8"), value=line.encode("utf-8"))
            sent += 1
            batch.append(sent)
            if len(batch) >= 5000:
                producer.flush()
                batch.clear()
            if rate > 0:
                expected = sent / rate
                actual = time.time() - started
                if actual < expected:
                    time.sleep(expected - actual)
            if sent % 20000 == 0:
                now = time.time()
                print("  produced %d (%.0f/s)" % (sent, sent / max(0.001, now - started)),
                      flush=True)
                last_rate_tick = now
        producer.flush()
    finally:
        producer.close()
    finished = time.time()
    print("  首批发送完成: %d 条, 用时 %.2fs" % (sent, finished - started), flush=True)
    return sent, started, finished


def query_processed(dsn, user, password, since):
    import psycopg2
    with psycopg2.connect(host=dsn[0], port=dsn[1], dbname=dsn[2], user=user, password=password) as conn:
        with conn.cursor() as cur:
            cur.execute(
                "SELECT COALESCE(SUM(GREATEST(delta, 0)), 0), COUNT(DISTINCT trajectory_id) FROM ("
                "  SELECT trajectory_id,"
                "         point_count - LAG(point_count, 1, 0) OVER ("
                "             PARTITION BY trajectory_id ORDER BY version_no) AS delta"
                "  FROM jl_data01.zdata_trail_fitting_version"
                "  WHERE created_at >= %s"
                ") t", (since,))
            return cur.fetchone()


def query_latest(dsn, user, password):
    import psycopg2
    with psycopg2.connect(host=dsn[0], port=dsn[1], dbname=dsn[2], user=user, password=password) as conn:
        with conn.cursor() as cur:
            cur.execute("SELECT count(*) FROM jl_data01.zdata_trail_fitting")
            return cur.fetchone()[0]


def count_redis_keys(redis_uri):
    import redis
    client = redis.Redis.from_url(redis_uri)
    count = 0
    for _ in client.scan_iter(match="trail:realtime:*", count=1000):
        count += 1
    return count


def main():
    parser = argparse.ArgumentParser(description="车辆轨迹 Flink 压测")
    parser.add_argument("--count", type=int, default=10000, help="总事件数")
    parser.add_argument("--topic", default="device-raw-data")
    parser.add_argument("--kafka", default="127.0.0.1:9092")
    parser.add_argument("--rate", type=int, default=0, help="生产速率 event/s，0=不限速")
    parser.add_argument("--partitions", type=int, default=4)
    parser.add_argument("--replication", type=int, default=1)
    parser.add_argument("--timeout", type=int, default=300, help="等待处理追平的秒数")
    parser.add_argument("--settle", type=int, default=5, help="首次查询前等待秒数")
    parser.add_argument("--format", choices=["legacy", "standard"], default="legacy")
    parser.add_argument("--late-ratio", type=float, default=0.0)
    parser.add_argument("--seed", type=int, default=7)
    parser.add_argument("--jdbc-host", default=os.getenv("E2E_DB_HOST", "127.0.0.1"))
    parser.add_argument("--jdbc-port", type=int, default=int(os.getenv("E2E_DB_PORT", "5432")))
    parser.add_argument("--jdbc-db", default=os.getenv("E2E_DB_NAME", "car_monit_test"))
    parser.add_argument("--db-user", default=os.getenv("E2E_DB_USER", "car_monit"))
    parser.add_argument("--db-pass", default=os.getenv("E2E_DB_PASS", "car_monit"))
    parser.add_argument("--redis", default=os.getenv("E2E_REDIS", "redis://127.0.0.1:6379/0"))
    parser.add_argument("--generate-only", action="store_true")
    parser.add_argument("--out", default="")
    args = parser.parse_args()

    run_start = datetime.now(CST).strftime(SQL_TIME)
    if args.generate_only:
        out = open(args.out, "w", encoding="utf-8") if args.out else sys.stdout
        try:
            for line in iter_events(args.count, 0, None, args.late_ratio, args.format, args.seed):
                out.write(line)
                out.write("\n")
        finally:
            if args.out:
                out.close()
        return

    print("开始压测: topic=%s count=%d rate=%s" % (args.topic, args.count, args.rate or "unlimited"))
    ensure_topic(args.topic, args.kafka, args.partitions, args.replication)
    sent, started, finished = produce(args.topic, args.kafka, args.count, args.rate,
                                      args.format, args.late_ratio, args.seed)
    produce_seconds = max(0.001, finished - started)
    print("生产吞吐: %.1f events/s" % (sent / produce_seconds), flush=True)

    dsn = (args.jdbc_host, args.jdbc_port, args.jdbc_db)
    deadline = time.time() + args.timeout
    processed = 0
    trails = 0
    last_print = 0
    time.sleep(args.settle)
    while time.time() < deadline:
        processed, trails = query_processed(dsn, args.db_user, args.db_pass, run_start)
        processed = int(processed or 0)
        trails = int(trails or 0)
        elapsed = time.time() - started
        if time.time() - last_print >= 5:
            print("  已处理 %d/%d points (%.1f/s), trails=%d, elapsed=%.1fs"
                  % (processed, sent, processed / max(0.001, elapsed), trails, elapsed), flush=True)
            last_print = time.time()
        if processed >= sent:
            break
        time.sleep(2)

    total_seconds = max(0.001, time.time() - started)
    latest = query_latest(dsn, args.db_user, args.db_pass)
    redis_keys = count_redis_keys(args.redis)

    print("-" * 60)
    print("生产事件数        : %d" % sent)
    print("生产耗时/吞吐      : %.2fs / %.1f events/s" % (produce_seconds, sent / produce_seconds))
    print("已处理轨迹点      : %d" % processed)
    print("处理耗时/吞吐      : %.2fs / %.1f points/s" % (total_seconds, processed / total_seconds))
    print("轨迹数(trajectory) : %d" % trails)
    print("Redis 实时轨迹 key : %d" % redis_keys)
    print("latest 表行数      : %d" % latest)
    print("处理延迟(粗略)     : %.2fs" % max(0.0, total_seconds - produce_seconds))
    print("-" * 60)

    if processed < sent:
        print("FAIL: %d 条事件在 %ds 内未全部处理（可能作业未运行、批量未 flush 或存在 DLQ）"
              % (sent - processed, args.timeout))
        sys.exit(1)
    print("PASS")


if __name__ == "__main__":
    main()
