#!/usr/bin/env python3
import json
api_new = json.load(open('/tmp/api_latest.json'))
api_old = json.load(open('/tmp/api_1130.json'))
be = json.load(open('/tmp/backend.json'))

def show(label, a, b):
    print(f'\n=== {label} ===')
    print('only in A:', sorted(set(a)-set(b)))
    print('only in B:', sorted(set(b)-set(a)))
    print('common count:', len(set(a)&set(b)))
    print('\nrow counts common (name | A | B | delta):')
    for n in sorted(set(a)&set(b)):
        ra, rb = a[n]['rows'], b[n]['rows']
        if ra != rb:
            print(f'  {n}: {ra} vs {rb} ({ra-rb:+d})')
    print('\nunchanged:', [n for n in sorted(set(a)&set(b)) if a[n]['rows']==b[n]['rows']])

show('API latest vs API 11-30', api_new, api_old)

print('\n=== API latest vs backend (table sets) ===')
print('API only:', sorted(set(api_new)-set(be)))
print('backend only:', sorted(set(be)-set(api_new)))
print('\n=== API 11-30 vs backend (table sets) ===')
print('API only:', sorted(set(api_old)-set(be)))
print('backend only:', sorted(set(be)-set(api_old)))
print('\n=== backend ODS/flow/trail row counts ===')
for n in sorted(be):
    if n.startswith('ods_') or n.startswith('zdata_') or n.startswith('dwd_') or 'fee_' in n or n.startswith('base_config'):
        print(f'  {n}: {be[n]["rows"]} rows, cols={len(be[n]["cols"])}')
print('\n=== API latest ODS/flow/trail row counts ===')
for n in sorted(api_new):
    if n.startswith('ods_') or n.startswith('zdata_') or n.startswith('dwd_') or 'fee_' in n:
        print(f'  {n}: {api_new[n]["rows"]} rows, cols={len(api_new[n]["cols"])}')
