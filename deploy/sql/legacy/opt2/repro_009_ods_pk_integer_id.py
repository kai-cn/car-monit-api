#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
009_ods_pk_integer_id.sql 的实机复现脚本（PostgreSQL 16 实测通过）

做的事：
  1) 从 legacy dump 中抽取 7 张 ODS 基础表的 CREATE TABLE / PRIMARY KEY / INSERT
  2) 灌入目标库的 jl_data01 schema
  3) 注入一行非数字主键，验证 009 的预检会拒绝迁移
  4) 清理坏数据后执行 009 两次，验证：类型正确、行数守恒、幂等、自增默认值可用

用法：
  export PGHOST=127.0.0.1 PGPORT=55434 PGUSER=pgtest PGDATABASE=traffic_test
  python3 repro_009_ods_pk_integer_id.py docs/jl_data01-26-11-30.sql

前置：psycopg2、目标库已建 jl_data01 schema（或允许本脚本 CREATE SCHEMA）
"""
import os
import re
import sys

import psycopg2

TABLES = [
    "ods_szdn_gantry", "ods_szdn_toll", "ods_szdn_section", "ods_szdn_service",
    "ods_szdn_gantry_ip", "ods_szdn_toll_station_ip", "ods_yhgl_v_base_org",
]
SQL_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "009_ods_pk_integer_id.sql")


def extract(dump_path):
    out = ["CREATE SCHEMA IF NOT EXISTS jl_data01;"]
    cur = None
    buf = []
    in_create = False
    with open(dump_path, encoding="utf-8", errors="ignore") as f:
        for line in f:
            m = re.match(r'CREATE TABLE "jl_data01"\."([^"]+)" \(', line)
            if m:
                in_create = m.group(1) in TABLES
                cur = m.group(1)
                buf = [line]
                continue
            if in_create:
                buf.append(line)
                s = line.strip()
                if s == ")" or s.startswith(");"):
                    in_create = False
                    out.append("".join(buf).rstrip() + ";\n")
                continue
            m2 = re.match(r'ALTER TABLE "jl_data01"\."([^"]+)" ADD CONSTRAINT .*PRIMARY KEY', line)
            if m2 and m2.group(1) in TABLES:
                out.append(line)
                continue
            m3 = re.match(r'INSERT INTO "jl_data01"\."([^"]+)" VALUES', line)
            if m3 and m3.group(1) in TABLES:
                out.append(line)
    return "".join(out)


def counts(cur):
    parts = [f"SELECT '{t}', count(*) FROM jl_data01.{t}" for t in TABLES]
    cur.execute(" UNION ALL ".join(parts))
    return dict(cur.fetchall())


def main():
    dump = sys.argv[1] if len(sys.argv) > 1 else "docs/jl_data01-26-11-30.sql"
    conn = psycopg2.connect(
        host=os.environ.get("PGHOST", "127.0.0.1"),
        port=os.environ.get("PGPORT", "5432"),
        user=os.environ.get("PGUSER", "postgres"),
        dbname=os.environ.get("PGDATABASE", "traffic"),
    )
    conn.autocommit = True
    cur = conn.cursor()

    print("=== 0. 装载 legacy 基础表 ===")
    cur.execute(extract(dump))
    before = counts(cur)
    print("rows:", before)

    migration = open(SQL_FILE, encoding="utf-8").read()

    print("\n=== 1. 预检：注入非数字主键，预期失败 ===")
    cur.execute("INSERT INTO jl_data01.ods_szdn_section (id, section_code, section_name) "
                "VALUES ('ABC','X','坏数据')")
    try:
        cur.execute(migration)
        print("UNEXPECTED: 迁移未失败")
    except Exception as e:  # noqa: BLE001
        print("EXPECTED FAIL:", str(e).strip().splitlines()[0])
    cur.execute("DELETE FROM jl_data01.ods_szdn_section WHERE id='ABC'")

    print("\n=== 2. 首次迁移 ===")
    cur.execute(migration)

    print("\n=== 3. 二次执行（幂等） ===")
    cur.execute(migration)

    print("\n=== 4. 类型与默认值 ===")
    cur.execute("""
        SELECT table_name, data_type, column_default
          FROM information_schema.columns
         WHERE table_schema='jl_data01' AND column_name='id'
           AND table_name = ANY(%s)
         ORDER BY table_name""", (TABLES,))
    for row in cur.fetchall():
        print(row)

    print("\n=== 5. 行数守恒 ===")
    after = counts(cur)
    print("rows:", after)
    print("守恒:", before == after)

    print("\n=== 6. 新插入自动取号 ===")
    cur.execute("INSERT INTO jl_data01.ods_szdn_gantry (gantry_code, gantry_name) "
                "VALUES ('TEST001','测试门架') RETURNING id")
    print("new id =", cur.fetchone()[0])
    cur.execute("DELETE FROM jl_data01.ods_szdn_gantry WHERE gantry_code='TEST001'")

    print("\n=== 7. 主键与正数约束 ===")
    cur.execute("""
        SELECT c.relname, con.conname, pg_get_constraintdef(con.oid)
          FROM pg_constraint con
          JOIN pg_class c ON c.oid = con.conrelid
          JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname='jl_data01' AND c.relname = ANY(%s)
         ORDER BY 1,2""", (TABLES,))
    for row in cur.fetchall():
        print(row)

    conn.close()


if __name__ == "__main__":
    main()
