#!/usr/bin/env python3
"""Parse PostgreSQL/MySQL dump files: table DDL columns + row counts + selected table rows."""
import re, sys, json

TABLE_RE = re.compile(r'CREATE TABLE\s+(?:IF NOT EXISTS\s+)?(?:[`"]?([A-Za-z0-9_]+)[`"]?\.)?[`"]?([A-Za-z0-9_]+)[`"]?\s*\(')
INSERT_RE = re.compile(r'INSERT INTO\s+(?:[`"]?([A-Za-z0-9_]+)[`"]?\.)?[`"]?([A-Za-z0-9_]+)[`"]?\s*(?:\(([^)]*)\))?\s*VALUES', re.S)

def split_values(body):
    """body is text after VALUES keyword up to final ;. Return list of row tuple strings."""
    rows = []
    i = 0
    n = len(body)
    while i < n:
        # find next (
        while i < n and body[i] in ' \t\r\n,;':
            i += 1
        if i >= n or body[i] != '(':
            break
        i += 1
        depth = 1
        start = i
        in_str = False
        while i < n and depth > 0:
            c = body[i]
            if in_str:
                if c == '\\':
                    i += 2
                    continue
                if c == "'":
                    if i + 1 < n and body[i+1] == "'":
                        i += 2
                        continue
                    in_str = False
            else:
                if c == "'":
                    in_str = True
                elif c == '(':
                    depth += 1
                elif c == ')':
                    depth -= 1
                    if depth == 0:
                        rows.append(body[start:i])
                        i += 1
                        break
            i += 1
    return rows

def parse_pg(path, selected=None):
    """Parse PG dump. Returns tables: {name: {cols:[], rows:count, insert_cols:set, data: list of row strings if selected}}"""
    text = open(path, 'r', encoding='utf-8', errors='replace').read()
    tables = {}
    # DDL
    for m in TABLE_RE.finditer(text):
        name = m.group(2)
        # find matching close paren of create table
        i = m.end()
        depth = 1
        start = i
        in_str = False
        while i < len(text) and depth > 0:
            c = text[i]
            if in_str:
                if c == "'":
                    if i+1 < len(text) and text[i+1] == "'":
                        i += 2; continue
                    in_str = False
            else:
                if c == "'": in_str = True
                elif c == '(': depth += 1
                elif c == ')': depth -= 1
            i += 1
        body = text[start:i-1]
        cols = []
        for line in body.split('\n'):
            line = line.strip().rstrip(',')
            if not line: continue
            if line.startswith('CONSTRAINT') or line.startswith('PRIMARY KEY') or line.startswith('UNIQUE') or line.startswith('FOREIGN KEY') or line.startswith('CHECK'):
                continue
            mm = re.match(r'[`"]?([A-Za-z0-9_]+)[`"]?\s+', line)
            if mm:
                cols.append(mm.group(1))
        tables.setdefault(name, {'cols': cols, 'rows': 0, 'insert_cols': set(), 'data': []})
    # INSERTs
    pos = 0
    for m in INSERT_RE.finditer(text):
        name = m.group(2)
        icols = None
        if m.group(3):
            icols = [x.strip().strip('`"') for x in m.group(3).split(',')]
        # find terminating ; at top level (outside quotes)
        i = m.end()
        in_str = False
        while i < len(text):
            c = text[i]
            if in_str:
                if c == '\\':
                    i += 2; continue
                if c == "'":
                    if i+1 < len(text) and text[i+1] == "'":
                        i += 2; continue
                    in_str = False
            else:
                if c == "'": in_str = True
                elif c == ';': break
            i += 1
        body = text[m.end():i]
        rows = split_values(body)
        t = tables.setdefault(name, {'cols': [], 'rows': 0, 'insert_cols': set(), 'data': []})
        t['rows'] += len(rows)
        if icols: t['insert_cols'].update(icols)
        if selected and name in selected:
            t['data'].extend(rows)
    for t in tables.values():
        t['insert_cols'] = sorted(t['insert_cols'])
    return tables

if __name__ == '__main__':
    path = sys.argv[1]
    out = sys.argv[2]
    sel = set(sys.argv[3:]) if len(sys.argv) > 3 else None
    tables = parse_pg(path, sel)
    json.dump(tables, open(out, 'w'), ensure_ascii=False)
    print(f'{path}: {len(tables)} tables, total rows {sum(t["rows"] for t in tables.values())}')
