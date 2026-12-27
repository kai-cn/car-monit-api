#!/usr/bin/env python3
"""opt2 feerecords 2 亿行前端真实浏览器（Playwright）查询与导出实测。

复用 67_frontend_25m.py 的页面操作函数，仅测 /check/feerecords：
  车牌+90d、纯时间 7d、路段+门架+90d 查询、界面导出 10000 行 xlsx。
前置：OUT_DIR 下已有 perf-fee-200m.json（含 samples）或 discover-cache.json。
"""
import json
import os
import time
from importlib.util import spec_from_file_location, module_from_spec

HERE = os.path.dirname(os.path.abspath(__file__))
spec = spec_from_file_location('front67', os.path.join(HERE, '67_frontend_25m.py'))
m = module_from_spec(spec)
spec.loader.exec_module(m)

OUT = os.environ.get('OUT_DIR', '/workspace/car-monit-api/docs/flink/evidence/20261227-opt2-200m-perf/run')
m.OUT = OUT
SHOTS = os.path.join(OUT, 'screenshots')
EXPORTS = os.path.join(OUT, 'exports')
os.makedirs(SHOTS, exist_ok=True)
os.makedirs(EXPORTS, exist_ok=True)
m.SHOTS = SHOTS
m.EXPORTS = EXPORTS



def pick_ui_section_gantry_fee(samples, token):
    """2 亿 fee 表专用：从下拉路段/门架中选出 fee 表 90d 有数据的组合（snapshot 表此时为空）。"""
    import urllib.parse
    import psycopg
    conn = psycopg.connect(**m.PG)
    cur = conn.cursor()
    typ = samples['typical_gantry']
    sections = [s for s in (m.backend_json('/manager/bigScreen/sectionList', token).get('data') or [])
                if s.get('sectionCode') and s.get('sectionCode') != 'all']
    candidates = [s for s in sections if s.get('sectionCode') == typ['section_code']]
    candidates += [s for s in sections if s.get('sectionCode') != typ['section_code']]
    for sec in candidates[:15]:
        sc = sec['sectionCode']
        gantries = m.backend_json(
            '/manager/bigScreen/tollGantryFwqList?' + urllib.parse.urlencode({'sectionCode': sc, 'type': 2}),
            token).get('data') or []
        if not gantries:
            continue
        ordered = [g for g in gantries if g.get('code') == typ['gantry_code']] + [
            g for g in gantries if g.get('code') != typ['gantry_code']]
        for g in ordered[:8]:
            cur.execute('''select count(*) from jl_data01.ods_lwzxsfsj_fee_records_01
                           where gantry_id = (select gantry_id from jl_data01.dim_gantry where gantry_code=%s)
                             and transtime >= %s and transtime <= %s''', (g['code'], m.T0, m.T1))
            cnt = cur.fetchone()[0]
            if cnt and cnt >= 100:
                conn.close()
                return {'section_code': sc, 'section_label': sec['sectionName'],
                        'section_name_substr': None,
                        'gantry_code': g['code'], 'gantry_name': g['name'], 'count_90d': cnt}
    conn.close()
    return None


def main():
    tag = os.environ.get('TAG', 'baseline')
    samples = None
    for fn in ('perf-fee-200m.json', 'discover-cache.json'):
        p = os.path.join(OUT, fn)
        if os.path.exists(p):
            d = json.load(open(p, encoding='utf-8'))
            samples = d.get('samples')
            if samples:
                break
    if not samples:
        raise SystemExit('no samples found in OUT_DIR')
    token = m.admin_token()
    sec_info = pick_ui_section_gantry_fee(samples, token)
    m.log(f'UI chosen section/gantry: {sec_info}')
    m.results.append({'name': 'ui_section_gantry_choice', 'choice': sec_info})
    if not sec_info:
        raise RuntimeError('未能在下拉中选出有数据的门架')
    plate = samples['plate']

    with m.sync_playwright() as p:
        browser = p.chromium.launch(headless=True, args=['--no-sandbox', '--disable-dev-shm-usage'])
        ctx = browser.new_context(viewport={'width': 1600, 'height': 900}, accept_downloads=True)
        page = ctx.new_page()
        captcha, bad, console_errors, slow_calls = {}, [], [], []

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
            if resp.status >= 400 and 'favicon' not in resp.url:
                bad.append((resp.status, resp.url.split('/dev-api')[-1][:140]))

        page.on('response', on_response)
        page.on('console', lambda msg: console_errors.append(msg.text[:200]) if msg.type == 'error' else None)

        page.goto(m.BASE + '/login', wait_until='networkidle', timeout=60000)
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
        m.record('login', ok='/index' in page.url or page.url.rstrip('/') != m.BASE + '/login', url=page.url)

        menu_path, api_part, ftag = '/check/feerecords', '/base/feerecords/list', f'fee-{tag}'
        page.goto(m.BASE + menu_path, wait_until='networkidle', timeout=60000)
        page.wait_for_timeout(1500)
        m.record(f'{ftag}_page_open', url=page.url,
                 has_plate_input=page.locator('input[placeholder="请输入车牌号"]').count() > 0)

        # 1) 车牌 + 90d
        m.fill_date(page, m.T0, m.T1)
        page.fill('input[placeholder="请输入车牌号"]', plate)
        dt, st, body = m.wait_response(page, api_part, lambda: page.click('button:has-text("搜索")'))
        m.wait_mask(page)
        page.wait_for_timeout(400)
        rows = m.table_rows(page)
        m.record(f'{ftag}_plate_90d', seconds=round(dt, 3), http=st, code=(body or {}).get('code'),
                 total=(body or {}).get('total'), page_rows=len(rows), total_text=m.total_text(page))
        page.screenshot(path=os.path.join(SHOTS, f'{ftag}-plate-90d.png'))

        # 2) 纯时间 7d
        m.fill_date(page, m.W7_0, m.W7_1)
        page.fill('input[placeholder="请输入车牌号"]', '')
        dt, st, body = m.wait_response(page, api_part, lambda: page.click('button:has-text("搜索")'))
        m.wait_mask(page)
        page.wait_for_timeout(400)
        rows = m.table_rows(page)
        m.record(f'{ftag}_time_7d', seconds=round(dt, 3), http=st, code=(body or {}).get('code'),
                 total=(body or {}).get('total'), page_rows=len(rows), total_text=m.total_text(page))

        # 3) 路段 + 门架 + 90d + 导出
        m.fill_date(page, m.T0, m.T1)
        ok, detail = m.try_section_gantry(page, sec_info['section_label'], sec_info['gantry_name'])
        m.record(f'{ftag}_section_gantry_ui_select', ok=ok, detail=detail)
        if ok:
            dt, st, body = m.wait_response(page, api_part, lambda: page.click('button:has-text("搜索")'))
            m.wait_mask(page)
            page.wait_for_timeout(500)
            rows = m.table_rows(page)
            first = rows[0].inner_text().replace('\n', ' | ')[:160] if rows else ''
            m.record(f'{ftag}_gantry_section_90d', seconds=round(dt, 3), http=st,
                     code=(body or {}).get('code'), total=(body or {}).get('total'),
                     page_rows=len(rows), total_text=m.total_text(page), first_row=first)
            page.screenshot(path=os.path.join(SHOTS, f'{ftag}-gantry-90d.png'))
            if body and (body.get('total') or 0) and (body.get('code') in (200, None)):
                exp = m.ui_export(page, f'{ftag}-gantry-90d')
                m.record(f'{ftag}_export_ui_gantry_90d', **exp)
                page.wait_for_timeout(1000)
                if not exp.get('xlsx_rows'):
                    m.fill_date(page, m.D0, m.D1)
                    dt2, st2, body2 = m.wait_response(page, api_part, lambda: page.click('button:has-text("搜索")'))
                    m.wait_mask(page)
                    m.record(f'{ftag}_gantry_section_1d_for_export', seconds=round(dt2, 3), http=st2,
                             total=(body2 or {}).get('total'))
                    if body2 and (body2.get('total') or 0):
                        exp2 = m.ui_export(page, f'{ftag}-gantry-1d')
                        m.record(f'{ftag}_export_ui_gantry_1d', **exp2)
            else:
                m.record(f'{ftag}_export_ui_skipped', reason='query total=0 or error')
        else:
            page.screenshot(path=os.path.join(SHOTS, f'{ftag}-gantry-select-failed.png'))

        m.record('network_4xx_5xx', count=len(bad), items=bad[:10])
        m.record('console_errors', count=len(console_errors), items=console_errors[:10])
        m.record('slow_dev_api_calls', count=len(slow_calls), items=slow_calls[:20])
        browser.close()

    out_path = os.path.join(OUT, f'frontend-fee-{tag}.json')
    with open(out_path, 'w', encoding='utf-8') as f:
        json.dump({'base': m.BASE, 'ui_section_gantry': sec_info, 'results': m.results}, f,
                  ensure_ascii=False, indent=2)
    m.log('DONE -> ' + out_path)


if __name__ == '__main__':
    main()
