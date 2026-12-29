#!/usr/bin/env python3
"""Streaming parser for MySQL dump (carmonitdb)."""
import re, sys, json
from parse_sql import split_values

CREATE_RE = re.compile(r'CREATE TABLE\s+(?:IF NOT EXISTS\s+)?`([^`]+)`\s*\(')
INSERT_RE = re.compile(r'INSERT INTO\s+`([^`]+)`\s*(?:\(([^)]*)\))?\s*VALUES')

def main(path, out, selected):
    tables = {}
    cur_ddl = None
    cur_insert = None
    buf = []
    with open(path, 'r', encoding='utf-8', errors='replace') as f:
        for line in f:
            if cur_ddl is not None:
                s = line.strip()
                if s.startswith(')'):
                    cur_ddl = None
                    continue
                if s.startswith('`'):
                    mm = re.match(r'`([^`]+)`', s)
                    if mm:
                        tables[cur_ddl]['cols'].append(mm.group(1))
                continue
            if cur_insert is not None:
                buf.append(line)
                if line.rstrip().endswith(';'):
                    body = ''.join(buf)
                    body = body[body.rfind(';')+1:] if False else body
                    # strip trailing ;
                    body = body.rstrip()
                    if body.endswith(';'): body = body[:-1]
                    rows = split_values(body)
                    t = tables.setdefault(cur_insert, {'cols': [], 'rows': 0, 'insert_cols': set(), 'data': []})
                    t['rows'] += len(rows)
                    if cur_insert in selected:
                        t['data'].extend(rows)
                    cur_insert = None
                    buf = []
                continue
            m = CREATE_RE.search(line)
            if m:
                name = m.group(1)
                tables.setdefault(name, {'cols': [], 'rows': 0, 'insert_cols': set(), 'data': []})
                cur_ddl = name
                # if single-line table? unlikely
                continue
            m = INSERT_RE.search(line)
            if m:
                name = m.group(1)
                tables.setdefault(name, {'cols': [], 'rows': 0, 'insert_cols': set(), 'data': []})
                if m.group(2):
                    tables[name]['insert_cols'].update(x.strip().strip('`') for x in m.group(2).split(','))
                rest = line[m.end():]
                cur_insert = name
                buf = [rest]
                if line.rstrip().endswith(';'):
                    body = ''.join(buf).rstrip()
                    if body.endswith(';'): body = body[:-1]
                    rows = split_values(body)
                    t = tables[name]
                    t['rows'] += len(rows)
                    if name in selected:
                        t['data'].extend(rows)
                    cur_insert = None
                    buf = []
    for t in tables.values():
        t['insert_cols'] = sorted(t['insert_cols'])
    json.dump(tables, open(out, 'w'), ensure_ascii=False)
    print(f'{path}: {len(tables)} tables, total rows {sum(t["rows"] for t in tables.values())}')

if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2], set(sys.argv[3:]))
