#!/usr/bin/env python3
"""复现「业务码非 200 时前端 toast + loading 卡死 + 保留旧结果」状态证明。

默认取 cases.json 中 snap-S1-fullday-time-only 的时间窗（可用 PROBE_CASE 覆盖）。
输出：<EV>/ui-error-state-proof.json、<EV>/screenshots/after-error-toast-and-stuck-loading.png
"""
import json
import os
import subprocess
import urllib.request
from pathlib import Path

from playwright.sync_api import sync_playwright

EV = os.environ.get('PERF_EV_DIR') or str(Path(__file__).resolve().parent.parent)
BE = os.environ.get('BE_BASE_URL', 'http://127.0.0.1:9989')
FRONT = os.environ.get('FRONT_BASE_URL', 'http://127.0.0.1:8080')
BE_USER = os.environ.get('BE_USER', 'admin')
BE_PASS = os.environ.get('BE_PASS', 'Admin@123')
PROBE_CASE = os.environ.get('PROBE_CASE', 'snap-S1-fullday-time-only')
PG_HOST = os.environ.get('PGHOST', '127.0.0.1')
PG_USER = os.environ.get('PGUSER', 'postgres')
PG_DB = os.environ.get('PGDATABASE', 'traffic')
PG_ENV = dict(os.environ, PGPASSWORD=os.environ.get('PGPASSWORD', 'postgres'))


def login():
    req = urllib.request.Request(BE + '/login',
                                 data=json.dumps({'username': BE_USER, 'password': BE_PASS}).encode(),
                                 headers={'Content-Type': 'application/json'}, method='POST')
    return json.loads(urllib.request.urlopen(req, timeout=20).read().decode())['token']


def main():
    os.makedirs(f'{EV}/screenshots', exist_ok=True)
    token = login()
    params = {'platenumber': '', 'applyTime1': '2026-12-24 00:00:00', 'applyTime2': '2026-12-24 23:59:59',
              'sectionCode': [], 'code': []}
    try:
        cases = json.load(open(f'{EV}/cases.json'))['cases']
        c = next(x for x in cases if x['key'] == PROBE_CASE)
        params.update(c['uiParams'])
    except Exception as e:
        print('fallback to default window:', e)

    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True, args=['--no-sandbox'])
        ctx = browser.new_context(viewport={'width': 1600, 'height': 1000})
        ctx.add_cookies([{'name': 'xmgl-zbgl-token', 'value': token, 'url': FRONT}])
        page = ctx.new_page()
        page.goto(FRONT + '/check/snapshotflow', wait_until='domcontentloaded', timeout=60000)
        page.wait_for_timeout(8000)
        page.evaluate("""(p) => {
            let vm=null; for(const e of document.querySelectorAll('*')){ if(e.__vue__ && e.__vue__.queryParams && typeof e.__vue__.getList==='function'){vm=e.__vue__;break;} }
            window.__vm=vm;
            vm.queryParams.sectionCode=[]; vm.queryParams.code=[]; vm.queryParams.platenumber='';
            Object.assign(vm.queryParams,{platenumber:'',applyTime1:p.applyTime1,applyTime2:p.applyTime2,sectionCode:[],code:[]});
        }""", params)
        page.locator('button:has-text("搜索")').first.click()
        page.wait_for_function(
            "Array.from(document.querySelectorAll('.el-message')).some(e => e.getBoundingClientRect().height > 0)",
            timeout=12000)
        state = page.evaluate("""() => ({
            toasts: Array.from(document.querySelectorAll('.el-message')).filter(e=>e.getBoundingClientRect().height>0).map(e=>e.innerText),
            loadingMaskVisible: Array.from(document.querySelectorAll('.el-loading-mask')).some(e=>e.getBoundingClientRect().height>0),
            pageLoadingFlag: window.__vm.loading
        })""")
        print('error screenshot state', json.dumps(state, ensure_ascii=False))
        json.dump(state, open(f'{EV}/ui-error-state-proof.json', 'w'), ensure_ascii=False, indent=2)
        page.screenshot(path=f'{EV}/screenshots/after-error-toast-and-stuck-loading.png')
        browser.close()

    # 清理本次探测触发的遗留慢查询
    subprocess.run(['psql', '-h', PG_HOST, '-U', PG_USER, '-d', PG_DB, '-q', '-c',
                    """select pg_cancel_backend(pid) from pg_stat_activity where datname='traffic' and state='active'
                       and pid<>pg_backend_pid() and now()-query_start > interval '15 seconds'
                       and (query like '%ods_rt_szdn_snapshot_flow_addcode%' or query like '%ods_lwzxsfsj_fee_records_01%');"""],
                   env=PG_ENV, capture_output=True)


if __name__ == '__main__':
    main()
