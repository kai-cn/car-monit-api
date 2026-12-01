#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成车辆轨迹测试流水（legacy 信封或 standard 事件），事件时间全部落在过去。"""
import argparse
import json
import random
import sys
from datetime import datetime, timedelta, timezone

CST = timezone(timedelta(hours=8))
TIME_FMT = "%Y-%m-%d %H:%M:%S"
ISO_FMT = "%Y-%m-%dT%H:%M:%S.000+08:00"


def build_journey(index, start, late_ratio, fmt, run_token):
    plate = "赣A%05d" % (index % 100000)
    t0 = start - timedelta(minutes=index)
    enter = {"bigId": "E-%s-%s" % (plate, run_token), "entime": t0.strftime(TIME_FMT),
             "vehicleid": plate, "entollstationid": "T001", "entollstationname": "测试收费站",
             "enaxlecount": 2, "enweight": 3500, "vehicleclass": "1", "vehicletype": "11"}
    gantry = {"big_id": "G1-%s-%s" % (plate, run_token), "platenumber": plate,
              "snapshottime": (t0 + timedelta(minutes=10)).strftime(TIME_FMT),
              "deviceip": "36.1.1.1", "gantrycode": "G001"}
    fee = {"big_id": "F1-%s-%s" % (plate, run_token), "vehicleplate": plate,
           "transtime": (t0 + timedelta(minutes=20)).strftime(TIME_FMT),
           "gantryid": "G002", "fee": 12.5}
    exit_ = {"bigId": "X1-%s-%s" % (plate, run_token),
             "extime": (t0 + timedelta(minutes=60)).strftime(TIME_FMT),
             "exvehicleid": plate, "extollstationid": "T001", "extollstationname": "测试收费站",
             "exweight": 3600, "exvehicleclass": 1, "exvehicletype": 11,
             "enaxlecount": 2, "enweight": 3500, "entollstationid": "T001"}
    late = {"big_id": "G2-%s-%s" % (plate, run_token), "platenumber": plate,
            "snapshottime": (t0 + timedelta(minutes=30)).strftime(TIME_FMT),
            "deviceip": "36.1.1.1", "gantrycode": "G001"}
    seq = [("FeeStationEnter", enter, t0),
           ("GantryCapture", gantry, t0 + timedelta(minutes=10)),
           ("FeeRecord", fee, t0 + timedelta(minutes=20)),
           ("FeeStationExit", exit_, t0 + timedelta(minutes=60))]
    if random.random() < late_ratio:
        seq.append(("GantryCapture", late, t0 + timedelta(minutes=30)))
    for state_type, data, event_time in seq:
        if fmt == "standard":
            if state_type == "GantryCapture":
                location = "gantryip:" + data["deviceip"]
            elif state_type == "FeeRecord":
                location = "gantry:" + data["gantryid"]
            elif state_type == "FeeStationEnter":
                location = "station:" + data["entollstationid"]
            else:
                location = "station:" + data["extollstationid"]
            point_uuid = data.get("big_id") or data.get("bigId")
            yield json.dumps({"schemaVersion": 1,
                              "eventId": "LOADTEST:%s:%s" % (state_type, point_uuid),
                              "pointUuid": point_uuid, "stateType": state_type,
                              "sourceSystem": "LOADTEST", "sourceKey": point_uuid,
                              "plateRaw": plate,
                              "captureTime": event_time.strftime(ISO_FMT),
                              "locationCode": location, "payload": data},
                             ensure_ascii=False)
        else:
            yield json.dumps({"operationType": "INSERT", "data": data}, ensure_ascii=False)


def iter_events(count, journeys=0, start=None, late_ratio=0.05, fmt="legacy", seed=7, run_token=None):
    random.seed(seed)
    if start is None:
        start = datetime.now(CST) - timedelta(hours=2)
    if not run_token:
        run_token = start.strftime("%Y%m%d%H%M%S")
    emitted = 0
    index = 0
    while emitted < count:
        for line in build_journey(index, start, late_ratio, fmt, run_token):
            if emitted >= count:
                return
            emitted += 1
            yield line
        index += 1


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--count", type=int, default=1000)
    parser.add_argument("--journeys", type=int, default=0)
    parser.add_argument("--start", default="")
    parser.add_argument("--late-ratio", type=float, default=0.05)
    parser.add_argument("--format", choices=["legacy", "standard"], default="legacy")
    parser.add_argument("--seed", type=int, default=7)
    parser.add_argument("--run-token", default="", help="批次令牌，缺省按起始时间生成")
    parser.add_argument("--out", default="")
    args = parser.parse_args()
    start = None
    if args.start:
        start = datetime.strptime(args.start, TIME_FMT).replace(tzinfo=CST)
    out = open(args.out, "w", encoding="utf-8") if args.out else sys.stdout
    try:
        for line in iter_events(args.count, args.journeys, start, args.late_ratio,
                                args.format, args.seed, args.run_token or None):
            out.write(line + "\n")
    finally:
        if args.out:
            out.close()


if __name__ == "__main__":
    main()
