#!/usr/bin/env python3
import json, re, sys

def unescape_pg(buf):
    out = []
    i = 0; n = len(buf)
    m = {'b':'\b','f':'\f','n':'\n','r':'\r','t':'\t','\\':'\\',"'":"'",'"':'"'}
    while i < n:
        c = buf[i]
        if c == '\\' and i+1 < n:
            d = buf[i+1]
            if d in m:
                out.append(m[d]); i += 2; continue
            if d == 'x' and i+3 < n:
                try:
                    out.append(chr(int(buf[i+2:i+4],16))); i += 4; continue
                except ValueError:
                    pass
            if d in '01234567':
                j = i+1
                while j < n and j < i+4 and buf[j] in '01234567': j += 1
                out.append(chr(int(buf[i+1:j],8))); i = j; continue
            out.append(d); i += 2; continue
        out.append(c); i += 1
    return ''.join(out)

def parse_row(s, mysql=False):
    vals = []
    i = 0; n = len(s)
    while i <= n:
        while i < n and s[i] in ' \t\r\n': i += 1
        if i < n and not mysql and s[i] in 'Ee' and i+1 < n and s[i+1] == "'":
            i += 2
            buf = []
            while i < n:
                c = s[i]
                if c == '\\' and i+1 < n:
                    buf.append(s[i]); buf.append(s[i+1]); i += 2; continue
                if c == "'":
                    if i+1 < n and s[i+1] == "'":
                        buf.append("'"); i += 2; continue
                    i += 1; break
                buf.append(c); i += 1
            vals.append(unescape_pg(''.join(buf)))
        elif i < n and s[i] == "'":
            i += 1
            buf = []
            while i < n:
                c = s[i]
                if mysql and c == '\\' and i+1 < n:
                    buf.append(s[i+1]); i += 2; continue
                if c == "'":
                    if i+1 < n and s[i+1] == "'":
                        buf.append("'"); i += 2; continue
                    i += 1; break
                buf.append(c); i += 1
            vals.append(''.join(buf))
        else:
            j = i
            while j < n and s[j] != ',': j += 1
            tok = s[i:j].strip()
            if tok.upper() == 'NULL': vals.append(None)
            else: vals.append(tok)
            i = j
        while i < n and s[i] in ' \t\r\n': i += 1
        if i < n and s[i] == ',':
            i += 1
        else:
            break
    return vals

def load(path, table):
    d = json.load(open(path))
    t = d[table]
    cols = t['cols']
    mysql = 'backend' in path
    rows = [parse_row(r, mysql=mysql) for r in t['data']]
    return cols, rows

if __name__ == '__main__':
    table = sys.argv[1]
    for label, path in [('api_new','/tmp/api_latest.json'),('api_old','/tmp/api_1130.json'),('be','/tmp/backend.json')]:
        cols, rows = load(path, table)
        print(f'== {label}: cols={len(cols)} rows={len(rows)}')
        if rows:
            print('  first:', dict(zip(cols, rows[0])))
        lens = set(len(r) for r in rows)
        print('  row lens:', lens)
