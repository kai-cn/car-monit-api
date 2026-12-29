#!/usr/bin/env python3
import json
from collections import Counter
from diff_rows import load

def rowdicts(path, table):
    cols, rows = load(path, table)
    return cols, [dict(zip(cols, r)) for r in rows]

# snapshot diff
for table in ['ods_rt_szdn_snapshot_flow_addcode', 'ods_lwzxsfsj_fee_records_01']:
    print('\n########', table)
    cn, rn = rowdicts('/tmp/api_latest.json', table)
    co, ro = rowdicts('/tmp/api_1130.json', table)
    cb, rb = rowdicts('/tmp/backend.json', table)
    print('rows api_new/old/be:', len(rn), len(ro), len(rb))
    # identify key columns uniqueness
    for k in ['big_id','datauuid','cid','tradeid','passid','transno','gantryid','entollstationhex','platenumber']:
        if k in cn:
            un = len(set(str(r[k]) for r in rn))
            print(f'  {k}: distinct_new={un}')
    # compare by big_id? check overlap
    for k in ['big_id','datauuid','tradeid','passid','cid']:
        if k in cn:
            sn=set(str(r[k]) for r in rn); so=set(str(r[k]) for r in ro); sb=set(str(r[k]) for r in rb)
            print(f'  key {k}: new&old={len(sn&so)} new-only={len(sn-so)} old-only={len(so-sn)} new&be={len(sn&sb)}')
    # print a few new-only and old-only rows summarized
    k='datauuid' if 'datauuid' in cn else ('tradeid' if 'tradeid' in cn else 'big_id')
    sn=set(str(r[k]) for r in rn); so=set(str(r[k]) for r in ro)
    newonly=[r for r in rn if str(r[k]) not in so]
    oldonly=[r for r in ro if str(r[k]) not in sn]
    print(f'  using key {k}: newonly={len(newonly)} oldonly={len(oldonly)}')
    showcols=[c for c in ['big_id','datauuid','tradeid','passid','cid','platenumber','vehicleplate','entime','extime','snapshottime','entollstationhex','entollstationid','gantryhex','gantryid','tollcode','gantrycode','transtime','loadtime','fee','payfee'] if c in cn]
    for label, arr in [('newonly', newonly[:5]), ('oldonly', oldonly[:5])]:
        print(f'  {label} samples:')
        for r in arr:
            print('   ', {c: r[c] for c in showcols})
