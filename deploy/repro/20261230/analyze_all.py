#!/usr/bin/env python3
import json
from collections import Counter
from diff_rows import load, parse_row

def rd(path, table):
    cols, rows = load(path, table)
    return cols, [dict(zip(cols, r)) for r in rows]

# 1. snapshot common equality
cn, rn = rd('/tmp/api_latest.json','ods_rt_szdn_snapshot_flow_addcode')
co, ro = rd('/tmp/api_1130.json','ods_rt_szdn_snapshot_flow_addcode')
cb, rb = rd('/tmp/backend.json','ods_rt_szdn_snapshot_flow_addcode')
N={r['big_id']:r for r in rn}; O={r['big_id']:r for r in ro}
changed=sum(1 for k in N if N[k]!=O.get(k))
print('snapshot common content diff:', changed)
nullrows=[r for r in ro if r['big_id'] not in N]
print('snapshot removed rows:',len(nullrows),'all fields null except big_id:', all(all(v is None for c,v in r.items() if c!='big_id') for r in nullrows))
print('backend snapshot cols sample:', {c:rb[0][c] for c in ['big_id','datauuid','platenumber','snapshottime','loadtime','tollcode','gantrycode']})
print('backend snapshot distinct big_id', len(set(r['big_id'] for r in rb)), 'platenumbers', len(set(r['platenumber'] for r in rb)))
print('backend snapshot date range', min(str(r['snapshottime']) for r in rb), max(str(r['snapshottime']) for r in rb))
print('api snapshot date range', min(str(r['snapshottime']) for r in rn), max(str(r['snapshottime']) for r in rn))
print('overlap backend snapshot platenumber with api:', len(set(r['platenumber'] for r in rb)&set(r['platenumber'] for r in rn)))

# 2. fee common equality
fn, frn = rd('/tmp/api_latest.json','ods_lwzxsfsj_fee_records_01')
fo, fro = rd('/tmp/api_1130.json','ods_lwzxsfsj_fee_records_01')
fb, frb = rd('/tmp/backend.json','ods_lwzxsfsj_fee_records_01')
FN={r['big_id']:r for r in frn}; FO={r['big_id']:r for r in fro}
print('\nfee common content diff:', sum(1 for k in FO if FN[k]!=FO[k]))
newf=[FN[k] for k in FN if k not in FO]
print('fee new 300 rows entime range:', min(r['entime'] for r in newf if r['entime']), max(r['entime'] for r in newf if r['entime']))
print('fee old 1016 rows entime range:', min(r['entime'] for r in fro if r['entime']), max(r['entime'] for r in fro if r['entime']))
print('fee new rows month dist:', Counter(str(r['entime'])[:7] for r in newf).most_common())
print('fee old rows month dist:', Counter(str(r['entime'])[:7] for r in fro).most_common(8))
print('backend fee rows all in api new:', all(r['big_id'] in FN for r in frb), 'content equal:', sum(1 for r in frb if r==FN.get(r['big_id'])), '/', len(frb))
print('backend fee entime range:', min(r['entime'] for r in frb if r['entime']), max(r['entime'] for r in frb if r['entime']))

# 3. trail equality
for table in ['zdata_trail_fitting','zdata_trail_tracks','zdata_trail_unfitting']:
    print('\n###', table)
    for label,path in [('api_new','/tmp/api_latest.json'),('api_old','/tmp/api_1130.json'),('be','/tmp/backend.json')]:
        d=json.load(open(path))
        if table in d:
            print(label, 'rows', d[table]['rows'], 'cols', len(d[table]['cols']))
    try:
        c1,r1=rd('/tmp/api_latest.json',table); c2,r2=rd('/tmp/api_1130.json',table)
        print('api new==old rows exact:', r1==r2, 'cols equal:', c1==c2)
    except Exception as e: print('api compare err', e)
    d=json.load(open('/tmp/backend.json'))
    if table in d:
        c3,r3=rd('/tmp/backend.json',table)
        print('be cols:', c3)
        if table!='zdata_trail_unfitting':
            c1,r1=rd('/tmp/api_latest.json',table)
            key='cid' if table=='zdata_trail_fitting' else 'uuid'
            M={r[key]:r for r in r1}
            ov=[r for r in r3 if r.get(key) in M]
            print(f'be {len(r3)} rows; key {key} overlap with api_new:', len(ov), 'exact equal:', sum(1 for r in ov if all(M[r[key]].get(k)==v for k,v in r.items())))
            print('be sample:', {k:str(r3[0].get(k))[:40] for k in list(c3)[:12]})

# 4. new tables samples
print('\n### new API tables')
for t in ['ods_lwsf_etc_split_result_gantry','ods_lwsf_ex_cross_cpc_waste','ods_lwsf_roadtoll_change_waste','ods_lwzxsfsj_fee_station_enter_fusion_01','ods_lwzxsfsj_fee_station_exit_fusion_01','ods_rt_szdn_snapshot_flow_addcode_abnormal']:
    c,r=rd('/tmp/api_latest.json',t)
    print('\n',t,'rows',len(r),'cols',len(c))
    if r:
        print('  sample:', {k:str(v)[:60] for k,v in r[0].items() if v is not None})
        for k in ['extime','snapshottime','load_time','loadtime','tollprovinceid','vlp','platenumber','passid']:
            if k in c:
                vals=[str(x[k]) for x in r if x[k] is not None]
                print(f'  {k}: distinct={len(set(vals))} sample={vals[:3]}')
# backend same tables equality
for t in ['ods_lwsf_etc_split_result_gantry','ods_lwsf_ex_cross_cpc_waste','ods_lwsf_roadtoll_change_waste']:
    ca,ra=rd('/tmp/api_latest.json',t); cb2,rb2=rd('/tmp/backend.json',t)
    print(f'\n{t}: api vs be cols equal={ca==cb2}, rows={len(ra)}/{len(rb2)}, rows exact equal={ra==rb2}')
