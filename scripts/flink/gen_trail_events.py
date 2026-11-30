#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成车辆轨迹 Flink 作业的测试流水（默认旧信封格式，兼容現网 Kafka）。

示例：
  # 生成 10 万条到文件
  python3 scripts/flink/gen_trail_events.py --count 100000 --journeys 25000 \
      --out /tmp/trail-events.jsonl

  # 直接通过 kafka-console-producer 发送
  python3 scripts/flink/gen_trail_events.py --count 100000 --journeys 25000 \
      | kafka-console-producer.sh --bootstrap-server 127.0.0.1:9092 \
          --topic device-raw-data

每条流水包含 4 个点：入口 -> 门架 -> 卡口收费 -> 出口；`--late-ratio` 会额外
在出口后补发一个时间更早的门架点，用于验证 60 秒乱序 pending 队列。
"""
import argparse
import json
import random
import sys
from datetime import datetime, timedelta, timezone

CST = timezone(timedelta(hours=8))
TIME_FMT = "%Y-%m-%d %H:%M:%S"
ISO_FMT = "%Y-%m-%dT%H:%M:%S.000+08:00"


def _fmt(dt, fmt=TIME_FMT):
    return dt.strftime(fmt)


def build_journey(index, start, late_ratio, fmt):
    plate = "赣A%05d" % (index % 100000)
    # 向过去展开，避免大规模压测时出现未来时间（会被 FutureCaptureTime 校验拦截）
    t0 = start - timedelta(minutes=index)
    enter = {
        "bigId": "E-%s" % plate,
        "entime": _fmt(t0),
        "vehicleid": plate,
        "entollstationid": "T001",
        "entollstationname": "测试收费站",
        "enaxlecount": 2,
        "enweight": 3500,
        "vehicleclass": "1",
        "vehicletype": "11",
    }
    gantry = {
        "big_id": "G1-%s" % plate,
        "platenumber": plate,
        "snapshottime": _fmt(t0 + timedelta(minutes=10)),
        "deviceip": "36.1.1.1",
        "gantrycode": "G001",
    }
    fee = {
        "big_id": "F1-%s" % plate,
        "vehicleplate": plate,
        "transtime": _fmt(t0 + timedelta(minutes=20)),
        "gantryid": "G002",
        "fee": 12.5,
    }
    exit_ = {
        "bigId": "X1-%s" % plate,
        "extime": _fmt(t0 + timedelta(minutes=60)),
        "exvehicleid": plate,
        "extollstationid": "T001",
        "extollstationname": "测试收费站",
        "exweight": 3600,
        "exvehicleclass": 1,
        "exvehicletype": 11,
        "enaxlecount": 2,
        "enweight": 3500,
        "entollstationid": "T001",
    }
    late_gantry = {
        "big_id": "G2-%s" % plate,
        "platenumber": plate,
        "snapshottime": _fmt(t0 + timedelta(minutes=30)),
        "deviceip": "36.1.1.1",
        "gantrycode": "G001",
    }

    state_map = [
        ("FeeStationEnter", enter, t0),
        ("GantryCapture", gantry, t0 + timedelta(minutes=10)),
        ("FeeRecord", fee, t0 + timedelta(minutes=20)),
        ("FeeStationExit", exit_, t0 + timedelta(minutes=60)),
    ]
    if random.random() < late_ratio:
        state_map.append(("GantryCapture", late_gantry, t0 + timedelta(minutes=30)))

    for state_type, data, event_time in state_map:
        if fmt == "standard":
            yield json.dumps({
                "schemaVersion": 1,
                "eventId": "%s:%s:%s" % ("LOADTEST", state_type, data.get("big_id") or data.get("bigId")),
                "pointUuid": data.get("big_id") or data.get("bigId"),
                "stateType": state_type,
                "sourceSystem": "LOADTEST",
                "sourceKey": data.get("big_id") or data.get("bigId"),
                "plateRaw": plate,
                "captureTime": _fmt(event_time, ISO_FMT),
                "locationCode": data.get("deviceip") and ("gantryip:" + data["deviceip"])
                        or ("station:" + data.get("entollstationid", "T001")),
                "payload": data,
            }, ensure_ascii=False)
        else:
            yield json.dumps({"operationType": "INSERT", "data": data}, ensure_ascii=False)


def iter_events(count, journeys, start=None, late_ratio=0.05, fmt="legacy", seed=7):
    """按 journey 展开事件，最多输出 count 条（不足一轮时截断）。"""
    random.seed(seed)
    if start is None:
        start = datetime.now(CST) - timedelta(hours=2)
    emitted = 0
    index = 0
    while emitted < count:
        for line in build_journey(index, start, late_ratio, fmt):
            if emitted >= count:
                return
            emitted += 1
            yield line
        index += 1


def main():
    parser = argparse.ArgumentParser(description="生成车辆轨迹 Flink 测试流水")
    parser.add_argument("--count", type=int, default=1000, help="总事件数（默认 1000）")
    parser.add_argument("--journeys", type=int, default=0,
                        help="车牌/journey 数量；0 表示按 count 自动扩展")
    parser.add_argument("--start", default="", help="起始时间，如 '2026-11-30 20:00:00'")
    parser.add_argument("--late-ratio", type=float, default=0.05,
                        help="补发迟到门架点的比例（默认 0.05）")
    parser.add_argument("--format", choices=["legacy", "standard"], default="legacy",
                        help="消息契约：legacy=旧信封，standard=标准事件")
    parser.add_argument("--seed", type=int, default=7)
    parser.add_argument("--out", default="", help="输出文件；为空写 stdout")
    args = parser.parse_args()

    start = None
    if args.start:
        start = datetime.strptime(args.start, TIME_FMT).replace(tzinfo=CST)

    out = open(args.out, "w", encoding="utf-8") if args.out else sys.stdout
    try:
        for line in iter_events(args.count, args.journeys, start, args.late_ratio,
                                args.format, args.seed):
            out.write(line)
            out.write("\n")
    finally:
        if args.out:
            out.close()


if __name__ == "__main__":
    main()
