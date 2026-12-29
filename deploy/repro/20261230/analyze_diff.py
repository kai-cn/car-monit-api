#!/usr/bin/env python3
import json
from diff_rows import load

def keyed(cols, rows, key):
    ki = cols.index(key)
    return {r[ki]: dict(zip(cols, r)) for r in rows}

def diff(label_a, a_cols, a_rows, label_b, b_cols, b_rows, key):
    A = keyed(a_cols, a_rows, key)
    B = keyed(b_cols, b_rows, key)
    print(f'\n=== {label_a} vs {label_b} by {key}: {len(A)} vs {len(B)} ===')
    only_a = sorted(set(A)-set(B))
    only_b = sorted(set(B)-set(A))
    print(f'only {label_a} ({len(only_a)}): {only_a}')
    print(f'only {label_b} ({len(only_b)}): {only_b}')
    # content diffs on common keys
    changed = []
    for k in sorted(set(A)&set(B)):
        d = {c: (A[k].get(c), B[k].get(c)) for c in set(a_cols)|set(b_cols) if A[k].get(c) != B[k].get(c)}
        if d:
            changed.append((k, d))
    print(f'common with content diff: {len(changed)}')
    for k, d in changed[:20]:
        print('  ', k, d)
    if len(changed) > 20: print(f'  ... {len(changed)-20} more')
    # id sets
    aid = sorted(set(A[k]['id'] for k in A), key=lambda x: int(x) if x and x.isdigit() else 0)
    bid = sorted(set(B[k]['id'] for k in B), key=lambda x: int(x) if x and x.isdigit() else 0)
    print('id ranges:', aid[0] if aid else None, aid[-1] if aid else None, 'vs', bid[0] if bid else None, bid[-1] if bid else None)
    return A, B

for table, key in [('ods_szdn_gantry','gantry_code'), ('ods_szdn_toll','toll_code')]:
    an_cols, an_rows = load('/tmp/api_latest.json', table)
    ao_cols, ao_rows = load('/tmp/api_1130.json', table)
    be_cols, be_rows = load('/tmp/backend.json', table)
    print('\n############', table)
    A, O = diff('api_new', an_cols, an_rows, 'api_old', ao_cols, ao_rows, key)
    # missing details from old
    only_old = sorted(set(O)-set(A))
    print(f'\nrows in api_old missing in api_new ({len(only_old)}):')
    for k in only_old:
        r = O[k]
        print(' ', k, {c: r[c] for c in ['id', key, 'gantry_name' if table=='ods_szdn_gantry' else 'toll_name', 'hex_code', 'state_code' if table=='ods_szdn_toll' else 'gantry_type'] if c in r})
    diff('api_new', an_cols, an_rows, 'backend', be_cols, be_rows, key)
    diff('api_old', ao_cols, ao_rows, 'backend', be_cols, be_rows, key)
