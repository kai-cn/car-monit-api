#!/usr/bin/env python3
"""将 backend 的 MySQL 种子数据 seed_carmonitdb.sql 导入 PG carmonit schema。

按 schema_carmonitdb.sql 中每张表的列顺序解析 INSERT 元组，再按列名映射到
carmonit schema 实际列（忽略 PG 不存在的列），ON CONFLICT DO NOTHING。
最后重置 admin 密码为 bcrypt(Admin@12345) 并确保 dept_id=25367 存在。
"""
import re, sys, json
import psycopg

PG = dict(host='127.0.0.1', port=5433, user='postgres', password='pg-test-2026', dbname='traffic')
SCHEMA_SQL = '/workspace/car-monit-backend/scripts/v3/ops/parity/sql/schema_carmonitdb.sql'
SEED_SQL = '/workspace/car-monit-backend/scripts/v3/ops/parity/sql/seed_carmonitdb.sql'

def parse_schema_columns(path):
    txt = open(path, encoding='utf-8').read()
    tables = {}
    for m in re.finditer(r'CREATE TABLE(?: IF NOT EXISTS)? `([^`]+)`\s*\((.*?)\)\s*ENGINE=', txt, re.S):
        name = m.group(1)
        body = m.group(2)
        cols = []
        for line in body.splitlines():
            cm = re.match(r'\s*`([^`]+)`\s+', line)
            if cm:
                cols.append(cm.group(1))
        tables[name] = cols
    return tables

def split_tuples(values_blob):
    """Split '(...),(...)' into list of value lists, honoring quotes/escapes."""
    tuples, cur, field, in_str, esc, depth = [], [], '', False, False, 0
    i = 0
    while i < len(values_blob):
        ch = values_blob[i]
        if in_str:
            if esc:
                field += ch; esc = False
            elif ch == '\\':
                field += ch; esc = True
            elif ch == "'":
                if i + 1 < len(values_blob) and values_blob[i+1] == "'":
                    field += "'"; i += 1
                else:
                    in_str = False
            else:
                field += ch
        else:
            if ch == "'":
                in_str = True
            elif ch == '(':
                depth += 1
                if depth == 1:
                    field = ''; cur = []
                else:
                    field += ch
            elif ch == ')':
                depth -= 1
                if depth == 0:
                    cur.append(field.strip()); tuples.append(cur)
                    field = ''
                else:
                    field += ch
            elif ch == ',' and depth == 1:
                cur.append(field.strip()); field = ''
            elif depth >= 1:
                field += ch
        i += 1
    return tuples

def sql_val(v):
    if v.upper() == 'NULL':
        return None
    if v.startswith("'") and v.endswith("'"):
        return v[1:-1].replace("\\'", "'").replace("''", "'")
    return v

def main():
    schema_cols = parse_schema_columns(SCHEMA_SQL)
    seed_txt = open(SEED_SQL, encoding='utf-8').read()
    conn = psycopg.connect(**PG, autocommit=False)
    cur = conn.cursor()
    report = {}
    for m in re.finditer(r'INSERT INTO `([^`]+)` VALUES\s*(.*?);', seed_txt, re.S):
        table, blob = m.group(1), m.group(2)
        mysql_cols = schema_cols.get(table)
        if not mysql_cols:
            print(f'[skip] no schema columns for {table}', file=sys.stderr)
            continue
        cur.execute("""select column_name from information_schema.columns
                       where table_schema='carmonit' and table_name=%s order by ordinal_position""", (table,))
        pg_cols = [r[0] for r in cur.fetchall()]
        if not pg_cols:
            print(f'[skip] table carmonit.{table} missing in PG', file=sys.stderr)
            continue
        pg_lower = {c.lower(): c for c in pg_cols}
        idx_map = []
        for i, mc in enumerate(mysql_cols):
            pc = pg_lower.get(mc.lower())
            if pc:
                idx_map.append((i, pc))
        rows = split_tuples(blob)
        ins_cols = [pc for _, pc in idx_map]
        placeholders = ','.join(['%s'] * len(ins_cols))
        sql = f'INSERT INTO carmonit."{table}" ({",".join(chr(34)+c+chr(34) for c in ins_cols)}) VALUES ({placeholders}) ON CONFLICT DO NOTHING'
        cnt = 0
        for r in rows:
            if len(r) != len(mysql_cols):
                print(f'[warn] {table} row arity {len(r)} != {len(mysql_cols)}', file=sys.stderr)
                continue
            vals = [sql_val(r[i]) for i, _ in idx_map]
            cur.execute(sql, vals)
            cnt += 1
        report[table] = cnt
        print(f'[seed] {table}: {cnt} rows (cols {len(ins_cols)})')
    # ensure dept 25367 exists
    cur.execute("""INSERT INTO carmonit.sys_dept (dept_id, parent_id, ancestors, dept_name, order_num, status, del_flag, create_by, create_time)
                   SELECT 25367, 0, '0', '总部', 0, '0', '0', 'admin', now()
                   WHERE NOT EXISTS (SELECT 1 FROM carmonit.sys_dept WHERE dept_id=25367)""")
    # admin password -> bcrypt Admin@12345
    import bcrypt
    h = bcrypt.hashpw(b'Admin@12345', bcrypt.gensalt(rounds=10, prefix=b'2a')).decode()
    cur.execute("UPDATE carmonit.sys_user SET password=%s WHERE user_name='admin'", (h,))
    # 复现环境不导入历史上传目录，清空 admin 的历史头像路径，前端走默认头像（避免 /profile/avatar 404）
    cur.execute("UPDATE carmonit.sys_user SET avatar='' WHERE user_name='admin'")
    conn.commit()
    print('admin password updated, admin avatar reset, dept 25367 ensured')
    print(json.dumps(report, ensure_ascii=False))

if __name__ == '__main__':
    main()
