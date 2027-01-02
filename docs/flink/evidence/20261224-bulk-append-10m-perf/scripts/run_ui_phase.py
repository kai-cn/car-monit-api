import json, time, os, subprocess, urllib.request
from pathlib import Path
from playwright.sync_api import sync_playwright

EV = os.environ.get('PERF_EV_DIR') or str(Path(__file__).resolve().parent.parent)
BE = os.environ.get('BE_BASE_URL', 'http://127.0.0.1:9989')
FRONT = os.environ.get('FRONT_BASE_URL', 'http://127.0.0.1:8080')
FRONT_HOST = FRONT.split('://', 1)[-1]
BE_USER = os.environ.get('BE_USER', 'admin')
BE_PASS = os.environ.get('BE_PASS', 'Admin@123')
PG_HOST = os.environ.get('PGHOST', '127.0.0.1')
PG_USER = os.environ.get('PGUSER', 'postgres')
PG_DB = os.environ.get('PGDATABASE', 'traffic')
req = urllib.request.Request(BE + '/login', data=json.dumps({'username': BE_USER, 'password': BE_PASS}).encode(),
                             headers={'Content-Type': 'application/json'}, method='POST')
token = json.loads(urllib.request.urlopen(req, timeout=20).read().decode())['token']

cases = json.load(open(f'{EV}/cases.json'))['cases']


def pg(sql):
    return subprocess.check_output(['psql', '-h', PG_HOST, '-U', PG_USER, '-d', PG_DB, '-At', '-c', sql],
                                   env=dict(os.environ, PGPASSWORD=os.environ.get('PGPASSWORD', 'postgres'))).decode().strip()

out={'phase':'after-ui','totalRowsNote':'jl_data01 snapshot ~10.05M / fee ~10.05M（另有在线 Flink 小幅增量）','cases':[],'pageErrors':[]}

with sync_playwright() as p:
    browser=p.chromium.launch(headless=True, args=['--no-sandbox'])
    ctx=browser.new_context(viewport={'width':1600,'height':1000})
    ctx.add_cookies([{'name':'xmgl-zbgl-token','value':token,'url':FRONT}])
    page=ctx.new_page()
    page.on('pageerror', lambda e: out['pageErrors'].append(str(e)))
    net_events=[]
    def on_resp(resp):
        try:
            if ('/base/snapshotflow/list' in resp.url or '/base/feerecords/list' in resp.url) and FRONT_HOST in resp.url:
                ev={'url':resp.url,'status':int(resp.status),'tEpoch':time.time()}
                try:
                    j=resp.json()
                    ev.update({'code':j.get('code'),'msg':j.get('msg'),'total':j.get('total'),'rowsLen':len(j.get('rows') or [])})
                except Exception as e:
                    ev['parseErr']=str(e)[:60]
                net_events.append(ev)
        except Exception:
            pass
    page.on('response', on_resp)

    visited=set()
    for c in cases:
        pgkey='snapshotflow' if c['kind']=='snap' else 'feerecords'
        if pgkey not in visited:
            page.goto(f'{FRONT}/check/{pgkey}', wait_until='domcontentloaded', timeout=60000)
            page.wait_for_timeout(8000)
            visited.add(pgkey)
        page.evaluate("""(p) => {
            let vm = null;
            const all = document.querySelectorAll('*');
            for (const e of all) {
                if (e.__vue__ && e.__vue__.queryParams && typeof e.__vue__.getList === 'function') { vm = e.__vue__; break; }
            }
            if (!vm) throw new Error('vm not found');
            window.__vm = vm;
            vm.queryParams.sectionCode = [];
            vm.queryParams.code = [];
            vm.queryParams.platenumber = '';
            vm.queryParams.vehicleplate = '';
            vm.fetchList.listQuery.page = 1;
            Object.assign(vm.queryParams, p);
        }""", c['uiParams'])
        net_events.clear()
        t0m=time.monotonic()
        t0e=time.time()
        page.locator('button:has-text("搜索")').first.click()
        outcome='timeout25s'
        toast_at_18s=[]
        # Break on success once mask hidden; on non-200 business code wait 1.8s to observe toast/stuck spinner then break
        while time.monotonic()-t0m < 25.0:
            time.sleep(0.1)
            masks=page.evaluate("Array.from(document.querySelectorAll('.el-loading-mask')).filter(e=>e.offsetParent!==null).length")
            if net_events:
                n0=net_events[-1]
                if n0.get('code')==200 and masks==0:
                    time.sleep(0.15)
                    outcome='settled'
                    break
                if n0.get('code')!=200:
                    elapsed_since_resp=(time.time()-n0['tEpoch'])
                    if elapsed_since_resp>=1.8:
                        toast_at_18s=page.evaluate("Array.from(document.querySelectorAll('.el-message')).filter(e=>e.offsetParent!==null).map(e=>e.innerText)")
                        outcome='business-error-returned'
                        break
        settled_ms=round((time.monotonic()-t0m)*1000,1)
        state=page.evaluate("""() => ({
            total: window.__vm ? window.__vm.fetchList.total : null,
            listLen: window.__vm && window.__vm.fetchList.list ? window.__vm.fetchList.list.length : null,
            pageLoading: window.__vm ? window.__vm.loading : null,
            paginationText: (document.querySelector('.el-pagination__total')||{}).innerText || null
        })""")
        first_net_ms=round((net_events[0]['tEpoch']-t0e)*1000,1) if net_events else None
        failed=any(n.get('code')!=200 for n in net_events) or outcome!='settled'
        cancelled=0
        if failed:
            # Let 30s circuit breaker cool down; cancel API queries still running on PG from our timed-out request
            time.sleep(33)
            cancelled=int(pg("""select count(pg_cancel_backend(pid)) from pg_stat_activity
                where datname='traffic' and state='active' and pid<>pg_backend_pid() and now()-query_start > interval '20 seconds'
                and (query like '%ods_rt_szdn_snapshot_flow_addcode%' or query like '%ods_lwzxsfsj_fee_records_01%');""") or '0')
            time.sleep(1)
        rec={'key':c['key'],'menu':c['menu'],'label':c['label'],'uiParams':c['uiParams'],
             'groundTruthCount':c['groundTruthCount'],'outcome':outcome,'uiObservedMs':settled_ms,
             'firstNetMs':first_net_ms,'uiState':state,'toasts':toast_at_18s,'network':list(net_events),
             'cooldownSec':33 if failed else 0,'cancelledLingeringPgQueries':cancelled}
        out['cases'].append(rec)
        print(f"[UI {c['key']}] outcome={outcome} firstNet={first_net_ms}ms uiObs={settled_ms}ms GT={c['groundTruthCount']} uiTotal={state['total']} loading={state['pageLoading']} net={[(n.get('httpStatus') if 'httpStatus' in n else n.get('status'),n.get('code'),n.get('total'),n.get('msg')) for n in net_events]} toast={toast_at_18s} cancelPg={cancelled}", flush=True)
        page.screenshot(path=f"{EV}/screenshots/after-{c['key']}.png")

    # Extra: natural rapid clicking on S1 (no cooldown) to observe real circuit breaker cascade
    rapid=[]
    page.goto(f'{FRONT}/check/snapshotflow', wait_until='domcontentloaded', timeout=60000)
    page.wait_for_timeout(7000)
    c_s1=cases[1]
    page.evaluate("""(p) => {
        let vm=null; for(const e of document.querySelectorAll('*')){ if(e.__vue__ && e.__vue__.queryParams && typeof e.__vue__.getList==='function'){vm=e.__vue__;break;} }
        window.__vm=vm; Object.assign(vm.queryParams,p); vm.queryParams.sectionCode=[]; vm.queryParams.code=[];
    }""", {'platenumber':'','applyTime1':c_s1['uiParams']['applyTime1'],'applyTime2':c_s1['uiParams']['applyTime2']})
    for i in range(6):
        net_events.clear()
        t0m=time.monotonic()
        page.locator('button:has-text("搜索")').first.click()
        deadline=t0m+20
        while time.monotonic()<deadline and not net_events:
            time.sleep(0.1)
        if net_events:
            time.sleep(0.5)
        net=net_events[0] if net_events else None
        rapid.append({'click':i+1,'wallMs':round((time.monotonic()-t0m)*1000,1),
                      'code':net.get('code') if net else None,'msg':net.get('msg') if net else None})
        print('RAPID',rapid[-1],flush=True)
        # ensure previous mask state doesn't block button (Playwright clicks anyway if mask covers? if mask covers click raises timeout -> catch)
        time.sleep(1)
    json.dump({'rapidClicks':rapid}, open(f'{EV}/ui-rapid-clicks.json','w'), ensure_ascii=False, indent=2)
    out['rapidClicks']=rapid
    json.dump(out, open(f'{EV}/ui-after.json','w'), ensure_ascii=False, indent=2)
    browser.close()
