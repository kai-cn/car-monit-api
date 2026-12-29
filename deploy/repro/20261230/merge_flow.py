#!/usr/bin/env python3
import re, sys
sys.path.insert(0, '/tmp')
from diff_rows import load

API_SQL = '/tmp/api-latest/docs/jl_data01-2026-12-29.sql'
TABLES = [
    'ods_rt_szdn_snapshot_flow_addcode',
    'ods_rt_szdn_snapshot_flow_provcapture_addcode',
    'ods_rt_szdn_snapshot_flow_stationcapture_addcode',
    'ods_szdn_province_border_vehicle_weight_newstructure',
]

text = open(API_SQL, encoding='utf-8').read()

def get_ddl_cols_types(t):
    m = re.search(r'CREATE TABLE "jl_data01"\."' + re.escape(t) + r'" \((.*?)\n\);', text, re.S)
    body = m.group(1)
    cols = []; types = {}
    for line in body.split('\n'):
        mm = re.match(r'\s*"([^"]+)"\s+([^,\n]+)', line)
        if mm and not line.strip().startswith('CONSTRAINT'):
            cols.append(mm.group(1)); types[mm.group(1)] = mm.group(2).strip().rstrip(',')
    return cols, types

def sql_lit(v):
    if v is None:
        return 'NULL'
    return "'" + str(v).replace("'", "''") + "'"

def find_last_insert_end(text, t):
    prefix = 'INSERT INTO "jl_data01"."' + t + '"'
    idx = text.rfind(prefix)
    assert idx >= 0, t
    i = text.find('VALUES', idx)
    assert i >= 0, t
    i += len('VALUES')
    n = len(text); in_str = False
    while i < n:
        c = text[i]
        if in_str:
            if c == "'":
                if i+1 < n and text[i+1] == "'":
                    i += 2; continue
                in_str = False
        else:
            if c == "'":
                in_str = True
            elif c == ';':
                return i + 1
        i += 1
    raise RuntimeError('no end ' + t)

inserts = []
for t in TABLES:
    cols, types = get_ddl_cols_types(t)
    cb, rb = load('/tmp/backend_flow.json', t)
    assert cb == cols, (t, cb, cols)
    values_lines = []
    for r in rb:
        values_lines.append('(' + ', '.join(sql_lit(v) for v in r) + ')')
    block = 'INSERT INTO "jl_data01"."' + t + '" (' + ', '.join('"' + c + '"' for c in cols) + ') VALUES\n' + ',\n'.join(values_lines) + ';\n'
    pos = find_last_insert_end(text, t)
    text = text[:pos] + '\n' + block + text[pos:]
    inserts.append((t, cols, types, rb))
    print('appended', t, len(rb), 'rows')

# update header
old_total = '-- FINAL TOTAL: tables=30, insert_statements=176, data_rows=16088'
new_total = '-- FINAL TOTAL: tables=30, insert_statements=180, data_rows=16888'
assert old_total in text
text = text.replace(old_total, new_total)
old_sync = '''-- @sync 2026-12-30: base tables (ods_szdn_gantry/toll/section, ods_yhgl_v_base_org,
--        dwd_lczt_fwqjcxx) replaced with backend carmonitdb-2026-12-29 authoritative export;
--        ods_szdn_toll_hex DDL + 1764 rows imported from backend.'''
new_sync = '''-- @sync 2026-12-30: base tables (ods_szdn_gantry/toll/section, ods_yhgl_v_base_org,
--        dwd_lczt_fwqjcxx) replaced with backend carmonitdb-2026-12-29 authoritative export;
--        ods_szdn_toll_hex DDL + 1764 rows imported from backend.
-- @merge 2026-12-30: backend flow rows that are not subsets of API legacy flow tables merged:
--        ods_rt_szdn_snapshot_flow_addcode +200,
--        ods_rt_szdn_snapshot_flow_provcapture_addcode +200,
--        ods_rt_szdn_snapshot_flow_stationcapture_addcode +200,
--        ods_szdn_province_border_vehicle_weight_newstructure +200 (total +800).'''
assert old_sync in text
text = text.replace(old_sync, new_sync)
open(API_SQL, 'w', encoding='utf-8').write(text)
print('export updated')

# Generate idempotent migration script 011
out = []
out.append('''-- ============================================================================
-- @description 合并 backend carmonitdb-2026-12-29 中与 API legacy 流水表非子集的流水数据。
--              backend 流水表逐表比对结果：
--                - ods_lwzxsfsj_fee_records_01 / fee_gantry_fusion_01 /
--                  fee_station_enter_01 / fee_station_exit_01 / ods_lwsf_*：
--                  backend 行全部为 API 子集，不重复写入；
--                - ods_rt_szdn_snapshot_flow_addcode：backend 200 行，与 API 900 行无交集；
--                - ods_rt_szdn_snapshot_flow_provcapture_addcode：backend 200 行，与 API 356 行无交集；
--                - ods_rt_szdn_snapshot_flow_stationcapture_addcode：backend 200 行，与 API 851 行无交集；
--                - ods_szdn_province_border_vehicle_weight_newstructure：backend 200 行，与 API 300 行无交集。
--              本脚本幂等：按主键/唯一键 ON CONFLICT DO NOTHING；weight 表按整行 NOT EXISTS 去重。
-- @author Tencent Hunyuan Hy
-- @date 2026-12-30 00:00:00
-- @usage psql -h 127.0.0.1 -p 5433 -U postgres -d traffic -v ON_ERROR_STOP=1 \\
--              -f deploy/sql/legacy/opt2/011_merge_backend_flow_20261229.sql
-- @dependencies docs/jl_data01-2026-12-29.sql（或已存在对应 legacy 流水表）
-- ============================================================================
SET search_path TO jl_data01;
''')
for t, cols, types, rb in inserts:
    collist = ', '.join('"' + c + '"' for c in cols)
    if t == 'ods_rt_szdn_snapshot_flow_addcode':
        conflict = 'ON CONFLICT ("big_id") DO NOTHING'
        val_lines = ['(' + ', '.join(sql_lit(v) for v in r) + ')' for r in rb]
        out.append(f'INSERT INTO jl_data01."{t}" ({collist}) VALUES\n' + ',\n'.join(val_lines) + f'\n{conflict};\n')
    elif t == 'ods_rt_szdn_snapshot_flow_provcapture_addcode':
        val_lines = ['(' + ', '.join(sql_lit(v) for v in r) + ')' for r in rb]
        out.append(f'INSERT INTO jl_data01."{t}" ({collist}) VALUES\n' + ',\n'.join(val_lines) + '\nON CONFLICT ON CONSTRAINT "uq_prov_key" DO NOTHING;\n')
    elif t == 'ods_rt_szdn_snapshot_flow_stationcapture_addcode':
        val_lines = ['(' + ', '.join(sql_lit(v) for v in r) + ')' for r in rb]
        out.append(f'INSERT INTO jl_data01."{t}" ({collist}) VALUES\n' + ',\n'.join(val_lines) + '\nON CONFLICT ON CONSTRAINT "uq_station_addcode_key" DO NOTHING;\n')
    else:
        # weight: no unique constraint; use typed VALUES + NOT EXISTS full-row compare
        typed = []
        for r in rb:
            parts = []
            for c, v in zip(cols, r):
                ty = types[c]
                if v is None:
                    parts.append(f'CAST(NULL AS {ty})')
                else:
                    parts.append(f'CAST({sql_lit(v)} AS {ty})')
            typed.append('(' + ', '.join(parts) + ')')
        vcols = ', '.join('"' + c + '"' for c in cols)
        where = ' AND '.join(f't."{c}" IS NOT DISTINCT FROM v."{c}"' for c in cols)
        out.append(
            f'INSERT INTO jl_data01."{t}" ({collist})\n'
            f'SELECT {", ".join("v." + chr(34) + c + chr(34) for c in cols)}\n'
            f'FROM (VALUES\n' + ',\n'.join(typed) + f'\n) AS v({vcols})\n'
            f'WHERE NOT EXISTS (SELECT 1 FROM jl_data01."{t}" t WHERE {where});\n'
        )
open('/tmp/api-latest/deploy/sql/legacy/opt2/011_merge_backend_flow_20261229.sql', 'w', encoding='utf-8').write('\n'.join(out))
print('011 generated')
