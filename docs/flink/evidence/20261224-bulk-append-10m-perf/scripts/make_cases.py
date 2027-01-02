import subprocess, os, json, time
from pathlib import Path

EV=os.environ.get('PERF_EV_DIR') or str(Path(__file__).resolve().parent.parent)
PG_HOST=os.environ.get('PGHOST','127.0.0.1'); PG_USER=os.environ.get('PGUSER','postgres'); PG_DB=os.environ.get('PGDATABASE','traffic')
env=dict(os.environ, PGPASSWORD=os.environ.get('PGPASSWORD','postgres'))
def pg_timed(sql, timeout=400):
    t0=time.monotonic()
    out=subprocess.check_output(['psql','-h',PG_HOST,'-U',PG_USER,'-d',PG_DB,'-At','-v','ON_ERROR_STOP=1','-c',
        f"SET statement_timeout='360s'; {sql}"], env=env, timeout=timeout).decode().strip()
    ms=round((time.monotonic()-t0)*1000,1)
    lines=[l for l in out.splitlines() if l.strip() and not l.startswith('SET') and 'Time:' not in l]
    return '\n'.join(lines), ms

lines=pg_timed("select sectioncode||'|'||gantrycode||'|'||platenumber from jl_data01.ods_rt_szdn_snapshot_flow_addcode where sectioncode is not null and gantrycode is not null and platenumber is not null limit 1;")[0].splitlines()
vals=lines[0].split('|')
sec_a, gantry_a, plate = vals[0], vals[1], vals[2]
lines2=pg_timed("select sectioncode||'|'||gantrycode from jl_data01.ods_rt_szdn_snapshot_flow_addcode where sectioncode is not null and gantrycode is not null and sectioncode<>'"+sec_a+"' limit 200 offset 100;")[0].splitlines()
vals2=[l for l in lines2 if l.count('|')==1][-1].split('|')
sec_b, gantry_b = vals2[0], vals2[1]

DAY=os.environ.get('CASES_DAY','2026-12-24')
D0,D1=f'{DAY} 00:00:00',f'{DAY} 23:59:59'
H0,H1=f'{DAY} 12:00:00',f'{DAY} 13:00:00'
M0,M1=f'{DAY} 12:00:00',f'{DAY} 12:10:00'
cur_day=pg_timed("select to_char(date_trunc('day',now()),'YYYY-MM-DD HH24:MI:SS');")[0]
now_s=pg_timed("select to_char(now(),'YYYY-MM-DD HH24:MI:SS');")[0]

ctx={'secA':sec_a,'secB':sec_b,'gantryA':gantry_a,'gantryB':gantry_b,'plate':plate,
     'dayFullStart':D0,'dayFullEnd':D1,'hStart':H0,'hEnd':H1,'mStart':M0,'mEnd':M1,
     'uiDefaultStart':cur_day,'uiDefaultEnd':now_s}

specs=[
  ('snap-S0-ui-default-day','门架牌识查询','/base/snapshotflow/list','UI默认当天00:00至当前（仅时间）','snap',
   f"t.snapshottime >= '{cur_day}' AND t.snapshottime <= '{now_s}'",None,
   {'platenumber':'','applyTime1':cur_day,'applyTime2':now_s,'sectionCode':[],'code':[]},
   {'applyTime1':cur_day,'applyTime2':now_s}),
  ('snap-S1-fullday-time-only','门架牌识查询','/base/snapshotflow/list','完整日2026-12-24时间范围（仅时间）','snap',
   f"t.snapshottime >= '{D0}' AND t.snapshottime <= '{D1}'",None,
   {'platenumber':'','applyTime1':D0,'applyTime2':D1,'sectionCode':[],'code':[]},
   {'applyTime1':D0,'applyTime2':D1}),
  ('snap-S2-1h-sec-gantry','门架牌识查询','/base/snapshotflow/list','1小时时间窗+多路段(2)+多门架(2)','snap',
   f"t.snapshottime >= '{H0}' AND t.snapshottime <= '{H1}' AND (t.sectioncode = '{sec_a}' OR t.sectioncode = '{sec_b}') AND (t.gantrycode = '{gantry_a}' OR t.gantrycode = '{gantry_b}')",None,
   {'platenumber':'','applyTime1':H0,'applyTime2':H1,'sectionCode':[sec_a,sec_b],'code':[gantry_a,gantry_b]},
   {'applyTime1':H0,'applyTime2':H1,'sectionCodeStr':f'{sec_a},{sec_b}','code':f'{gantry_a},{gantry_b}'}),
  ('snap-S3-day-plate-sec','门架牌识查询','/base/snapshotflow/list','全天时间+完整车牌模糊+路段','snap',
   f"t.snapshottime >= '{D0}' AND t.snapshottime <= '{D1}' AND t.platenumber LIKE '%{plate}%' AND t.sectioncode = '{sec_a}'",None,
   {'platenumber':plate,'applyTime1':D0,'applyTime2':D1,'sectionCode':[sec_a],'code':[]},
   {'applyTime1':D0,'applyTime2':D1,'platenumber':plate,'sectionCodeStr':sec_a}),
  ('snap-S4-10m-gantry-plateprefix','门架牌识查询','/base/snapshotflow/list','10分钟窗+单门架+车牌片段','snap',
   f"t.snapshottime >= '{M0}' AND t.snapshottime <= '{M1}' AND t.platenumber LIKE '%{plate[:5]}%' AND t.gantrycode = '{gantry_a}'",None,
   {'platenumber':plate[:5],'applyTime1':M0,'applyTime2':M1,'sectionCode':[],'code':[gantry_a]},
   {'applyTime1':M0,'applyTime2':M1,'platenumber':plate[:5],'code':gantry_a}),
  ('fee-F0-ui-default-day','门架交易查询','/base/feerecords/list','UI默认当天00:00至当前（仅时间）','fee',
   None,f"t.transtime >= '{cur_day}' AND t.transtime <= '{now_s}'",
   {'vehicleplate':'','inApplyTime1':cur_day,'inApplyTime2':now_s,'sectionCode':[],'code':[]},
   {'inApplyTime1':cur_day,'inApplyTime2':now_s}),
  ('fee-F1-fullday-time-only','门架交易查询','/base/feerecords/list','完整日2026-12-24交易时间范围（仅时间）','fee',
   None,f"t.transtime >= '{D0}' AND t.transtime <= '{D1}'",
   {'vehicleplate':'','inApplyTime1':D0,'inApplyTime2':D1,'sectionCode':[],'code':[]},
   {'inApplyTime1':D0,'inApplyTime2':D1}),
  ('fee-F2-1h-sec-gantry','门架交易查询','/base/feerecords/list','1小时交易窗+多路段(2)+多门架(2)','fee',
   None,f"t.transtime >= '{H0}' AND t.transtime <= '{H1}' AND (g.section_code = '{sec_a}' OR g.section_code = '{sec_b}') AND (g.gantry_code = '{gantry_a}' OR g.gantry_code = '{gantry_b}')",
   {'vehicleplate':'','inApplyTime1':H0,'inApplyTime2':H1,'sectionCode':[sec_a,sec_b],'code':[gantry_a,gantry_b]},
   {'inApplyTime1':H0,'inApplyTime2':H1,'sectionCodeStr':f'{sec_a},{sec_b}','code':f'{gantry_a},{gantry_b}'}),
  ('fee-F3-day-plate-gantry','门架交易查询','/base/feerecords/list','全天交易时间+完整车牌模糊+门架','fee',
   None,f"t.transtime >= '{D0}' AND t.transtime <= '{D1}' AND t.vehicleplate LIKE '%{plate}%' AND g.gantry_code = '{gantry_a}'",
   {'vehicleplate':plate,'inApplyTime1':D0,'inApplyTime2':D1,'sectionCode':[],'code':[gantry_a]},
   {'inApplyTime1':D0,'inApplyTime2':D1,'vehicleplate':plate,'code':gantry_a}),
  ('fee-F4-10m-gantry-plateprefix','门架交易查询','/base/feerecords/list','10分钟交易窗+单门架+车牌片段','fee',
   None,f"t.transtime >= '{M0}' AND t.transtime <= '{M1}' AND t.vehicleplate LIKE '%{plate[:5]}%' AND g.gantry_code = '{gantry_a}'",
   {'vehicleplate':plate[:5],'inApplyTime1':M0,'inApplyTime2':M1,'sectionCode':[],'code':[gantry_a]},
   {'inApplyTime1':M0,'inApplyTime2':M1,'vehicleplate':plate[:5],'code':gantry_a}),
]

cases=[]
SNAP='jl_data01.ods_rt_szdn_snapshot_flow_addcode'
FEE='jl_data01.ods_lwzxsfsj_fee_records_01'
for key,menu,path,label,kind,ws,wf,ui_p,http_p in specs:
    w=ws if kind=='snap' else wf
    frm=f"{SNAP} t" if kind=='snap' else f"{FEE} t LEFT JOIN jl_data01.ods_szdn_gantry g ON t.gantryid = g.gantry_code"
    out,ms=pg_timed(f"SELECT count(*) FROM {frm} WHERE {w};")
    cnt_line=[l for l in out.splitlines() if l.strip().isdigit()][-1]
    gt_count=int(cnt_line)
    cases.append({'key':key,'menu':menu,'path':path,'kind':kind,'label':label,'whereSql':w,
                  'groundTruthCount':gt_count,'groundTruthCountMs':ms,
                  'uiParams':ui_p,'httpParams':http_p})
    print(key,'GT count=',gt_count,'countMs=',ms, flush=True)

json.dump({'context':ctx,'cases':cases}, open(f'{EV}/cases.json','w'), ensure_ascii=False, indent=2)
print('cases written to', f'{EV}/cases.json')
