#!/usr/bin/env python3
"""实时轨迹展示链路：重点车辆种子 + API/backend syncCurrentTrack + carLocation 实测。

前置：94_realtime_trail_e2e.sh 已跑完 produce→Kafka→Flink→Redis trail:live；
      api:9902 / backend:9989 已启动。
输出：OUT/realtime-chain.json 与 OUT/logs/realtime-chain.log
"""
import json
import os
import statistics
import subprocess
import time
import urllib.parse
import urllib.request

import psycopg

OUT = os.environ.get('OUT_DIR', '/workspace/car-monit-api/docs/flink/evidence/20261227-opt2-200m-trail-perf/run')
API = os.environ.get('API_BASE', 'http://127.0.0.1:9902')
BACKEND = os.environ.get('BACKEND_BASE', 'http://127.0.0.1:9989')
DSN = "host=127.0.0.1 port=5433 dbname=traffic user=postgres password=pg-test-2026"
LOG = []


def log(msg):
    line = f"[{time.strftime('%H:%M:%S')}] {msg}"
    print(line, flush=True)
    LOG.append(line)


def redis(*args):
    return subprocess.check_output(['docker', 'exec', 'redis-single', 'redis-cli', '-h', '127.0.0.1', '-p', '6379'] + list(args)).decode().strip()


def redis_scan(pattern):
    out = subprocess.check_output(['docker', 'exec', 'redis-single', 'redis-cli', '--scan', '--pattern', pattern]).decode()
    return [l.strip() for l in out.splitlines() if l.strip()]


def backend_login():
    cap = json.loads(urllib.request.urlopen(BACKEND + '/captchaImage', timeout=30).read())
    uuid = cap['uuid']
    code = redis('get', 'captcha_codes:' + uuid).strip('"')
    payload = json.dumps({'username': 'admin', 'password': 'Admin@12345', 'code': code,
                          'uuid': uuid, 'rememberMe': False}).encode()
    req = urllib.request.Request(BACKEND + '/login', data=payload,
                                 headers={'Content-Type': 'application/json'})
    r = json.loads(urllib.request.urlopen(req, timeout=30).read())
    return r.get('token') or (r.get('data') or {}).get('token')


def call(method, url, token=None, body=None, timeout=180):
    headers = {}
    data = None
    if token:
        headers['Authorization'] = 'Bearer ' + token
    if body is not None:
        data = json.dumps(body).encode()
        headers['Content-Type'] = 'application/json'
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    t = time.time()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            raw = r.read()
            return r.status, raw.decode('utf-8', 'replace'), round(time.time() - t, 3)
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode('utf-8', 'replace')[:300], round(time.time() - t, 3)
    except Exception as e:
        return -1, str(e)[:300], round(time.time() - t, 3)


def main():
    os.makedirs(os.path.join(OUT, 'logs'), exist_ok=True)
    res = {'steps': [], 'plates': []}

    # 1. 取 Redis 活跃车牌（trail:live:plate:<plate>:active）
    keys = redis_scan('trail:live:plate:*:active')
    plates = []
    for k in keys:
        parts = k.split(':')
        if len(parts) >= 5 and parts[2] == 'plate':
            plates.append(parts[3])
    log(f'Redis trail:live 活跃车牌 {len(plates)} 个: {plates[:5]}')
    res['live_plate_count'] = len(plates)
    res['live_keys'] = len(redis_scan('trail:live:*'))
    if not plates:
        log('ERROR: 没有活跃车牌，Flink 未产出 trail:live')
        json.dump(res, open(os.path.join(OUT, 'realtime-chain.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=2)
        return 1
    test_plates = plates[:3]
    res['plates'] = test_plates

    # 2. 插入 3 辆重点车辆到 carmonit.car_info（复制模板行，remark 标记）
    mark = '20261227实时轨迹200M测试'
    with psycopg.connect(DSN) as conn:
        with conn.cursor() as cur:
            cur.execute("select column_name from information_schema.columns where table_schema='carmonit' and table_name='car_info' order by ordinal_position")
            cols = [r[0] for r in cur.fetchall()]
            cur.execute("select * from carmonit.car_info where car_no <> all(%s) limit 1", (test_plates,))
            tpl = cur.fetchone()
            if not tpl:
                # 无模板行时插入一行最小夹具（01_rebuild_db 已种 opt2test001/赣CBR056）
                cur.execute("insert into carmonit.car_info (id, car_no, status) values ('opt2test001','赣CBR056','0') on conflict (id) do nothing")
                conn.commit()
                cur.execute("select * from carmonit.car_info where car_no <> all(%s) limit 1", (test_plates,))
                tpl = cur.fetchone()
            tpl = dict(zip(cols, tpl))
            for plate in test_plates:
                cur.execute("select id from carmonit.car_info where car_no=%s", (plate,))
                if cur.fetchone():
                    continue
                row = dict(tpl)
                row['id'] = os.urandom(16).hex()
                row['car_no'] = plate
                row['status'] = '0'
                for c in ('last_pass_longitude', 'last_pass_latitude', 'last_pass_type',
                          'last_pass_time', 'last_pass_address', 'last_pass_picture',
                          'track_id', 'track_josn', 'gantry_code', 'road_code', 'road_name',
                          'section_code', 'road_section_id', 'road_section_name',
                          'toll_code', 'toll_name'):
                    if c in row:
                        row[c] = None
                row['remark'] = mark
                use = list(row.keys())
                sql = 'insert into carmonit.car_info (' + ','.join('"%s"' % c for c in use) + ') values (' + ','.join(['%s'] * len(use)) + ')'
                cur.execute(sql, [row[c] for c in use])
            conn.commit()
    log(f'car_info 种子完成: {test_plates}')
    res['steps'].append({'step': 'seed_car_info', 'plates': test_plates})

    token = backend_login()
    res['backend_token_ok'] = bool(token)

    # 3. backend syncCurrentTrack #1（刷新 car_list/car_list_jc）
    st, body, dt = call('POST', BACKEND + '/manager/busstest/syncCurrentTrack', token=token)
    log(f'backend syncCurrentTrack#1 http={st} {dt}s body={body[:120]}')
    res['steps'].append({'step': 'backend_sync_1_refresh_carlist', 'http': st, 'seconds': dt})

    # 4. API syncCurrentTrack（读 Redis trail:live → car_curent_trail:*）
    st, body, dt = call('GET', API + '/base/sysutilTest/syncCurrentTrack')
    log(f'API syncCurrentTrack http={st} {dt}s body={body[:160]}')
    res['steps'].append({'step': 'api_sync_track', 'http': st, 'seconds': dt})

    # 5. backend syncCurrentTrack #2（读 car_curent_trail → 更新 car_info 坐标/状态）
    st, body, dt = call('POST', BACKEND + '/manager/busstest/syncCurrentTrack', token=token)
    log(f'backend syncCurrentTrack#2 http={st} {dt}s body={body[:120]}')
    res['steps'].append({'step': 'backend_sync_2_update_carinfo', 'http': st, 'seconds': dt})

    # 6. 校验 Redis car_curent_trail 与 car_info 状态
    ct_keys = [k for k in redis_scan('car_curent_trail:*')]
    res['car_curent_trail_keys'] = len(ct_keys)
    log(f'Redis car_curent_trail:* = {len(ct_keys)}')
    with psycopg.connect(DSN) as conn:
        with conn.cursor() as cur:
            cur.execute("""select car_no, status, last_pass_type, last_pass_longitude, last_pass_latitude,
                                  length(coalesce(track_josn,'')) from carmonit.car_info where car_no = any(%s)""",
                        (test_plates,))
            rows = cur.fetchall()
    res['car_info_after'] = [{'car_no': r[0], 'status': r[1], 'last_pass_type': r[2],
                              'lon': float(r[3]) if r[3] is not None else None,
                              'lat': float(r[4]) if r[4] is not None else None,
                              'track_josn_len': r[5]} for r in rows]
    log(f'car_info after: {json.dumps(res["car_info_after"], ensure_ascii=False)}')

    # 7. carLocation 接口耗时（3 次中位）与返回车辆数
    runs = []
    last_cars = None
    for i in range(3):
        st, body, dt = call('GET', BACKEND + '/manager/bigScreen/carLocation', token=token)
        try:
            data = json.loads(body).get('data') if body.startswith('{') else None
        except Exception:
            data = None
        n = len(data) if isinstance(data, list) else None
        last_cars = data if isinstance(data, list) else last_cars
        runs.append({'http': st, 'seconds': dt, 'cars': n})
        log(f'carLocation run{i+1}: http={st} {dt}s cars={n}')
    res['carLocation'] = {'runs': runs,
                          'median_seconds': round(statistics.median([r['seconds'] for r in runs]), 3)}
    if last_cars:
        res['carLocation_plates_sample'] = [c.get('carNo') for c in last_cars[:10]]
        res['carLocation_test_plate_hit'] = [c.get('carNo') for c in last_cars if c.get('carNo') in test_plates]

    # 8. API 单车实时轨迹（carTrackQueryByCarNo 读实时轨迹）
    st, body, dt = call('GET', API + '/base/sysutil/carTrackQueryByCarNo?' + urllib.parse.urlencode(
        {'pageNum': 1, 'pageSize': 10, 'carNo': test_plates[0]}))
    res['api_realtime_trail'] = {'http': st, 'seconds': dt, 'body_head': body[:200]}
    log(f'API carTrackQueryByCarNo http={st} {dt}s body={body[:160]}')

    with open(os.path.join(OUT, 'realtime-chain.json'), 'w', encoding='utf-8') as f:
        json.dump(res, f, ensure_ascii=False, indent=2)
    with open(os.path.join(OUT, 'logs', 'realtime-chain.log'), 'w', encoding='utf-8') as f:
        f.write('\n'.join(LOG) + '\n')
    log('DONE -> realtime-chain.json')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
