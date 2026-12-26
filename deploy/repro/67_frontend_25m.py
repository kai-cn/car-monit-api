#!/usr/bin/env python3
"""2500 万模拟器真实数据下前端三菜单真实浏览器（Playwright）查询与导出实测。

前置：先跑 66_perf_25m_bench.py 生成 perf-results.json（内含自动发现的样本车牌/门架/路段）。
覆盖：
  /login            验证码登录
  /check/snapshotflow 门架牌识查询：车牌+90d、7d 时间窗、路段+门架+90d，界面导出（导入条数=10000）
  /check/feerecords  门架交易查询：车牌+90d、7d 时间窗、路段+门架+90d，界面导出（导入条数=10000）
  /car/routeinfo     车辆历史轨迹：车牌+90d、车牌+7d（记录返回行数、trailList 点数、地图渲染）
记录：接口耗时（点击->response）、分页 total、页面行数、截图、导出 xlsx 行数与大小、4xx/5xx 与 console error。
"""
import json
import os
import subprocess
import time
import urllib.parse
import urllib.request

import openpyxl
import psycopg
from playwright.sync_api import sync_playwright

BASE = os.environ.get('FRONT_BASE', 'http://127.0.0.1:8080')
BACKEND = os.environ.get('BACKEND_BASE', 'http://127.0.0.1:9989')
OUT = os.environ.get('OUT_DIR', '/workspace/car-monit-api/docs/flink/evidence/20261226-opt2-25m-perf')
SHOTS = os.path.join(OUT, 'screenshots')
EXPORTS = os.path.join(OUT, 'exports')
PG = dict(host='127.0.0.1', port=5433, user='postgres', password='pg-test-2026', dbname='traffic')
T0 = '2025-09-01 00:00:00'
T1 = '2025-11-30 23:59:59'
W7_0, W7_1 = '2025-11-24 00:00:00', '2025-11-30 23:59:59'
D0, D1 = '2025-10-15 00:00:00', '2025-10-15 23:59:59'

results = []


def log(msg):
    print(f"[{time.strftime('%H:%M:%S')}] {msg}", flush=True)


def record(name, **kw):
    results.append({'name': name, **kw})
    log(name + ' ' + json.dumps(kw, ensure_ascii=False))


def redis_get(key):
    return subprocess.check_output(['docker', 'exec', 'redis-single', 'redis-cli',
                                    '-h', '127.0.0.1', '-p', '6379', 'get', key]).decode().strip().strip('"')


def admin_token():
    cap = json.loads(urllib.request.urlopen(BACKEND + '/captchaImage', timeout=30).read())
    uuid = cap['uuid']
    code = redis_get('captcha_codes:' + uuid)
    payload = json.dumps({'username': 'admin', 'password': 'Admin@12345', 'code': code,
                          'uuid': uuid, 'rememberMe': False}).encode()
    req = urllib.request.Request(BACKEND + '/login', data=payload,
                                 headers={'Content-Type': 'application/json'})
    r = json.loads(urllib.request.urlopen(req, timeout=30).read())
    return r.get('token') or (r.get('data') or {}).get('token')


def backend_json(path, token):
    req = urllib.request.Request(BACKEND + path, headers={'Authorization': 'Bearer ' + token})
    return json.loads(urllib.request.urlopen(req, timeout=30).read())


def pick_ui_section_gantry(samples, token):
    """优先用基准脚本发现的典型门架；若下拉 sectionCode 不直接匹配，则遍历下拉路段找一个有数据且门架匹配的组合。"""
    conn = psycopg.connect(**PG)
    cur = conn.cursor()
    typ = samples['typical_gantry']
    sections = [s for s in (backend_json('/manager/bigScreen/sectionList', token).get('data') or [])
                if s.get('sectionCode') and s.get('sectionCode') != 'all']
    # 1) 精确匹配典型门架所在路段
    candidates = [s for s in sections if s.get('sectionCode') == typ['section_code']]
    # 2) 其它下拉路段兜底
    candidates += [s for s in sections if s.get('sectionCode') != typ['section_code']]
    for sec in candidates[:15]:
        sc = sec['sectionCode']
        gantries = backend_json(
            '/manager/bigScreen/tollGantryFwqList?' + urllib.parse.urlencode({'sectionCode': sc, 'type': 2}),
            token).get('data') or []
        if not gantries:
            continue
        # 找下拉门架中与典型门架一致的，或选下拉第一个在库里确实有数据且行数适中的门架
        ordered = [g for g in gantries if g.get('code') == typ['gantry_code']] + [
            g for g in gantries if g.get('code') != typ['gantry_code']]
        for g in ordered[:8]:
            cur.execute('''select count(*) from jl_data01.ods_rt_szdn_snapshot_flow_addcode
                           where gantry_id = (select gantry_id from jl_data01.dim_gantry where gantry_code=%s)
                             and snapshottime >= %s and snapshottime <= %s''', (g['code'], T0, T1))
            cnt = cur.fetchone()[0]
            if cnt and cnt >= 100:
                conn.close()
                info = {'section_code': sc, 'section_label': sec['sectionName'],
                        'section_name_substr': sec['sectionName'].replace('G', '', 1) if False else None,
                        'gantry_code': g['code'], 'gantry_name': g['name'], 'count_90d': cnt}
                # 下拉搜索用完整门架名称关键字（filterable 过滤与文本匹配都基于选项 label）
                return info
    conn.close()
    return None


def fill_date(page, start, end):
    ins = page.query_selector_all('input[placeholder="开始日期"], input[placeholder="结束日期"]')
    if len(ins) < 2:
        return False
    for el, val in zip(ins[:2], [start, end]):
        el.click()
        el.fill('')
        el.type(val)
        page.keyboard.press('Enter')
    page.wait_for_timeout(300)
    return True


def parse_xlsx(path):
    wb = openpyxl.load_workbook(path, read_only=True, data_only=True)
    ws = wb.worksheets[0]
    rows = 0
    for idx, row in enumerate(ws.iter_rows(values_only=True)):
        if idx == 0:
            continue
        if any(c is not None and str(c).strip() != '' for c in row):
            rows += 1
    wb.close()
    return rows


def wait_response(page, url_part, action, timeout=120000):
    t0 = time.time()
    with page.expect_response(lambda r: url_part in r.url and r.request.method == 'GET', timeout=timeout) as ri:
        action()
    resp = ri.value
    dt = time.time() - t0
    try:
        body = resp.json()
    except Exception:
        body = None
    return dt, resp.status, body


def wait_mask(page, timeout=8000):
    try:
        page.wait_for_function(
            "() => Array.from(document.querySelectorAll('.el-loading-mask')).every(m => getComputedStyle(m).display === 'none' || m.offsetParent === null)",
            timeout=timeout)
    except Exception:
        pass
    page.wait_for_timeout(300)


def table_rows(page):
    return page.query_selector_all('.el-table__body-wrapper tbody tr')


def total_text(page):
    loc = page.locator('.el-pagination__total:visible').first
    try:
        return loc.inner_text().strip()
    except Exception:
        return ''


def try_section_gantry(page, section_label, gantry_name):
    try:
        selects = page.locator('.el-form .el-select:visible')
        if selects.count() < 3:
            return False, f'select count={selects.count()}'
        selects.nth(0).click()
        page.wait_for_timeout(500)
        # 下拉项文本即 sectionName（完整匹配优先，退化为包含匹配）
        opts = page.locator('.el-select-dropdown:visible .el-select-dropdown__item')
        hit = None
        for i in range(min(opts.count(), 120)):
            t = opts.nth(i).inner_text().strip()
            if t == section_label:
                hit = i
                break
            if hit is None and section_label in t:
                hit = i
        if hit is None:
            # 用输入过滤（multiple select 若可 filter）
            page.keyboard.press('Escape')
            return False, f'section option not found: {section_label}'
        opts.nth(hit).click()
        page.wait_for_timeout(2000)
        page.keyboard.press('Escape')
        page.wait_for_timeout(300)

        selects.nth(2).click()
        page.wait_for_timeout(400)
        page.keyboard.type(gantry_name)
        page.wait_for_timeout(1200)
        gopts = page.locator('.el-select-dropdown:visible .el-select-dropdown__item')
        texts = [gopts.nth(i).inner_text().strip() for i in range(min(gopts.count(), 50))]
        ghit = None
        for i, t in enumerate(texts):
            if gantry_name in t:
                ghit = i
                break
        if ghit is None:
            page.keyboard.press('Escape')
            return False, f'gantry option not found: {gantry_name}, opts={texts[:8]}'
        gopts.nth(ghit).click()
        page.wait_for_timeout(400)
        page.keyboard.press('Escape')
        return True, f'selected section={section_label} gantry={texts[ghit]}'
    except Exception as e:
        return False, 'exception: ' + str(e)[:200]


def _close_export_dialog(page, dlg=None):
    """导出成功/失败后都必须关闭弹窗，否则遮挡后续日期/查询控件点击。"""
    for _ in range(2):
        try:
            target = dlg if (dlg is not None and dlg.is_visible()) else None
            if target is None and page.locator('.el-dialog:visible').count() > 0:
                target = page.locator('.el-dialog:visible').first
            if target is None:
                return
            cancel = target.locator('button:has-text("取 消"), button:has-text("取消")')
            if cancel.count() > 0:
                cancel.first.click(timeout=3000)
            else:
                page.keyboard.press('Escape')
            page.wait_for_timeout(400)
        except Exception:
            try:
                page.keyboard.press('Escape')
            except Exception:
                pass


def ui_export(page, tag, timeout_ms=45000):
    wait_mask(page)
    dlg = None
    t0 = time.time()
    try:
        page.click('button:has-text("导出")')
        page.wait_for_selector('.el-dialog:visible', timeout=15000)
        page.wait_for_timeout(500)
        dlg = page.locator('.el-dialog:visible').first
        inputs = dlg.locator('input')
        inputs.nth(0).fill('1')
        inputs.nth(1).fill('10000')
        page.keyboard.press('Enter')
        page.wait_for_timeout(300)
        page.screenshot(path=os.path.join(SHOTS, f'{tag}-export-dialog.png'))
        downloads = []
        page.once('download', lambda d: downloads.append(d))
        with page.expect_response(lambda r: '/export' in r.url and r.request.method == 'GET',
                                  timeout=timeout_ms) as ri:
            dlg.locator('button:has-text("确 定"), button:has-text("确定")').first.click()
        resp = ri.value
        http_st, ctype = resp.status, resp.headers.get('content-type', '')
        if http_st != 200 or 'json' in ctype.lower():
            # 后端已明确返回错误（如 504 TIMEOUT），不必再等 download 事件
            try:
                body = resp.text()[:300]
            except Exception:
                body = ''
            return {'download_ok': False, 'seconds': round(time.time() - t0, 3),
                    'http': http_st, 'content_type': ctype, 'error_body': body}
        if downloads:
            download = downloads[0]
        else:
            with page.expect_download(timeout=15000) as di:
                pass
            download = di.value
        path = os.path.join(EXPORTS, f'front-{tag}.xlsx')
        download.save_as(path)
        secs = time.time() - t0

        size = os.path.getsize(path)
        rec = {'download_ok': True, 'seconds': round(secs, 3), 'bytes': size,
               'file': f'exports/front-{tag}.xlsx'}
        if size < 4096:
            with open(path, 'rb') as f:
                raw = f.read(300)
            rec['small_file_preview'] = raw.decode('utf-8', 'replace')
        try:
            rec['xlsx_rows'] = parse_xlsx(path)
        except Exception as ex:
            rec['xlsx_rows'] = None
            rec['parse_error'] = str(ex)[:160]
        return rec
    except Exception as e:
        return {'download_ok': False, 'seconds': round(time.time() - t0, 3),
                'error': str(e)[:200]}
    finally:
        _close_export_dialog(page, dlg)


def run_menu(page, menu_path, api_part, tag, plate, sec_info):
    page.goto(BASE + menu_path, wait_until='networkidle', timeout=60000)
    page.wait_for_timeout(1500)
    record(f'{tag}_page_open', url=page.url,
           has_plate_input=page.locator('input[placeholder="请输入车牌号"]').count() > 0)

    # 1) 车牌 + 90d
    fill_date(page, T0, T1)
    page.fill('input[placeholder="请输入车牌号"]', plate)
    dt, st, body = wait_response(page, api_part, lambda: page.click('button:has-text("搜索")'))
    wait_mask(page)
    page.wait_for_timeout(400)
    rows = table_rows(page)
    record(f'{tag}_plate_90d', seconds=round(dt, 3), http=st, code=(body or {}).get('code'),
           total=(body or {}).get('total'), page_rows=len(rows), total_text=total_text(page))
    page.screenshot(path=os.path.join(SHOTS, f'{tag}-plate-90d.png'))

    # 2) 纯时间 7d（多条件中的宽条件）
    fill_date(page, W7_0, W7_1)
    page.fill('input[placeholder="请输入车牌号"]', '')
    dt, st, body = wait_response(page, api_part, lambda: page.click('button:has-text("搜索")'))
    wait_mask(page)
    page.wait_for_timeout(400)
    rows = table_rows(page)
    record(f'{tag}_time_7d', seconds=round(dt, 3), http=st, code=(body or {}).get('code'),
           total=(body or {}).get('total'), page_rows=len(rows), total_text=total_text(page))

    # 3) 路段 + 门架 + 90d + 导出
    fill_date(page, T0, T1)
    ok, detail = try_section_gantry(page, sec_info['section_label'], sec_info['gantry_name'])
    record(f'{tag}_section_gantry_ui_select', ok=ok, detail=detail)
    if ok:
        dt, st, body = wait_response(page, api_part, lambda: page.click('button:has-text("搜索")'))
        wait_mask(page)
        page.wait_for_timeout(500)
        rows = table_rows(page)
        first = rows[0].inner_text().replace('\n', ' | ')[:160] if rows else ''
        record(f'{tag}_gantry_section_90d', seconds=round(dt, 3), http=st, code=(body or {}).get('code'),
               total=(body or {}).get('total'), page_rows=len(rows),
               total_text=total_text(page), first_row=first)
        page.screenshot(path=os.path.join(SHOTS, f'{tag}-gantry-90d.png'))
        if body and (body.get('total') or 0) and (body.get('code') in (200, None)):
            exp = ui_export(page, tag + '-gantry-90d')
            record(f'{tag}_export_ui_gantry_90d', **exp)
            page.wait_for_timeout(1000)
            # 90d 若因后端 30s 读超时未拿到有效 xlsx，补一组 1d 小结果集 UI 导出以验证真实 xlsx 链路
            if not exp.get('xlsx_rows'):
                fill_date(page, D0, D1)
                dt2, st2, body2 = wait_response(page, api_part, lambda: page.click('button:has-text("搜索")'))
                wait_mask(page)
                record(f'{tag}_gantry_section_1d_for_export', seconds=round(dt2, 3), http=st2,
                       total=(body2 or {}).get('total'))
                if body2 and (body2.get('total') or 0):
                    exp2 = ui_export(page, tag + '-gantry-1d')
                    record(f'{tag}_export_ui_gantry_1d', **exp2)
        else:
            record(f'{tag}_export_ui_skipped', reason='query total=0 or error')
    else:
        page.screenshot(path=os.path.join(SHOTS, f'{tag}-gantry-select-failed.png'))


def main():
    os.makedirs(SHOTS, exist_ok=True)
    os.makedirs(EXPORTS, exist_ok=True)
    samples = json.load(open(os.path.join(OUT, 'perf-results.json'), encoding='utf-8'))['samples']
    token = admin_token()
    sec_info = pick_ui_section_gantry(samples, token)
    log(f'UI chosen section/gantry: {sec_info}')
    results.append({'name': 'ui_section_gantry_choice', 'choice': sec_info})
    if not sec_info:
        raise RuntimeError('未能在下拉中选出有数据的门架')
    # 下拉输入匹配用 sectionName 全称（try_section_gantry 内做 == 或 in）
    trail_plate = samples.get('trail_plate') or samples['plate']
    snapshot_plate = samples['plate']

    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True, args=['--no-sandbox', '--disable-dev-shm-usage'])
        ctx = browser.new_context(viewport={'width': 1600, 'height': 900}, accept_downloads=True)
        page = ctx.new_page()
        captcha = {}
        bad = []
        console_errors = []
        slow_calls = []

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
        page.on('console', lambda m: console_errors.append(m.text[:200]) if m.type == 'error' else None)

        page.goto(BASE + '/login', wait_until='networkidle', timeout=60000)
        for _ in range(40):
            if captcha.get('uuid'):
                break
            time.sleep(0.2)
        code = redis_get('captcha_codes:' + captcha.get('uuid', ''))
        page.fill('input[placeholder="账号"]', 'admin')
        page.fill('input[placeholder="密码"]', 'Admin@12345')
        page.fill('input[placeholder="验证码"]', code)
        page.click('button:has-text("登 录"), button:has-text("登录")')
        page.wait_for_timeout(3000)
        record('login', ok='/index' in page.url or page.url.rstrip('/') != BASE + '/login', url=page.url)

        run_menu(page, '/check/snapshotflow', '/base/snapshotflow/list', 'snapshot', snapshot_plate, sec_info)
        run_menu(page, '/check/feerecords', '/base/feerecords/list', 'fee', snapshot_plate, sec_info)

        # ---------- 车辆历史轨迹 /car/routeinfo ----------
        page.goto(BASE + '/car/routeinfo', wait_until='domcontentloaded', timeout=60000)
        page.wait_for_timeout(2500)
        for label, t0, t1 in [('90d', T0, T1), ('7d', W7_0, W7_1)]:
            fill_date(page, t0, t1)
            page.fill('input[placeholder="请输入车辆"]', trail_plate)
            dt, st, body = wait_response(page, '/manager/cartrackinfo/listByCarByTime',
                                         lambda: page.click('button:has-text("搜索")'))
            page.wait_for_timeout(2500)
            rows = (body or {}).get('rows') or []
            trail_counts = [len(r.get('trailList') or []) for r in rows]
            raod_counts = [len(r.get('raodTrailList') or []) for r in rows]
            record(f'routeinfo_plate_{label}', seconds=round(dt, 3), http=st,
                   code=(body or {}).get('code'), total=(body or {}).get('total'),
                   rows=len(rows), trail_list_counts=trail_counts,
                   raod_list_counts=raod_counts,
                   markers_list_count=page.locator('.markers_list').count(),
                   has_map_canvas=page.locator('canvas, .amap-container').count() > 0)
            page.screenshot(path=os.path.join(SHOTS, f'routeinfo-plate-{label}.png'))

        record('network_4xx_5xx', count=len(bad), items=bad[:10])
        record('console_errors', count=len(console_errors), items=console_errors[:10])
        record('slow_dev_api_calls', count=len(slow_calls), items=slow_calls[:20])

        browser.close()

    with open(os.path.join(OUT, 'frontend-perf.json'), 'w', encoding='utf-8') as f:
        json.dump({'base': BASE, 'ui_section_gantry': sec_info, 'results': results}, f,
                  ensure_ascii=False, indent=2)
    log('DONE -> ' + os.path.join(OUT, 'frontend-perf.json'))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
