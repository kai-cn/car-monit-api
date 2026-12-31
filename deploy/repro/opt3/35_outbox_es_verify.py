#!/usr/bin/env python3
"""验证 OutboxRelay → Kafka search-sync-v2-trail → SearchSyncJob → ES 端到端增量链路（自清理、零真实数据副作用）。

设计要点：
  1. 使用全新合成 UUID（32 hex）作为 cid，不触碰任何真实轨迹文档；
     即使 SearchSync 开启 --jdbc-url 整行回查，因 PG 查无此行会按设计回退使用事件 payload（同时覆盖该回退分支）。
  2. trail 业务时间列与车牌列以 SearchTables 注册表为准：extime / envehicleid，
     文档路由月份严格按 Asia/Shanghai 计算 epoch 毫秒，与 SearchDocumentMapper.indexName 完全一致。
  3. 依次执行 U(牌号A) → U(牌号B, external version 递增) → D(物理删除 ES 文档)，
     并校验 3 条 search_sync_outbox 状态均为 SENT(1)、跨月 ids 查询为 0。
"""
import json
import os
import time
import urllib.error
import urllib.request
import uuid
from datetime import datetime
from zoneinfo import ZoneInfo

import psycopg

OUT = os.environ.get(
    'OUTBOX_ES_OUT',
    '/workspace/car-monit-api/docs/flink/evidence/20261231-opt3-10m-50m/prod-restore/36_outbox_es_verify.json',
)
ES = 'http://127.0.0.1:9200'
SH = ZoneInfo('Asia/Shanghai')
PG = dict(host='127.0.0.1', port=5433, user='postgres', password='pg-test-2026', dbname='traffic')

DOC_ID = ''
MONTH = ''
PLATE_1 = '赣A12345'
PLATE_2 = '赣A12346'


def es_req(method, path, body=None):
    data = json.dumps(body).encode('utf-8') if body is not None else None
    req = urllib.request.Request(ES + path, data=data, method=method, headers={'Content-Type': 'application/json'})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read() or b'{}')
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw)
        except Exception:
            return e.code, {'raw': raw.decode('utf-8', 'replace')}


def get_doc(index=None):
    return es_req('GET', f'/{index or f"trail-fitting-v2-{MONTH}"}/_doc/{DOC_ID}')


def ids_search_count():
    st, body = es_req('POST', '/trail-fitting-v2-*/_search?size=2', {'query': {'ids': {'values': [DOC_ID]}}})
    hits = body.get('hits', {}).get('total', {})
    val = hits.get('value', 0) if isinstance(hits, dict) else int(hits or 0)
    return st, val


def insert_outbox(conn, base_id, seq, cid_hex, op, payload):
    with conn.cursor() as cur:
        cur.execute(
            """
            INSERT INTO jl_data01.search_sync_outbox
              (id, event_time, created_at, sent_at, table_name, op, schema_version, status,
               retry_count, event_id, pk, last_error, payload)
            VALUES (%s, now(), now(), NULL, 2, %s, 2, 0, 0, gen_random_uuid(), %s, NULL, %s)
            """,
            (base_id + seq, op, cid_hex, json.dumps(payload, ensure_ascii=False) if payload is not None else None),
        )
    conn.commit()


def plate_matches(body, expected):
    src = body.get('_source', {})
    return src.get('envehicleid') == expected or src.get('plate_norm') == expected or src.get('plate') == expected


def wait_doc(predicate, timeout_s=60, index=None):
    t0 = time.monotonic()
    last = None
    while (time.monotonic() - t0) < timeout_s:
        st, body = get_doc(index)
        last = {'http': st, 'body': body}
        if st == 200 and body.get('found') and predicate(body):
            return True, round((time.monotonic() - t0) * 1000, 1), last
        time.sleep(0.3)
    return False, round((time.monotonic() - t0) * 1000, 1), last


def main():
    global DOC_ID, MONTH
    conn = psycopg.connect(**PG)
    conn.autocommit = False
    with conn.cursor() as cur:
        cur.execute('SELECT coalesce(max(id), 0) FROM jl_data01.search_sync_outbox')
        max_id = cur.fetchone()[0]
        # outbox id 直接作为 ES external version，须全局单调且远大于任何已写入版本（雪花生成的量级）
        base_id = max(max_id, int(time.time() * 1000) << 20)

    now_ms = int(datetime.now(SH).timestamp() * 1000)
    MONTH = datetime.fromtimestamp(now_ms / 1000, tz=SH).strftime('%Y%m')
    cid_hex = uuid.uuid4().hex
    DOC_ID = f'trail:{cid_hex}'
    ent_ms = now_ms - 600_000
    # 用上海时区 'yyyy-MM-dd HH:mm:ss' 字符串：SearchDocumentMapper.toEpochMillis(Number) 会把数值 epoch
    # 误作 Debezium UTC 墙上时间再减 8h，导致月索引偏移；字符串分支按 Asia/Shanghai 精确解析。
    ext_str = datetime.fromtimestamp(now_ms / 1000, tz=SH).strftime('%Y-%m-%d %H:%M:%S')
    ent_str = datetime.fromtimestamp(ent_ms / 1000, tz=SH).strftime('%Y-%m-%d %H:%M:%S')

    base_payload = {'cid': cid_hex, 'extime': ext_str, 'entime': ent_str}
    p1 = dict(base_payload, envehicleid=PLATE_1)
    p2 = dict(base_payload, envehicleid=PLATE_2)

    report = {
        'tested_at': time.strftime('%F %T%z'),
        'chain': 'search_sync_outbox -> OutboxRelay -> Kafka search-sync-v2-trail -> SearchSyncJob -> ES',
        'cid': cid_hex,
        'doc_id': DOC_ID,
        'index': f'trail-fitting-v2-{MONTH}',
        'base_id': base_id,
        'note': 'extime/entime 使用 Asia/Shanghai 字符串避免数值时间戳 -8h 重锚；观测超时 60s 覆盖 relay 30s 轮询 + sink 30s checkpoint flush',
    }

    insert_outbox(conn, base_id, 1, cid_hex, 2, p1)
    ok1, lat1, doc1 = wait_doc(lambda b: plate_matches(b, PLATE_1), timeout_s=60)
    actual_index = (doc1.get('body', {}).get('_index') if ok1 else None) or f'trail-fitting-v2-{MONTH}'
    report['step1_outbox_U_insert'] = {'ok': ok1, 'latency_ms': lat1, 'actual_index': actual_index, 'es': doc1}

    v1 = doc1.get('body', {}).get('_version', 0) if ok1 else 0
    insert_outbox(conn, base_id, 2, cid_hex, 2, p2)
    ok2, lat2, doc2 = wait_doc(
        lambda b: plate_matches(b, PLATE_2) and b.get('_version', 0) > v1,
        timeout_s=60,
        index=actual_index,
    )
    report['step2_outbox_U_update'] = {'ok': ok2, 'latency_ms': lat2, 'version_from': v1, 'actual_index': actual_index, 'es': doc2}

    insert_outbox(conn, base_id, 3, cid_hex, 3, None)
    t0 = time.monotonic()
    del_ok, del_ms, last_del = False, 0, None
    while (time.monotonic() - t0) < 60:
        st, body = get_doc(actual_index)
        last_del = {'http': st, 'body': body}
        if st == 404 or (isinstance(body, dict) and body.get('found') is False):
            del_ok = True
            del_ms = round((time.monotonic() - t0) * 1000, 1)
            break
        time.sleep(0.3)
    time.sleep(2)
    st_ids, ids_cnt = ids_search_count()
    report['step3_outbox_D_delete'] = {
        # 必须要求 step1/step2 已成功落库并观测到，杜绝「从未写入成功导致天然 404」的假阳性
        'ok': bool(ok1 and ok2 and del_ok and st_ids == 200 and ids_cnt == 0),
        'latency_ms': del_ms,
        'ids_search_http': st_ids,
        'ids_search_remaining': ids_cnt,
        'es': last_del,
    }

    with conn.cursor() as cur:
        cur.execute(
            'SELECT id, status, retry_count, last_error FROM jl_data01.search_sync_outbox '
            'WHERE id IN (%s, %s, %s) ORDER BY id',
            (base_id + 1, base_id + 2, base_id + 3),
        )
        st_rows = cur.fetchall()
    report['outbox_rows_status'] = [
        {'id': r[0], 'status': r[1], 'retry_count': r[2], 'last_error': r[3]} for r in st_rows
    ]
    report['all_ok'] = bool(
        report['step1_outbox_U_insert']['ok']
        and report['step2_outbox_U_update']['ok']
        and report['step3_outbox_D_delete']['ok']
        and len(st_rows) == 3
        and all(r[1] == 1 for r in st_rows)
    )

    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, 'w', encoding='utf-8') as f:
        json.dump(report, f, ensure_ascii=False, indent=2)
    brief = {k: v for k, v in report.items() if not k.startswith('step')}
    brief['steps_ok'] = {
        k: report[k]['ok'] for k in ('step1_outbox_U_insert', 'step2_outbox_U_update', 'step3_outbox_D_delete')
    }
    brief['latencies_ms'] = {
        'insert': lat1, 'update': lat2, 'delete': del_ms,
    }
    print(json.dumps(brief, ensure_ascii=False, indent=2))
    if not report['all_ok']:
        raise SystemExit(1)


if __name__ == '__main__':
    main()
