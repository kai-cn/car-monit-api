#!/usr/bin/env python3
"""千万级数据下前端真实浏览器实测（Playwright + dev server :8080 -> backend :9989 -> API :9902 -> PG :5433）。

覆盖：
  * /login 验证码登录
  * /check/snapshotflow 门架牌识查询：车牌+时间 90d、路段(景鹰)+门架+时间 90d
  * /check/feerecords 门架交易查询：车牌+时间 90d、路段(景鹰)+门架+时间 90d
  * /car/routeinfo 车辆历史轨迹：车牌 浙A00005 + 时间 90d
  * 导出：上述两页面导出弹窗（导入条数=10000），记录点击确定到下载完成耗时、文件大小、xlsx 行数
记录：接口耗时（click->response）、页面渲染行数、分页 total、截图、控制台错误、4xx/5xx。
结果写 frontend-perf.json + exports/*.xlsx + screenshots/*.png。
"""
import io
import json
import os
import subprocess
import sys
import time
import urllib.parse

import openpyxl
from playwright.sync_api import sync_playwright

BASE = os.environ.get('FRONT_BASE', 'http://127.0.0.1:8080')
OUT = os.environ.get('OUT_DIR', '/workspace/car-monit-api/docs/flink/evidence/20261226-opt2-10m-perf')
SHOTS = os.path.join(OUT, 'screenshots')
EXPORTS = os.path.join(OUT, 'exports')
T0 = '2025-09-01 00:00:00'
T1 = '2025-11-30 23:59:59'
PLATE = '浙A00005'

results = []


def log(msg):
    print(f"[{time.strftime('%H:%M:%S')}] {msg}", flush=True)


def record(name, **kw):
    results.append({'name': name, **kw})
    log(name + ' ' + json.dumps(kw, ensure_ascii=False))


def redis_get(key):
    return subprocess.check_output(['docker', 'exec', 'redis-single', 'redis-cli',
                                    '-h', '127.0.0.1', '-p', '6379', 'get', key]).decode().strip().strip('"')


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
    """点击动作后等待匹配响应，返回 (耗时秒, 响应状态, 响应JSON或None)。"""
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


def wait_mask(page, timeout=60000):
    """等待 element-ui 全屏 loading 遮罩消失，避免点击被拦截。"""
    try:
        page.wait_for_function(
            "() => { const m = document.querySelector('.el-loading-mask'); return !m || getComputedStyle(m).display === 'none' || m.offsetParent === null; }",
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


def try_section_gantry(page, section_name, gantry_keyword):
    """在查询表单中选择路段与门架，返回 (ok, detail)。"""
    try:
        selects = page.locator('.el-form .el-select:visible')
        n = selects.count()
        if n < 3:
            return False, f'select count={n}'
        # 路段（multiple）
        selects.nth(0).click()
        page.wait_for_timeout(500)
        opt = page.locator('.el-select-dropdown:visible .el-select-dropdown__item', has_text=section_name).first
        if opt.count() == 0:
            page.keyboard.press('Escape')
            return False, f'no section option {section_name}'
        opt.click()
        page.wait_for_timeout(1500)
        # 门架（第 3 个 select，路段变更后已加载；filterable 下拉直接输入关键字过滤）
        selects.nth(2).click()
        page.wait_for_timeout(400)
        page.keyboard.type(gantry_keyword)
        page.wait_for_timeout(1000)
        opts = page.locator('.el-select-dropdown:visible .el-select-dropdown__item')
        texts = [opts.nth(i).inner_text().strip() for i in range(min(opts.count(), 40))]
        hit = None
        for i, t in enumerate(texts):
            if gantry_keyword in t:
                hit = i
                break
        if hit is None:
            page.keyboard.press('Escape')
            return False, f'no gantry option keyword={gantry_keyword} opts={texts[:10]}'
        opts.nth(hit).click()
        page.wait_for_timeout(400)
        page.keyboard.press('Escape')
        return True, f'selected section={section_name} gantry={texts[hit]}'
    except Exception as e:
        return False, 'exception: ' + str(e)[:200]


def main():
    os.makedirs(SHOTS, exist_ok=True)
    os.makedirs(EXPORTS, exist_ok=True)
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

        # ---------- 登录 ----------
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
        record('login', ok='/index' in page.url, url=page.url)

        # ---------- 门架牌识查询 /check/snapshotflow ----------
        page.goto(BASE + '/check/snapshotflow', wait_until='networkidle', timeout=60000)
        page.wait_for_timeout(1500)
        record('snapshot_route', path='/check/snapshotflow', url=page.url,
               title=page.title(), has_form=page.locator('input[placeholder="请输入车牌号"]').count() > 0)

        # 1) 车牌 + 90d
        fill_date(page, T0, T1)
        page.fill('input[placeholder="请输入车牌号"]', PLATE)
        dt, st, body = wait_response(page, '/base/snapshotflow/list', lambda: page.click('button:has-text("搜索")'))
        wait_mask(page)
        page.wait_for_timeout(500)
        rows = table_rows(page)
        first = rows[0].inner_text().replace('\n', ' | ')[:160] if rows else ''
        record('snapshot_query_plate_90d', seconds=round(dt, 3), http=st,
               total=(body or {}).get('total'), rows=len(rows), total_text=total_text(page), first_row=first)
        page.screenshot(path=os.path.join(SHOTS, '02-snapshot-plate-90d.png'))

        # 2) 路段 + 门架 + 90d（UI 联动，若下拉无数据则如实记录）
        ok, detail = try_section_gantry(page, '景鹰', '万年互通')
        record('snapshot_section_gantry_ui_select', ok=ok, detail=detail)
        if ok:
            page.fill('input[placeholder="请输入车牌号"]', '')
            dt, st, body = wait_response(page, '/base/snapshotflow/list', lambda: page.click('button:has-text("搜索")'))
            wait_mask(page)
            page.wait_for_timeout(500)
            rows = table_rows(page)
            first = rows[0].inner_text().replace('\n', ' | ')[:160] if rows else ''
            record('snapshot_query_gantry_section_90d', seconds=round(dt, 3), http=st,
                   total=(body or {}).get('total'), rows=len(rows), total_text=total_text(page), first_row=first)
            page.screenshot(path=os.path.join(SHOTS, '03-snapshot-gantry-90d.png'))

            # 导出（弹窗 导入条数=10000）
            if not body or not (body.get('total') or 0):
                record('snapshot_export_ui_skipped', reason='query total=0 or error', body=body)
            else:
              wait_mask(page)
              page.click('button:has-text("导出")')
              page.wait_for_selector('.el-dialog:visible', timeout=15000)
              page.wait_for_timeout(500)
              dlg = page.locator('.el-dialog:visible').first
              inputs = dlg.locator('input')
              inputs.nth(0).fill('1')
              inputs.nth(1).fill('10000')
              page.keyboard.press('Enter')
              page.wait_for_timeout(300)
              page.screenshot(path=os.path.join(SHOTS, '07-snapshot-export-dialog.png'))
              t0 = time.time()
              with page.expect_download(timeout=180000) as di:
                  dlg.locator('button:has-text("确 定"), button:has-text("确定")').first.click()
              download = di.value
              path = os.path.join(EXPORTS, 'front-snapshotflow-gantry-90d.xlsx')
              download.save_as(path)
              secs = time.time() - t0
              size = os.path.getsize(path)
              try:
                  xrows = parse_xlsx(path)
              except Exception as e:
                  xrows = None
              record('snapshot_export_ui_gantry_90d', seconds=round(secs, 3), bytes=size,
                   xlsx_rows=xrows, file='exports/front-snapshotflow-gantry-90d.xlsx')
            page.wait_for_timeout(1000)
        else:
            page.screenshot(path=os.path.join(SHOTS, '03-snapshot-gantry-ui-fallback.png'))

        # ---------- 门架交易查询 /check/feerecords ----------
        page.goto(BASE + '/check/feerecords', wait_until='networkidle', timeout=60000)
        page.wait_for_timeout(1500)
        fill_date(page, T0, T1)
        page.fill('input[placeholder="请输入车牌号"]', PLATE)
        dt, st, body = wait_response(page, '/base/feerecords/list', lambda: page.click('button:has-text("搜索")'))
        wait_mask(page)
        page.wait_for_timeout(500)
        rows = table_rows(page)
        first = rows[0].inner_text().replace('\n', ' | ')[:160] if rows else ''
        record('fee_query_plate_90d', seconds=round(dt, 3), http=st,
               total=(body or {}).get('total'), rows=len(rows), total_text=total_text(page), first_row=first)
        page.screenshot(path=os.path.join(SHOTS, '04-fee-plate-90d.png'))

        ok, detail = try_section_gantry(page, '景鹰', '万年互通')
        record('fee_section_gantry_ui_select', ok=ok, detail=detail)
        if ok:
            page.fill('input[placeholder="请输入车牌号"]', '')
            dt, st, body = wait_response(page, '/base/feerecords/list', lambda: page.click('button:has-text("搜索")'))
            wait_mask(page)
            page.wait_for_timeout(500)
            rows = table_rows(page)
            first = rows[0].inner_text().replace('\n', ' | ')[:160] if rows else ''
            record('fee_query_gantry_section_90d', seconds=round(dt, 3), http=st,
                   total=(body or {}).get('total'), rows=len(rows), total_text=total_text(page), first_row=first)
            page.screenshot(path=os.path.join(SHOTS, '05-fee-gantry-90d.png'))

            if not body or not (body.get('total') or 0):
                record('fee_export_ui_skipped', reason='query total=0 or error', body=body)
                page.screenshot(path=os.path.join(SHOTS, '05-fee-gantry-query-failed.png'))
            else:
              wait_mask(page)
              page.click('button:has-text("导出")')
              page.wait_for_selector('.el-dialog:visible', timeout=15000)
              page.wait_for_timeout(500)
              dlg = page.locator('.el-dialog:visible').first
              inputs = dlg.locator('input')
              inputs.nth(0).fill('1')
              inputs.nth(1).fill('10000')
              page.keyboard.press('Enter')
              page.wait_for_timeout(300)
              t0 = time.time()
              with page.expect_download(timeout=180000) as di:
                  dlg.locator('button:has-text("确 定"), button:has-text("确定")').first.click()
              download = di.value
              path = os.path.join(EXPORTS, 'front-feerecords-gantry-90d.xlsx')
              download.save_as(path)
              secs = time.time() - t0
              size = os.path.getsize(path)
              try:
                  xrows = parse_xlsx(path)
              except Exception:
                  xrows = None
              record('fee_export_ui_gantry_90d', seconds=round(secs, 3), bytes=size,
                   xlsx_rows=xrows, file='exports/front-feerecords-gantry-90d.xlsx')
            page.wait_for_timeout(1000)
        else:
            page.screenshot(path=os.path.join(SHOTS, '05-fee-gantry-ui-fallback.png'))

        # ---------- 车辆历史轨迹 /car/routeinfo ----------
        page.goto(BASE + '/car/routeinfo', wait_until='domcontentloaded', timeout=60000)
        page.wait_for_timeout(2500)
        fill_date(page, T0, T1)
        page.fill('input[placeholder="请输入车辆"]', PLATE)
        dt, st, body = wait_response(page, '/manager/cartrackinfo/listByCarByTime',
                                     lambda: page.click('button:has-text("搜索")'))
        page.wait_for_timeout(2500)
        total = (body or {}).get('total')
        rows = (body or {}).get('rows') or []
        trail_counts = [len(r.get('trailList') or []) for r in rows]
        marker_items = page.locator('.markers_list').count()
        record('routeinfo_query_plate_90d', seconds=round(dt, 3), http=st, total=total,
               rows=len(rows), trail_list_counts=trail_counts,
               marker_items=marker_items,
               has_map_canvas=page.locator('canvas, .amap-container').count() > 0,
               body_text=page.locator('body').inner_text()[:160].replace('\n', ' '))
        page.screenshot(path=os.path.join(SHOTS, '06-routeinfo-plate-90d.png'))

        record('network_4xx_5xx', count=len(bad), items=bad[:10])
        record('console_errors', count=len(console_errors), items=console_errors[:10])
        record('slow_dev_api_calls', count=len(slow_calls), items=slow_calls[:20])

        browser.close()

    with open(os.path.join(OUT, 'frontend-perf.json'), 'w', encoding='utf-8') as f:
        json.dump({'base': BASE, 'results': results}, f, ensure_ascii=False, indent=2)
    log('DONE -> ' + os.path.join(OUT, 'frontend-perf.json'))
    return 0


if __name__ == '__main__':
    sys.exit(main())
