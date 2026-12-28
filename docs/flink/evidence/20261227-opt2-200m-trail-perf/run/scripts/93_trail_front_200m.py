#!/usr/bin/env python3
"""trail_fitting 2 亿行下前端真实浏览器实测：车辆历史轨迹多条件查询 + 首页实时轨迹展示。

Part 1 车辆历史轨迹 /car/routeinfo：
  车牌+90d / 车牌+7d / 车牌+1d / 纯时间 7d（宽条件）/ 无车牌空查，记录接口耗时、total、trailList 点数、地图渲染
Part 2 首页 /index 与 /bigScreen 实时轨迹展示：
  捕获 /manager/bigScreen/carLocation 耗时与返回车辆数、页面地图 canvas、点位/截图
前置：OUT_DIR 下已有 perf-trail-200m.json 或 discover-trail-cache.json（含 samples）
用法：OUT_DIR=... TAG=baseline python3 deploy/repro/93_trail_front_200m.py
"""
import json
import os
import time
from importlib.util import spec_from_file_location, module_from_spec

HERE = os.path.dirname(os.path.abspath(__file__))
spec = spec_from_file_location('front67', os.path.join(HERE, '67_frontend_25m.py'))
m = module_from_spec(spec)
spec.loader.exec_module(m)

OUT = os.environ.get('OUT_DIR', '/workspace/car-monit-api/docs/flink/evidence/20261227-opt2-200m-trail-perf/run')
m.OUT = OUT
SHOTS = os.path.join(OUT, 'screenshots')
os.makedirs(SHOTS, exist_ok=True)
m.SHOTS = SHOTS

T0, T1 = m.T0, m.T1
W7_0, W7_1 = m.W7_0, m.W7_1
D0, D1 = m.D0, m.D1
BASE = m.BASE


def load_samples():
    for fn in ('perf-trail-200m.json', 'discover-trail-cache.json'):
        p = os.path.join(OUT, fn)
        if os.path.exists(p):
            d = json.load(open(p, encoding='utf-8'))
            if d.get('samples'):
                return d['samples']
    raise SystemExit('no samples in OUT_DIR')


def main():
    tag = os.environ.get('TAG', 'baseline')
    samples = load_samples()
    plate = samples['trail_hot_plate']
    log = m.log
    log(f'[93] tag={tag} plate={plate}')

    with m.sync_playwright() as p:
        browser = p.chromium.launch(headless=True, args=['--no-sandbox', '--disable-dev-shm-usage'])
        ctx = browser.new_context(viewport={'width': 1600, 'height': 900}, accept_downloads=True)
        page = ctx.new_page()
        captcha, bad, console_errors, slow_calls = {}, [], [], []
        car_loc_responses = []

        def on_response(resp):
            if 'captchaImage' in resp.url:
                try:
                    captcha.update(resp.json())
                except Exception:
                    pass
            if '/dev-api/' in resp.url:
                t = resp.request.timing
                if t and t.get('responseEnd', 0) > 3000:
                    slow_calls.append({'url': resp.url.split('/dev-api')[-1][:140],
                                       'ms': round(t['responseEnd'], 1), 'status': resp.status})
            if 'bigScreen/carLocation' in resp.url:
                try:
                    body = resp.json()
                    car_loc_responses.append({'status': resp.status,
                                              'cars': len((body or {}).get('data') or []),
                                              'url': resp.url.split('/dev-api')[-1][:140]})
                except Exception:
                    pass
            if resp.status >= 400 and 'favicon' not in resp.url:
                bad.append((resp.status, resp.url.split('/dev-api')[-1][:140]))

        page.on('response', on_response)
        page.on('console', lambda msg: console_errors.append(msg.text[:200]) if msg.type == 'error' else None)

        # 登录
        page.goto(BASE + '/login', wait_until='networkidle', timeout=60000)
        for _ in range(40):
            if captcha.get('uuid'):
                break
            time.sleep(0.2)
        code = m.redis_get('captcha_codes:' + captcha.get('uuid', ''))
        page.fill('input[placeholder="账号"]', 'admin')
        page.fill('input[placeholder="密码"]', 'Admin@12345')
        page.fill('input[placeholder="验证码"]', code)
        page.click('button:has-text("登 录"), button:has-text("登录")')
        page.wait_for_timeout(3000)
        m.record('login', ok='/index' in page.url or page.url.rstrip('/') != BASE + '/login', url=page.url)

        # ---------- Part 1: 车辆历史轨迹 /car/routeinfo ----------
        skip_history = os.environ.get('SKIP_HISTORY') == '1'
        page.goto(BASE + ('/index' if skip_history else '/car/routeinfo'), wait_until='domcontentloaded', timeout=60000)
        page.wait_for_timeout(2500)
        for label, t0, t1, p_val in ([] if skip_history else [
            ('plate_90d', T0, T1, plate),
            ('plate_7d', W7_0, W7_1, plate),
            ('plate_1d', D0, D1, plate),
            ('time_7d', W7_0, W7_1, ''),
            ('empty', '', '', ''),
        ]):
            if t0:
                m.fill_date(page, t0, t1)
            page.fill('input[placeholder="请输入车辆"]', p_val)
            dt, st, body = m.wait_response(page, '/manager/cartrackinfo/listByCarByTime',
                                           lambda: page.click('button:has-text("搜索")'))
            page.wait_for_timeout(2500)
            rows = (body or {}).get('rows') or []
            trail_counts = [len(r.get('trailList') or []) for r in rows]
            raod_counts = [len(r.get('raodTrailList') or []) for r in rows]
            m.record(f'routeinfo_{label}', seconds=round(dt, 3), http=st,
                     code=(body or {}).get('code'), total=(body or {}).get('total'),
                     rows=len(rows), trail_list_counts=trail_counts,
                     raod_list_counts=raod_counts,
                     markers_list_count=page.locator('.markers_list').count(),
                     has_map_canvas=page.locator('canvas').count() > 0)
            page.screenshot(path=os.path.join(SHOTS, f'{tag}-routeinfo-{label}.png'))
            # 点第一条看是否触发地图画线（点击行 -> 地图更新）
            if rows and label in ('plate_90d', 'plate_7d'):
                try:
                    page.locator('.markers_list li, .markers_list .item, .markers_list > div').first.click(timeout=3000)
                    page.wait_for_timeout(1500)
                    page.screenshot(path=os.path.join(SHOTS, f'{tag}-routeinfo-{label}-clicked.png'))
                except Exception as e:
                    log(f'  click row failed: {e}')

        # ---------- Part 2: 首页 /index 实时轨迹 ----------
        # 注意：首页/大屏有 120s 轮询与地图动画，networkidle 永远等不到，统一用 domcontentloaded + 固定等待
        try:
            car_loc_responses.clear()
            page.goto(BASE + '/index', wait_until='domcontentloaded', timeout=60000)
            page.wait_for_timeout(5000)
            m.record('index_loaded', url=page.url, car_location_responses=list(car_loc_responses),
                     car_location_count=len(car_loc_responses),
                     has_map_canvas=page.locator('canvas').count() > 0)
            page.screenshot(path=os.path.join(SHOTS, f'{tag}-index-home.png'))

            # 刷新一次记录 carLocation 耗时（页面 120s 轮询，主动 reload 触发）
            car_loc_responses.clear()
            page.reload(wait_until='domcontentloaded', timeout=60000)
            page.wait_for_timeout(5000)
            m.record('index_reload', car_location_responses=list(car_loc_responses),
                     car_location_count=len(car_loc_responses),
                     has_map_canvas=page.locator('canvas').count() > 0)
            page.screenshot(path=os.path.join(SHOTS, f'{tag}-index-home-reload.png'))

            # ---------- Part 3: 大屏 /bigScreen ----------
            car_loc_responses.clear()
            page.goto(BASE + '/bigScreen', wait_until='domcontentloaded', timeout=60000)
            page.wait_for_timeout(5000)
            m.record('bigscreen_loaded', url=page.url, car_location_responses=list(car_loc_responses),
                     car_location_count=len(car_loc_responses),
                     has_map_canvas=page.locator('canvas').count() > 0)
            page.screenshot(path=os.path.join(SHOTS, f'{tag}-bigscreen.png'))
        except Exception as e:
            log(f'Part2/3 failed: {e}')
            m.record('part23_error', error=str(e)[:300])

        m.record('network_4xx_5xx', count=len(bad), items=bad[:10])
        m.record('console_errors', count=len(console_errors), items=console_errors[:10])
        m.record('slow_dev_api_calls', count=len(slow_calls), items=slow_calls[:20])
        browser.close()

    out = os.path.join(OUT, f'frontend-trail-{tag}.json')
    with open(out, 'w', encoding='utf-8') as f:
        json.dump({'base': BASE, 'tag': tag, 'plate': plate, 'results': m.results}, f,
                  ensure_ascii=False, indent=2)
    log('DONE -> ' + out)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
