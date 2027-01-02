import json, time, sys, urllib.request, os, subprocess
from pathlib import Path
from playwright.sync_api import sync_playwright

mode = sys.argv[1] if len(sys.argv) > 1 else 'baseline'  # baseline | after
EV = os.environ.get('PERF_EV_DIR') or str(Path(__file__).resolve().parent.parent)
BE = os.environ.get('BE_BASE_URL', 'http://127.0.0.1:9989')
FRONT = os.environ.get('FRONT_BASE_URL', 'http://127.0.0.1:8080')
FRONT_HOST = FRONT.split('://', 1)[-1]
BE_USER = os.environ.get('BE_USER', 'admin')
BE_PASS = os.environ.get('BE_PASS', 'Admin@123')
PG_HOST = os.environ.get('PGHOST', '127.0.0.1')
PG_USER = os.environ.get('PGUSER', 'postgres')
PG_DB = os.environ.get('PGDATABASE', 'traffic')
os.makedirs(f'{EV}/screenshots', exist_ok=True)

req = urllib.request.Request(BE + '/login', data=json.dumps({'username': BE_USER, 'password': BE_PASS}).encode(),
                             headers={'Content-Type': 'application/json'}, method='POST')
token = json.loads(urllib.request.urlopen(req, timeout=20).read().decode())['token']

def pg(sql):
    return subprocess.check_output(['psql','-h',PG_HOST,'-U',PG_USER,'-d',PG_DB,'-At','-c',sql],
                                   env=dict(os.environ,PGPASSWORD=os.environ.get('PGPASSWORD','postgres'))).decode().strip()

sec_rows=pg("""select sectioncode from jl_data01.ods_rt_szdn_snapshot_flow_addcode
               where sectioncode is not null group by 1 order by count(*) desc limit 2;""").splitlines()
secs=[s for s in sec_rows if s]
conds=' OR '.join([f"sectioncode='{s}'" for s in secs])
g_rows=pg(f"select gantrycode from jl_data01.ods_rt_szdn_snapshot_flow_addcode where {conds} and gantrycode is not null group by 1 order by count(*) desc limit 2;").splitlines()
gantry_codes=[g for g in g_rows if g]
# Pick a mid-frequency plate within today window so it exists with moderate count
plate=pg("""select platenumber from jl_data01.ods_rt_szdn_snapshot_flow_addcode
            where snapshottime >= current_date group by 1 having count(*) >= 2 and count(*) < 200
            order by count(*) desc limit 1;""").strip() or pg("select platenumber from jl_data01.ods_rt_szdn_snapshot_flow_addcode where platenumber is not null limit 1;").strip()
now_s=pg("select to_char(now(),'YYYY-MM-DD HH24:MI:SS');").strip()
day_s=pg("select to_char(date_trunc('day',now()),'YYYY-MM-DD HH24:MI:SS');").strip()
h1_s=pg("select to_char(now() - interval '1 hour','YYYY-MM-DD HH24:MI:SS');").strip()

print(f'[{mode}] secs={secs} gantry={gantry_codes} plate={plate} dayStart={day_s} now={now_s} h1={h1_s}', flush=True)

cases=[
  {'key':'snap-S1-time-only','page':'snapshotflow','label':'仅时间范围（当天00:00至当前）',
   'params':{'platenumber':'','applyTime1':day_s,'applyTime2':now_s,'sectionCode':[],'code':[]}},
  {'key':'snap-S2-time-sec-gantry','page':'snapshotflow','label':'时间窗+多路段+多门架',
   'params':{'platenumber':'','applyTime1':day_s,'applyTime2':now_s,'sectionCode':secs,'code':gantry_codes}},
  {'key':'snap-S3-exact-plate-sec','page':'snapshotflow','label':'时间窗+完整车牌+路段',
   'params':{'platenumber':plate,'applyTime1':day_s,'applyTime2':now_s,'sectionCode':secs[:1],'code':[]}},
  {'key':'snap-S4-1h-partial-plate-gantry','page':'snapshotflow','label':'近1小时+车牌片段+门架',
   'params':{'platenumber':plate[:5],'applyTime1':h1_s,'applyTime2':now_s,'sectionCode':[],'code':gantry_codes[:1]}},
  {'key':'fee-F1-time-only','page':'feerecords','label':'仅交易时间范围（当天00:00至当前）',
   'params':{'vehicleplate':'','inApplyTime1':day_s,'inApplyTime2':now_s,'sectionCode':[],'code':[]}},
  {'key':'fee-F2-time-sec-gantry','page':'feerecords','label':'时间窗+多路段+多门架',
   'params':{'vehicleplate':'','inApplyTime1':day_s,'inApplyTime2':now_s,'sectionCode':secs,'code':gantry_codes}},
  {'key':'fee-F3-exact-plate-sec','page':'feerecords','label':'时间窗+完整车牌+路段',
   'params':{'vehicleplate':plate,'inApplyTime1':day_s,'inApplyTime2':now_s,'sectionCode':secs[:1],'code':[]}},
  {'key':'fee-F4-1h-partial-plate-gantry','page':'feerecords','label':'近1小时+车牌片段+门架',
   'params':{'vehicleplate':plate[:5],'inApplyTime1':h1_s,'inApplyTime2':now_s,'sectionCode':[],'code':gantry_codes[:1]}},
]

out={'phase':mode,'context':{'secs':secs,'gantryCodes':gantry_codes,'plate':plate,'dayStart':day_s,'now':now_s,'hourAgo':h1_s},
     'cases':[]}

def pg_active_queries():
    try:
        return int(pg("select count(*) from pg_stat_activity where datname='traffic' and state='active' and query ilike '%ods_%' and pid<>pg_backend_pid();") or '0')
    except Exception:
        return -1

with sync_playwright() as p:
    browser=p.chromium.launch(headless=True, args=['--no-sandbox'])
    ctx=browser.new_context(viewport={'width':1600,'height':1000})
    ctx.add_cookies([{'name':'xmgl-zbgl-token','value':token,'url':FRONT}])
    page=ctx.new_page()
    page_errors=[]
    page.on('pageerror', lambda e: page_errors.append(str(e)))
    net_events=[]
    def on_resp(resp):
        try:
            if ('/base/snapshotflow/list' in resp.url or '/base/feerecords/list' in resp.url) and FRONT_HOST in resp.url:
                ev={'url':resp.url,'status':int(resp.status),'tEpoch':time.time()}
                try:
                    j=resp.json()
                    ev['tBodyMs']=(time.time()-ev['tEpoch'])*1000
                    ev.update({'code':j.get('code'),'msg':j.get('msg'),'total':j.get('total'),
                               'rowsLen':len(j.get('rows') or [])})
                except Exception as e:
                    ev['parseErr']=str(e)[:60]
                net_events.append(ev)
        except Exception:
            pass
    page.on('response', on_resp)

    visited=set()
    for c in cases:
        pgkey=c['page']
        if pgkey not in visited:
            url=f'{FRONT}/check/{pgkey}'
            page.goto(url, wait_until='domcontentloaded', timeout=60000)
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
        }""", c['params'])
        net_events.clear()
        t0m=time.monotonic()
        t0e=time.time()
        page.locator('button:has-text("搜索")').first.click()
        got_resp=False
        loading_stuck=True
        ui_settled_ms=None
        deadline=t0m+25.0
        while time.monotonic()<deadline:
            time.sleep(0.1)
            masks=page.evaluate("Array.from(document.querySelectorAll('.el-loading-mask')).filter(e=>e.offsetParent!==null).length")
            if net_events: got_resp=True
            if masks==0 and got_resp:
                time.sleep(0.15)
                ui_settled_ms=round((time.monotonic()-t0m)*1000,1)
                loading_stuck=False
                break
        # wait a tiny moment for any last in-flight second request (retry) if already failed
        if net_events and not loading_stuck:
            pass
        time.sleep(0.5)
        net_done=round((time.time()-t0e)*1000,1)
        first_net=net_events[0] if net_events else None
        first_net_ms=round((first_net['tEpoch']-t0e)*1000,1) if first_net else None
        state=page.evaluate("""() => ({
            total: window.__vm ? window.__vm.fetchList.total : null,
            listLen: window.__vm && window.__vm.fetchList.list ? window.__vm.fetchList.list.length : null,
            pageLoading: window.__vm ? window.__vm.loading : null,
            paginationText: (document.querySelector('.el-pagination__total')||{}).innerText || null
        })""")
        toasts=page.locator('.el-message').all_inner_texts()
        # toasts last 3s; capture visible ones
        visible_toasts=page.evaluate("Array.from(document.querySelectorAll('.el-message')).filter(e=>e.offsetParent!==null).map(e=>e.innerText)")
        failed=loading_stuck or (first_net is not None and first_net.get('code') not in (200,None))
        pg_active_before_cooldown=pg_active_queries()
        cooldown_ms=0
        if failed:
            c0=time.monotonic()
            # wait 32s for circuit breaker (30s) and PG in-flight queries to drain (up to max 70s)
            page.wait_for_timeout(32000)
            extra=0
            while extra<38 and pg_active_queries()>1:
                page.wait_for_timeout(2000); extra+=2
            cooldown_ms=round((time.monotonic()-c0)*1000,0)
        rec={**c,'firstNetMs':first_net_ms,'uiSettledMs':ui_settled_ms,'loadingStuckAfter25s':loading_stuck,
             'uiState':state,'visibleToasts':visible_toasts,'network':list(net_events),
             'pgActiveQueriesBeforeCooldown':pg_active_before_cooldown,'cooldownMs':cooldown_ms}
        out['cases'].append(rec)
        print(f"[{c['key']}] firstNetMs={first_net_ms} uiSettledMs={ui_settled_ms} stuck={loading_stuck} ui={state} net={[(n.get('status'),n.get('code'),n.get('total'),n.get('msg')) for n in net_events]} cooldownMs={cooldown_ms}", flush=True)
        page.screenshot(path=f"{EV}/screenshots/{mode}-{c['key']}.png")

    out['pageErrors']=page_errors
    json.dump(out, open(f'{EV}/ui-{mode}.json','w'), ensure_ascii=False, indent=2)
    browser.close()
