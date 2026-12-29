#!/usr/bin/env python3
import json, re, sys
from diff_rows import load, parse_row

API_SQL = '/tmp/api-latest/docs/jl_data01-2026-12-29.sql'
BACKEND_ALL = '/tmp/backend_all.json'
BACKEND_NEW = '/tmp/backend_new.json'

def get_backend_rows(table):
    if table == 'ods_szdn_toll_hex':
        d = json.load(open(BACKEND_NEW))
        cols = d[table]['cols']
        rows = [parse_row(x, mysql=True) for x in d[table]['data']]
    else:
        cols, rows = load(BACKEND_ALL, table)
    return cols, rows

def parse_api_table_ddl(text, table):
    m = re.search(r'CREATE TABLE "jl_data01"\."'+re.escape(table)+r'" \((.*?)\);', text, re.S)
    if not m:
        raise RuntimeError('DDL not found: ' + table)
    body = m.group(1)
    cols = []
    types = {}
    for line in body.split('\n'):
        line = line.strip().rstrip(',')
        mm = re.match(r'"([a-z0-9_]+)"\s+(.+)$', line)
        if mm:
            col = mm.group(1)
            typ = mm.group(2).strip()
            if typ.startswith('CONSTRAINT') or typ.startswith('PRIMARY'):
                continue
            cols.append(col)
            types[col] = typ
    return cols, types

def sql_literal(val, typ):
    if val is None:
        return 'NULL'
    if typ.startswith('character') or typ.startswith('text'):
        return "'" + val.replace("'", "''") + "'"
    if typ.startswith('timestamp') or typ.startswith('date'):
        return "'" + val.replace("'", "''") + "'"
    if typ.startswith('double') or typ.startswith('numeric') or typ.startswith('integer') or typ.startswith('smallint') or typ.startswith('bigint'):
        if val is None:
            return 'NULL'
        if re.fullmatch(r'-?\d+(\.\d+)?', val.strip()):
            return val.strip()
        return "'" + val.replace("'", "''") + "'"
    # default string
    return "'" + val.replace("'", "''") + "'"

def make_insert_block(table, cols, types, rows, batch=100):
    col_sql = ', '.join('"' + c + '"' for c in cols)
    lines = []
    for i in range(0, len(rows), batch):
        chunk = rows[i:i+batch]
        vals = []
        for row in chunk:
            assert len(row) == len(cols), f'{table} row len {len(row)} != {len(cols)}'
            vals.append('(' + ', '.join(sql_literal(v, types[c]) for c, v in zip(cols, row)) + ')')
        lines.append('INSERT INTO "jl_data01"."' + table + '" (' + col_sql + ') VALUES\n' + ',\n'.join(vals) + ';\n')
    return ''.join(lines)

def replace_table_inserts(text, table, block):
    pat = re.compile(r'INSERT INTO "jl_data01"\."' + re.escape(table) + r'" \([^)]*\) VALUES\s*.*?;\n', re.S)
    matches = list(pat.finditer(text))
    if not matches:
        raise RuntimeError('no INSERT block for ' + table)
    out = []
    last = 0
    for idx, m in enumerate(matches):
        out.append(text[last:m.start()])
        if idx == 0:
            out.append(block)
        last = m.end()
    out.append(text[last:])
    return ''.join(out), len(matches)

def main():
    text = open(API_SQL, encoding='utf-8').read()
    tables = ['ods_szdn_gantry', 'ods_szdn_toll', 'ods_szdn_section', 'ods_yhgl_v_base_org', 'dwd_lczt_fwqjcxx']
    # add toll_hex DDL before toll_station_ip DDL
    if '"ods_szdn_toll_hex"' not in text:
        # cleanup list
        old_cleanup = '"jl_data01"."ods_szdn_toll_station_ip"'
        if old_cleanup not in text:
            raise RuntimeError('cleanup anchor not found')
        text = text.replace(old_cleanup, '"jl_data01"."ods_szdn_toll_hex", ' + old_cleanup, 1)
        ddl_anchor = 'CREATE TABLE "jl_data01"."ods_szdn_toll_station_ip" ('
        if ddl_anchor not in text:
            raise RuntimeError('ddl anchor not found')
        toll_hex_ddl = '''CREATE TABLE "jl_data01"."ods_szdn_toll_hex" (
  "entolllanehex" character varying(100),
  "entollstationid" character varying(100)
);
COMMENT ON TABLE "jl_data01"."ods_szdn_toll_hex" IS '收费站hex';
COMMENT ON COLUMN "jl_data01"."ods_szdn_toll_hex"."entolllanehex" IS '收费站hex';
COMMENT ON COLUMN "jl_data01"."ods_szdn_toll_hex"."entollstationid" IS '收费站code';
'''
        text = text.replace(ddl_anchor, toll_hex_ddl + ddl_anchor, 1)

    for table in tables:
        cols, types = parse_api_table_ddl(text, table)
        bcols, brows = get_backend_rows(table)
        if set(cols) != set(bcols):
            raise RuntimeError(f'{table} column mismatch api={cols} be={bcols}')
        # reorder backend rows to API column order
        idx = {c: i for i, c in enumerate(bcols)}
        rows = [[r[idx[c]] for c in cols] for r in brows]
        block = make_insert_block(table, cols, types, rows)
        text, n = replace_table_inserts(text, table, block)
        print(f'{table}: replaced {n} inserts with {len(rows)} rows ({len(block)} bytes)')

    # toll_hex insert before first toll_station_ip insert
    cols, types = parse_api_table_ddl(text, 'ods_szdn_toll_hex')
    bcols, brows = get_backend_rows('ods_szdn_toll_hex')
    assert set(cols) == set(bcols), (cols, bcols)
    idx = {c: i for i, c in enumerate(bcols)}
    rows = [[r[idx[c]] for c in cols] for r in brows]
    block = make_insert_block('ods_szdn_toll_hex', cols, types, rows)
    pat = re.compile(r'INSERT INTO "jl_data01"\."ods_szdn_toll_hex" \([^)]*\) VALUES\s*.*?;\n', re.S)
    existing = list(pat.finditer(text))
    if existing:
        # replace
        out=[]; last=0
        for i,m in enumerate(existing):
            out.append(text[last:m.start()])
            if i==0: out.append(block)
            last=m.end()
        out.append(text[last:]); text=''.join(out)
    else:
        anchor = 'INSERT INTO "jl_data01"."ods_szdn_toll_station_ip"'
        pos = text.find(anchor)
        if pos < 0:
            raise RuntimeError('toll_station_ip insert anchor not found')
        text = text[:pos] + block + text[pos:]
    print(f'ods_szdn_toll_hex: {len(rows)} rows')

    # update header FINAL TOTAL and add sync note
    tables_count = len(re.findall(r'CREATE TABLE "jl_data01"\."', text))
    inserts = len(re.findall(r'INSERT INTO "jl_data01"\."', text))
    # count rows by parsing top-level tuples in INSERT blocks
    row_count = 0
    for m in re.finditer(r'INSERT INTO "jl_data01"\."[^"]+" \([^)]*\) VALUES\s*.*?;\n', text, re.S):
        body = m.group(0)
        body = body[body.find('VALUES')+6:]
        body = body.rstrip().rstrip(';')
        # count top-level rows
        i=0; n=len(body); depth=0; instr=False; cnt=0
        while i<n:
            c=body[i]
            if instr:
                if c=='\\': i+=2; continue
                if c=="'":
                    if i+1<n and body[i+1]=="'": i+=2; continue
                    instr=False
            else:
                if c=="'": instr=True
                elif c=='(':
                    if depth==0: cnt+=1
                    depth+=1
                elif c==')': depth-=1
            i+=1
        row_count += cnt
    print('totals', tables_count, inserts, row_count)
    # update FINAL TOTAL line
    text = re.sub(r'-- FINAL TOTAL: tables=\d+, insert_statements=\d+, data_rows=\d+',
                  f'-- FINAL TOTAL: tables={tables_count}, insert_statements={inserts}, data_rows={row_count}', text, count=1)
    note = ('-- @sync 2026-12-30: base tables (ods_szdn_gantry/toll/section, ods_yhgl_v_base_org,\n'
            '--        dwd_lczt_fwqjcxx) replaced with backend carmonitdb-2026-12-29 authoritative export;\n'
            '--        ods_szdn_toll_hex DDL + 1764 rows imported from backend.\n')
    if '@sync 2026-12-30:' not in text:
        text = text.replace('-- FINAL TOTAL:', note + '-- FINAL TOTAL:', 1)
    open(API_SQL, 'w', encoding='utf-8').write(text)
    print('written', API_SQL)

if __name__ == '__main__':
    main()
