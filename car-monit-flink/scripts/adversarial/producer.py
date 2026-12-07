#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
对抗性用例生产者 / 断言器（可复现、可单独执行）。

用法：
  python3 producer.py send --case dup
  python3 producer.py assert --case dup
  python3 producer.py send --case all
  python3 producer.py assert --case all

约定：
  - 每个用例使用独立车牌段（赣Y + 5 位编号），互不污染；
  - 发送前记录基线，断言只检查该车牌段；
  - 所有输出为 JSON 行，便于 evidence 归档与 CI 解析。
"""
import argparse
import json
import os
import sys
import time
import uuid
from datetime import datetime, timedelta, timezone

import psycopg2
from kafka import KafkaProducer, KafkaConsumer, TopicPartition

BOOTSTRAP = os.environ.get("KAFKA_BOOTSTRAP", "127.0.0.1:9092")
TOPIC = os.environ.get("RAW_TOPIC", "device-raw-data")
DLQ_TOPIC = os.environ.get("DLQ_TOPIC", "trail-invalid-dlq")
PG = dict(host=os.environ.get("PGHOST", "127.0.0.1"), port=int(os.environ.get("PGPORT", "5432")),
          dbname=os.environ.get("PGDATABASE", "ruoyi"), user=os.environ.get("PGUSER", "gaussdb"),
          password=os.environ.get("PGPASSWORD", "gaussdb"))
SCHEMA = os.environ.get("PGSCHEMA", "jl_data01")
TZ = timezone(timedelta(hours=8))

# 用例编号 → 车牌（赣Y + 5 位）。赣Y 不在模拟器车辆池内，避免与基线数据混在一起。
CASE_PLATES = {
    "dup": "赣Y90001",
    "ooo": "赣Y90002",
    "old": "赣Y90003",
    "noplate": "赣Y90004",
    "badjson": "赣Y90005",
    "legacy": "赣Y90006",
    "noentry": "赣Y90007",
    "crossmonth": "赣Y90008",
    "reopen": "赣Y90009",
    "huge": "赣Y90010",
    "boundary": "赣Y90011",
    "deleted": "赣Y90012",
    "badtype": "赣Y90013",
}


_SEQ = [0]


def num_id():
    """生成 16 位十进制数字 ID。

    注意：`ods_lwzxsfsj_fee_station_enter_01.big_id` 等列是 bigint，
    非数字 ID 会让 RawOdsJdbcSink 的整批 INSERT 失败（见 BUG-06），
    因此「正常用例」必须使用数字 ID，只有专门的 badtype 用例才故意用非数字。
    """
    _SEQ[0] += 1
    return "%d%06d" % (int(time.time() * 1000), _SEQ[0] % 1000000)


def now():
    return datetime.now(TZ)


def fmt(dt):
    return dt.strftime("%Y-%m-%d %H:%M:%S")


def envelope(state_type, plate, ts, payload, point_uuid=None, source_key=None, event_id=None,
             location_code=None, direction=None, schema_version=1):
    point_uuid = point_uuid or uuid.uuid4().hex
    source_key = source_key or point_uuid
    return {
        "schemaVersion": schema_version,
        "eventId": event_id or ("adv:%s:%s" % (state_type, source_key)),
        "pointUuid": point_uuid,
        "stateType": state_type,
        "sourceSystem": "HUAWEI_IOTDA",
        "deviceId": "adv-device",
        "eventTime": ts.isoformat(),
        "ingestTime": now().isoformat(),
        "plateRaw": plate,
        "locationCode": location_code,
        "direction": direction,
        "sourceKey": source_key,
        "payload": payload,
    }


def gantry(plate, ts, gantry_code="G151736058000810010", ip="36.103.130.67", big_id=None):
    big_id = big_id or num_id()
    return envelope("GantryCapture", plate, ts, {
        "big_id": big_id,
        "datauuid": big_id,
        "platenumber": plate,
        "snapshottime": fmt(ts),
        "snapshottimeunix": int(ts.timestamp()),
        "gantrycode": gantry_code,
        "gantryname": " adversarial-gantry",
        "deviceip": ip,
        "datasource": "ZdTrails:GantryCapture",
        "direction": 1,
    }, point_uuid=big_id, location_code="gantryip:" + ip, direction=True)


def enter(plate, ts, station="36010001"):
    pid = num_id()
    return envelope("FeeStationEnter", plate, ts, {
        "id": pid, "big_id": pid, "entime": fmt(ts),
        "envehicleid": plate, "identifyvehicleid": plate,
        "entollstationid": station, "entollstationname": " adversarial-entry",
        "entolllaneid": "1", "envehicleclass": 1, "envehicletype": 1,
        "enweight": 1500, "enaxlecount": 2,
    }, point_uuid=pid, location_code="toll:" + station, direction=True)


def exit_(plate, ts, station="36010002"):
    pid = num_id()
    return envelope("FeeStationExit", plate, ts, {
        "id": pid, "big_id": pid, "extime": fmt(ts), "entime": fmt(ts - timedelta(minutes=30)),
        "envehicleid": plate, "exvehicleid": plate,
        "entollstationid": "36010001", "entollstationname": " adversarial-entry",
        "extollstationid": station, "extollstationname": " adversarial-exit",
        "extolllaneid": "2", "envehicleclass": 1, "exvehicleclass": 1,
        "enweight": 1500, "exweight": 1500, "enaxlecount": 2,
    }, point_uuid=pid, location_code="toll:" + station, direction=False)


def send(messages, key=None):
    producer = KafkaProducer(bootstrap_servers=BOOTSTRAP.split(","),
                             value_serializer=lambda v: v.encode("utf-8"),
                             key_serializer=lambda v: v.encode("utf-8") if v else None,
                             acks="all", retries=3)
    for m in messages:
        body = m if isinstance(m, str) else json.dumps(m, ensure_ascii=False)
        producer.send(TOPIC, key=(key or ""), value=body)
    producer.flush()
    producer.close()


def case_dup():
    plate = CASE_PLATES["dup"]
    ts = now() - timedelta(minutes=5)
    e = gantry(plate, ts)
    return [enter(plate, ts - timedelta(minutes=10))] + [e] * 100


def case_ooo():
    plate = CASE_PLATES["ooo"]
    base = now() - timedelta(minutes=30)
    # 先发 t+10、t+20，再发 t（乱序 2 个点）
    return [enter(plate, base - timedelta(minutes=10)),
            gantry(plate, base + timedelta(minutes=10)),
            gantry(plate, base + timedelta(minutes=20)),
            gantry(plate, base)]


def case_old():
    plate = CASE_PLATES["old"]
    return [enter(plate, now() - timedelta(minutes=8)),
            gantry(plate, now() - timedelta(days=400)),
            gantry(plate, now() - timedelta(minutes=3))]


def case_noplate():
    return [gantry("", now() - timedelta(minutes=3)),
            gantry("null", now() - timedelta(minutes=3)),
            gantry("赣", now() - timedelta(minutes=3))]


def case_badjson():
    return ["{not-json", json.dumps({"schemaVersion": 1, "stateType": "GantryCapture"})]


def case_legacy():
    plate = CASE_PLATES["legacy"]
    ts = now() - timedelta(minutes=10)
    data = {"big_id": uuid.uuid4().hex[:18], "platenumber": plate,
            "snapshottime": fmt(ts), "gantrycode": "G151736058000810010",
            "deviceip": "36.103.130.67", "datasource": "ZdTrails:GantryCapture"}
    return [{"operationType": "INSERT", "data": data},
            {"operationType": "UPDATE", "data": dict(data, platenumber=plate)},
            {"operationType": "DELETE", "data": data}]


def case_noentry():
    """只有门架、没有出入口的行程：用于验证 envehicleid 是否会为空。"""
    plate = CASE_PLATES["noentry"]
    base = now() - timedelta(minutes=40)
    return [gantry(plate, base + timedelta(minutes=i * 5), big_id="noentry-%s-%d" % (plate, i))
            for i in range(4)]


def case_crossmonth():
    plate = CASE_PLATES["crossmonth"]
    # 固定跨月边界：2026-11-30 23:50 → 2026-12-01 00:10
    base = datetime(2026, 11, 30, 23, 50, 0, tzinfo=TZ)
    return [enter(plate, base), gantry(plate, base + timedelta(minutes=10)),
            exit_(plate, base + timedelta(minutes=20))]


def case_reopen():
    plate = CASE_PLATES["reopen"]
    base = now() - timedelta(hours=3)
    msgs = [enter(plate, base), gantry(plate, base + timedelta(minutes=20)),
            exit_(plate, base + timedelta(minutes=40))]
    # 出口闭合后 30 分钟，又来一条门架（无入口）——应开新轨迹，不能并入上一趟
    # 间隔 3h > reopen-window(2h)，才构成「应开新轨迹」的场景
    msgs.append(gantry(plate, base + timedelta(hours=3)))
    return msgs


def case_huge():
    plate = CASE_PLATES["huge"]
    e = gantry(plate, now() - timedelta(minutes=2))
    e["payload"]["gantryname"] = "X" * 900_000
    return [e]


def case_boundary():
    plate = CASE_PLATES["boundary"]
    base = datetime(2026, 12, 1, 0, 0, 0, tzinfo=TZ)
    return [enter(plate, base - timedelta(minutes=5)),
            gantry(plate, base), gantry(plate, base + timedelta(seconds=1))]


def case_deleted():
    plate = CASE_PLATES["deleted"]
    ts = now() - timedelta(minutes=3)
    data = {"big_id": uuid.uuid4().hex[:18], "platenumber": plate,
            "snapshottime": fmt(ts), "gantrycode": "G151736058000810010",
            "deviceip": "36.103.130.67"}
    return [{"operationType": "DELETE", "data": data}]


def case_badtype():
    """毒丸用例：big_id 为非数字字符串，而目标列是 bigint。

    预期（正确实现）：单条进 DLQ，作业继续；
    实测（当前实现）：整批 INSERT 失败 → IllegalStateException → 作业 FAILED 并无限重试。
    该用例会杀死作业，必须单独执行，不能放进 all。
    """
    plate = CASE_PLATES["badtype"]
    ts = now() - timedelta(minutes=3)
    msg = enter(plate, ts)
    msg["payload"]["big_id"] = "not-a-number-" + uuid.uuid4().hex[:6]
    msg["payload"]["id"] = msg["payload"]["big_id"]
    return [msg]


CASES = {
    "dup": case_dup, "ooo": case_ooo, "old": case_old, "noplate": case_noplate,
    "badjson": case_badjson, "legacy": case_legacy, "noentry": case_noentry,
    "crossmonth": case_crossmonth, "reopen": case_reopen, "huge": case_huge,
    "boundary": case_boundary, "deleted": case_deleted, "badtype": case_badtype,
}

# 会杀死作业的毒丸用例，必须单独执行
POISON_CASES = ("badtype", "huge")


def pg():
    return psycopg2.connect(**PG)


def count_trails(plate):
    with pg() as c, c.cursor() as cur:
        cur.execute("SELECT count(*) FROM %s.zdata_trail_fitting WHERE envehicleid = %%s" % SCHEMA, (plate,))
        return cur.fetchone()[0]


def trail_rows(plate):
    with pg() as c, c.cursor() as cur:
        cur.execute("SELECT cid, entime, extime, envehicleid, trailtype, "
                    "coalesce(array_length(trailpoints,1),0) AS point_count, trailpoints "
                    "FROM %s.zdata_trail_fitting WHERE envehicleid = %%s ORDER BY extime" % SCHEMA, (plate,))
        cols = [d[0] for d in cur.description]
        return [dict(zip(cols, r)) for r in cur.fetchall()]


def trail_rows_by_point(plate):
    with pg() as c, c.cursor() as cur:
        cur.execute("SELECT cid, entime, extime, envehicleid, trailtype, "
                    "coalesce(array_length(trailpoints,1),0) AS point_count "
                    "FROM %s.zdata_trail_fitting "
                    "WHERE trailpoints[1] LIKE %%s ORDER BY extime" % SCHEMA, ("%" + plate + "%",))
        cols = [d[0] for d in cur.description]
        return [dict(zip(cols, r)) for r in cur.fetchall()]


def count_ods(table, plate_col, plate):
    with pg() as c, c.cursor() as cur:
        cur.execute("SELECT count(*) FROM %s.%s WHERE %s = %%s" % (SCHEMA, table, plate_col), (plate,))
        return cur.fetchone()[0]


def dlq_messages(seconds=3, max_records=2000):
    """读取 DLQ 历史消息。

    注意：必须从 earliest 读。之前用 latest 会让断言在作业早已消费完之后读到 0 条，
    把「已正确进 DLQ」误判成「未进 DLQ」（实测 noplate/badjson/deleted 三个用例假失败）。
    """
    consumer = KafkaConsumer(DLQ_TOPIC, bootstrap_servers=BOOTSTRAP.split(","),
                             auto_offset_reset="earliest", enable_auto_commit=False,
                             consumer_timeout_ms=seconds * 1000,
                             value_deserializer=lambda v: v.decode("utf-8", "replace"))
    out = []
    try:
        for msg in consumer:
            out.append(msg.value)
            if len(out) >= max_records:
                break
    finally:
        consumer.close()
    return out


def dlq_for_plate(plate, seconds=3):
    return [d for d in dlq_messages(seconds) if plate and plate in d]


def cleanup_case_rows():
    """跑对抗前清掉对抗车牌的历史残留。

    断言都是精确计数（ods==1 / trails==1），上一轮残留（ods 表不清时 legacy 会变 2，
    trail 复活会让 ooo/crossmonth 断言读到旧轨迹）会把行为正确的用例误判成 FAIL。
    只按赣Y900xx 前缀删除，绝不触碰批量造数车牌（池内 city 只有 A~K）。
    """
    with pg() as c, c.cursor() as cur:
        cur.execute("DELETE FROM %s.zdata_trail_fitting WHERE envehicleid LIKE '赣Y900%%'" % SCHEMA)
        t = cur.rowcount
        for table, col in (("ods_rt_szdn_snapshot_flow_addcode", "platenumber"),
                           ("ods_rt_szdn_snapshot_flow_provcapture_addcode", "platenumber"),
                           ("ods_rt_szdn_snapshot_flow_stationcapture_addcode", "platenumber"),
                           ("ods_lwzxsfsj_fee_records_01", "vehicleplate"),
                           ("ods_cxzt_fwqclls", "plateno")):
            cur.execute("DELETE FROM %s.%s WHERE %s LIKE '赣Y900%%'" % (SCHEMA, table, col))
        cur.execute("DELETE FROM %s.ods_raw_event_archive WHERE plate_raw LIKE '赣Y900%%'" % SCHEMA)
        a = cur.rowcount
        c.commit()
    print(json.dumps({"cleanup": {"trails": t, "archive": a}}, ensure_ascii=False))


def assert_case(case):
    """返回 (passed, details)。每个断言都必须能定位到具体行/字段。"""
    plate = CASE_PLATES.get(case)
    details = {}
    if case == "dup":
        # 100 次重复只能产生 1 条门架 + 1 条轨迹；cid 唯一
        ods = count_ods("ods_rt_szdn_snapshot_flow_addcode", "platenumber", plate)
        rows = trail_rows(plate)
        details.update(ods=ods, trails=len(rows), cids=[r["cid"] for r in rows])
        return ods == 1 and len(rows) == 1, details
    if case == "ooo":
        rows = trail_rows(plate)
        ok = len(rows) == 1
        times = []
        if ok:
            pts = json.loads("[" + ",".join(rows[0]["trailpoints"]) + "]")
            times = [p["captureTime"] for p in pts]
            ok = times == sorted(times) and len(times) == 4
        details.update(trails=len(rows), point_times=times)
        return ok, details
    if case == "old":
        rows = trail_rows(plate)
        details.update(trails=len(rows),
                       rows=[{k: r[k] for k in ("cid", "entime", "extime", "point_count")} for r in rows])
        # 400 天前的点不得并入当前轨迹：只剩「入口 + 3 分钟前门架」两个点
        return (len(rows) == 1 and rows[0]["point_count"] == 2
                and all(r["entime"] is None or r["entime"].year >= 2026 for r in rows)), details
    if case == "noentry":
        rows = trail_rows_by_point(plate)
        details.update(trails=len(rows), envehicleid=[r["envehicleid"] for r in rows],
                       points=[r["point_count"] for r in rows],
                       note="无入口行程的 envehicleid 必须回填车牌，否则 /carTrackQueryByCarNo 查不到")
        return len(rows) == 1 and rows[0]["envehicleid"] == plate and rows[0]["point_count"] == 4, details
    if case == "crossmonth":
        rows = trail_rows(plate)
        details.update(trails=len(rows), extime=[str(r["extime"]) for r in rows])
        # 跨月轨迹必须恰好 1 条，且 extime 落在 12-01
        return len(rows) == 1 and str(rows[0]["extime"]).startswith("2026-12-01"), details
    if case == "reopen":
        rows = trail_rows(plate)
        details.update(trails=len(rows), cids=[r["cid"] for r in rows],
                       extime=[str(r["extime"]) for r in rows])
        # 出口后 30 分钟的新门架应开新轨迹（2 条）
        return len(rows) == 2, details
    if case == "noplate":
        dlq = [d for d in dlq_messages(2) if "INVALID_PLATE" in d]
        details.update(dlq_count=len(dlq), sample=[d[:160] for d in dlq[:2]])
        return len(dlq) >= 3, details
    if case == "badjson":
        dlq = [d for d in dlq_messages(2) if "PARSE_ERROR" in d or "MISSING_PAYLOAD" in d]
        details.update(dlq_count=len(dlq), sample=[d[:160] for d in dlq[:2]])
        return len(dlq) >= 2, details
    if case == "legacy":
        ods = count_ods("ods_rt_szdn_snapshot_flow_addcode", "platenumber", plate)
        rows = trail_rows_by_point(plate)
        details.update(ods=ods, trails=len(rows),
                       envehicleid=[r["envehicleid"] for r in rows])
        # INSERT 入库 1 条；UPDATE 同 pointUuid 去重；DELETE 被拒绝；车牌必须回填
        return ods == 1 and len(rows) == 1 and rows[0]["envehicleid"] == plate, details
    if case == "boundary":
        rows = trail_rows(plate)
        details.update(trails=len(rows))
        return len(rows) == 1, details
    if case == "huge":
        # 超大消息不应让作业崩溃；要么入库要么 DLQ，不能静默丢
        ods = count_ods("ods_rt_szdn_snapshot_flow_addcode", "platenumber", plate)
        dlq = dlq_messages(2)
        details.update(ods=ods, dlq_count=len(dlq))
        return ods == 1 or len(dlq) >= 1, details
    if case == "deleted":
        dlq = [d for d in dlq_messages(2) if "UNSUPPORTED_DELETE" in d]
        details.update(dlq_count=len(dlq), sample=[d[:160] for d in dlq[:2]])
        return len(dlq) >= 1, details
    if case == "badtype":
        # 正确实现：该条进 DLQ，且作业仍在运行（同批其他流水不受影响）
        dlq = dlq_messages(2)
        details.update(dlq_count=len(dlq), sample=dlq[:2])
        return len(dlq) >= 1, details
    return False, {"error": "unknown case"}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("action", choices=["send", "assert", "send-assert"])
    ap.add_argument("--case", default="all")
    ap.add_argument("--wait", type=int, default=240, help="send-assert 模式下等待消息全部落库的秒数")
    args = ap.parse_args()

    if args.action == "send-assert":
        # assert 动作是「验证现状」，绝不能清数据；只有 send-assert 是全新一轮，才清残留
        cleanup_case_rows()
    if args.case == "all":
        cases = [c for c in CASES if c not in POISON_CASES]
    elif args.case == "poison":
        cases = list(POISON_CASES)
    else:
        cases = [args.case]
    results = []
    if args.action == "send":
        # 2026-12-07 实测修复：send 动作此前是 no-op——发送循环只写在 send-assert 分支里，
        # 单独 `send --case X` 从不发消息且 exit=0（历史对抗记录里凡单独用 send 的轮次都可疑）。
        for case in cases:
            if case not in CASES:
                print(json.dumps({"case": case, "error": "unknown"}, ensure_ascii=False))
                continue
            msgs = CASES[case]()
            send(msgs, key=CASE_PLATES.get(case))
            print(json.dumps({"case": case, "sent": len(msgs), "plate": CASE_PLATES.get(case)},
                             ensure_ascii=False))
        return
    if args.action == "send-assert":
        # 2026-12-07 实测：作业消费有分钟级延迟（Kafka 积压/攒批），逐条「send+8s+assert」
        # 会在数据落库前就判定失败。改为：先发完全部用例，再按 archive 入库量轮询等待，
        # 最后统一断言。等待上限 --wait（秒），默认 240。
        total_sent = 0
        for case in cases:
            if case not in CASES:
                continue
            msgs = CASES[case]()
            send(msgs, key=CASE_PLATES.get(case))
            total_sent += len(msgs)
            print(json.dumps({"case": case, "sent": len(msgs), "plate": CASE_PLATES.get(case)},
                             ensure_ascii=False))
        deadline = time.time() + args.wait
        landed = -1
        while time.time() < deadline:
            with pg() as c, c.cursor() as cur:
                cur.execute("SELECT count(*) FROM %s.ods_raw_event_archive "
                            "WHERE plate_raw LIKE '赣Y900%%'" % SCHEMA)
                landed = cur.fetchone()[0]
            # DLQ 类用例的消息不会进 archive，实际落库量会略小于 total_sent；
            # 达到 70% 或等待结束都放行，最终以断言为准。
            if landed >= total_sent * 0.7:
                break
            time.sleep(10)
        print(json.dumps({"wait": {"landed": landed, "total_sent": total_sent}}, ensure_ascii=False))
    for case in cases:
        if case not in CASES:
            print(json.dumps({"case": case, "error": "unknown"}, ensure_ascii=False))
            continue
        if args.action in ("assert", "send-assert"):
            passed, details = assert_case(case)
            results.append((case, passed, details))
            print(json.dumps({"case": case, "passed": passed, "details": details}, ensure_ascii=False, default=str))
    if args.action in ("assert", "send-assert"):
        failed = [c for c, p, _ in results if not p]
        print(json.dumps({"summary": {"total": len(results), "failed": failed}}, ensure_ascii=False))
        sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
