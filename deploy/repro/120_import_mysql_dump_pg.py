#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""将 backend 的 MySQL 导出 carmonitdb-2026-12-29.sql 导入 PostgreSQL 的 carmonit schema。

用途：backend 以 2026-12-29 legacy 导出为基准重建库（89 表/视图/索引/外键/注释/数据）。
不依赖 MySQL 服务：直接解析 MySQL dump 的 CREATE TABLE 与 INSERT 语句，转换类型后
通过 COPY 写入 PostgreSQL。

用法：
  python3 deploy/repro/120_import_backend29.py \
      --dump /workspace/.local/sql/carmonitdb-2026-12-29.sql \
      --schema carmonit

参数默认连 127.0.0.1:5433 traffic（postgres/pg-test-2026，可用 PGPASSWORD 覆盖）。
"""
from __future__ import annotations

import argparse
import os
import re
import sys
import time
from collections import OrderedDict

import psycopg

TABLE_RE = re.compile(r"^CREATE TABLE `([^`]+)` \(\n(.*?)\n\) ENGINE=.*?;", re.S | re.M)
INSERT_RE = re.compile(r"^INSERT INTO `([^`]+)`\s*(?:\(([^)]*)\))?\s*VALUES\s*(.*);\s*$", re.S)

NUMERIC_TYPES = {"bigint", "int", "integer", "smallint", "mediumint", "tinyint",
                 "decimal", "float", "double", "numeric"}
TYPE_OVERRIDES = {("sys_notice", "notice_content"): "text"}


def split_fields(body: str):
    """把 '(v1,v2),...' 拆成二维列表；正确处理单引号字符串、反斜杠与双写引号。"""
    rows = []
    i, n = 0, len(body)
    while i < n:
        while i < n and body[i] in " \t\r\n,":
            i += 1
        if i >= n or body[i] != "(":
            break
        i += 1
        fields, cur = [], []
        in_str = False
        while i < n:
            c = body[i]
            if in_str:
                if c == "\\":
                    cur.append(c)
                    if i + 1 < n:
                        cur.append(body[i + 1])
                        i += 2
                    else:
                        i += 1
                    continue
                if c == "'":
                    if i + 1 < n and body[i + 1] == "'":
                        cur.append("''")
                        i += 2
                        continue
                    cur.append("'")
                    in_str = False
                    i += 1
                    continue
                cur.append(c)
                i += 1
                continue
            if c == "'":
                in_str = True
                cur.append(c)
                i += 1
                continue
            if c == ",":
                fields.append("".join(cur).strip())
                cur = []
                i += 1
                continue
            if c == ")":
                fields.append("".join(cur).strip())
                i += 1
                break
            cur.append(c)
            i += 1
        rows.append(fields)
    return rows


MYSQL_ESC = {
    "0": "\x00", "'": "'", '"': '"', "b": "\b", "n": "\n", "r": "\r",
    "t": "\t", "Z": "\x1a", "\\": "\\", "%": "%", "_": "_",
}


def decode_mysql_str(tok: str) -> str:
    """tok 带外层单引号，按 MySQL 规则反转义。"""
    s = tok[1:-1]
    out, i, n = [], 0, len(s)
    while i < n:
        c = s[i]
        if c == "\\" and i + 1 < n:
            nxt = s[i + 1]
            out.append(MYSQL_ESC.get(nxt, nxt))
            i += 2
            continue
        if c == "'" and i + 1 < n and s[i + 1] == "'":
            out.append("'")
            i += 2
            continue
        out.append(c)
        i += 1
    return "".join(out).replace("\x00", "")


def copy_escape(s: str) -> str:
    return (s.replace("\\", "\\\\").replace("\n", "\\n")
             .replace("\r", "\\r").replace("\t", "\\t"))


def literal_to_copy_text(tok: str, pg_type: str) -> str | None:
    """把 MySQL 值字面量转为 PG COPY text 字段值；None 表示 NULL。"""
    t = tok.strip()
    if not t or t.upper() == "NULL":
        return None
    if t[0] == "'":
        s = decode_mysql_str(t)
        if pg_type == "bytea":
            return "\\\\x" + s.encode("utf-8").hex()
        return copy_escape(s)
    if t.lower().startswith("0x") and pg_type == "bytea":
        return "\\\\x" + t[2:]
    return t


# --------------------------------------------------------------------------- DDL 解析
def parse_create_blocks(dump_path: str):
    tables = OrderedDict()
    with open(dump_path, "r", encoding="utf-8", errors="replace") as f:
        text = f.read()
    for m in TABLE_RE.finditer(text):
        name = m.group(1)
        body = m.group(2)
        cols, pk, uniques, keys, fks = [], [], [], [], []
        for raw in body.splitlines():
            line = raw.strip().rstrip(",")
            if not line:
                continue
            if line.startswith("`"):
                cm = re.match(r"`([^`]+)`\s+(.*)$", line)
                if not cm:
                    continue
                cname, rest = cm.group(1).lower(), cm.group(2)
                comment = ""
                if " COMMENT '" in rest:
                    rest, comment = rest.rsplit(" COMMENT '", 1)
                    if comment.endswith("'"):
                        comment = comment[:-1].replace("\\'", "'").replace("''", "'")
                rest = rest.strip()
                rest = re.sub(r"\s+CHARACTER SET \S+", "", rest)
                rest = re.sub(r"\s+COLLATE \S+", "", rest)
                rest = re.sub(r"\s+COMMENT\s+'.*$", "", rest)
                auto_inc = "AUTO_INCREMENT" in rest.upper()
                rest = re.sub(r"\s+AUTO_INCREMENT", "", rest, flags=re.I).strip()
                not_null = bool(re.search(r"\s+NOT NULL", rest, flags=re.I))
                rest = re.sub(r"\s+NOT NULL", "", rest, flags=re.I).strip()
                default = None
                dm = re.search(r"\s+DEFAULT\s+('(?:[^'\\]|\\.|'')*'|\S+)", rest, flags=re.I)
                if dm:
                    default = dm.group(1).strip()
                    rest = (rest[:dm.start()] + rest[dm.end():]).strip()
                rest = re.sub(r"\s+ON UPDATE .*$", "", rest, flags=re.I).strip()
                rest = re.sub(r"\s+CHARACTER SET \S+", "", rest, flags=re.I).strip()
                cols.append(dict(name=cname, column_type=rest.strip(), not_null=not_null,
                                 default=default, auto_inc=auto_inc, comment=comment))
            elif line.startswith("PRIMARY KEY"):
                cm = re.search(r"\(([^)]*)\)", line)
                pk = [x.strip().strip("`").split("(")[0].lower() for x in cm.group(1).split(",")]
            elif line.startswith("UNIQUE KEY"):
                mm = re.match(r"UNIQUE KEY `([^`]+)`\s*\(([^)]*)\)", line)
                uniques.append((mm.group(1), [x.strip().strip("`").split("(")[0].lower() for x in mm.group(2).split(",")]))
            elif line.startswith("KEY"):
                mm = re.match(r"KEY `([^`]+)`\s*\(([^)]*)\)", line)
                if mm:
                    keys.append((mm.group(1), [x.strip().strip("`").split("(")[0].lower() for x in mm.group(2).split(",")]))
            elif line.startswith("CONSTRAINT") and "FOREIGN KEY" in line:
                mm = re.match(r"CONSTRAINT `([^`]+)` FOREIGN KEY \(([^)]*)\) REFERENCES `([^`]+)` \(([^)]*)\)", line)
                if mm:
                    fks.append(dict(name=mm.group(1), cols=[x.strip().strip("`").lower() for x in mm.group(2).split(",")],
                                    ref_table=mm.group(3), ref_cols=[x.strip().strip("`").lower() for x in mm.group(4).split(",")]))
        tm = re.search(r"COMMENT='((?:[^'\\]|\\.|'')*)'", m.group(0))
        tcomment = tm.group(1).replace("\\'", "'").replace("''", "'") if tm else ""
        tables[name.lower()] = dict(name=name.lower(), cols=cols, pk=pk, uniques=uniques,
                                    keys=keys, fks=fks, comment=tcomment)
    return tables


def pg_type(tname: str, c: dict) -> str:
    over = TYPE_OVERRIDES.get((tname, c["name"]))
    if over:
        return over
    ct = c["column_type"].lower().strip()
    unsigned = "unsigned" in ct
    base = re.match(r"([a-z]+)", ct).group(1)
    args = re.search(r"\(([^)]*)\)", ct)
    a = args.group(1) if args else ""
    if base == "bigint":
        return "numeric(20,0)" if unsigned else "bigint"
    if base == "int":
        return "bigint" if unsigned else "integer"
    if base == "smallint":
        return "integer" if unsigned else "smallint"
    if base == "mediumint":
        return "bigint" if unsigned else "integer"
    if base == "tinyint":
        return "smallint"
    if base in ("decimal", "numeric"):
        return "numeric(%s)" % (a or "10,0")
    if base == "float":
        return "real"
    if base == "double":
        return "double precision"
    if base in ("char", "varchar"):
        return "%s(%s)" % (base, a or "1")
    if base in ("tinytext", "text", "mediumtext", "longtext"):
        return "text"
    if base in ("blob", "tinyblob", "mediumblob", "longblob", "binary", "varbinary"):
        return "bytea"
    if base == "date":
        return "date"
    if base in ("datetime", "timestamp"):
        return "timestamp"
    if base == "time":
        return "time"
    if base == "year":
        return "smallint"
    if base == "json":
        return "jsonb"
    if base in ("enum", "set"):
        return "text"
    if base == "bit":
        return "boolean" if a == "1" else "bytea"
    raise SystemExit("未映射类型 %s.%s: %s" % (tname, c["name"], ct))


def pg_default(c):
    d = c["default"]
    if d is None:
        return None
    up = d.strip().upper()
    if "CURRENT_TIMESTAMP" in up:
        return "CURRENT_TIMESTAMP"
    if up.startswith("CURRENT_DATE"):
        return "CURRENT_DATE"
    if d.startswith("'"):
        return "'%s'" % decode_mysql_str(d).replace("'", "''")
    if up == "NULL":
        return None
    # b'0' / b'1' 等
    return d


def build_ddl(schema: str, tables: dict):
    q = lambda s: '"%s"' % s.replace('"', '""')
    out = ["SET client_encoding = 'UTF8';", "SET standard_conforming_strings = on;",
           "DROP SCHEMA IF EXISTS %s CASCADE;" % q(schema),
           "CREATE SCHEMA %s;" % q(schema), ""]
    for t in tables.values():
        lines, pkcols = [], t["pk"]
        coltypes = {}
        for c in t["cols"]:
            ptype = pg_type(t["name"], c)
            coltypes[c["name"]] = ptype
            piece = "  %s %s" % (q(c["name"]), ptype)
            if c["auto_inc"]:
                piece += " GENERATED BY DEFAULT AS IDENTITY"
            dft = pg_default(c)
            if dft is not None:
                piece += " DEFAULT %s" % dft
            if c["not_null"]:
                piece += " NOT NULL"
            lines.append(piece)
        if pkcols:
            lines.append("  PRIMARY KEY (%s)" % ", ".join(q(x) for x in pkcols))
        out.append("CREATE TABLE %s.%s (\n%s\n);" % (q(schema), q(t["name"]), ",\n".join(lines)))
        if t["comment"]:
            out.append("COMMENT ON TABLE %s.%s IS '%s';" % (q(schema), q(t["name"]), t["comment"].replace("'", "''")))
        for c in t["cols"]:
            if c["comment"]:
                out.append("COMMENT ON COLUMN %s.%s.%s IS '%s';" % (
                    q(schema), q(t["name"]), q(c["name"]), c["comment"].replace("'", "''")))
        out.append("")
    # 索引（唯一约束在数据装载前建会拖慢 COPY，因此这里只输出占位，装载后单独建）
    idx_sql = ["-- 二级索引 / 唯一约束 / 外键（数据装载后创建）"]
    fk_sql = []
    for t in tables.values():
        used = set()
        for iname, cols in t["uniques"]:
            ident = (t["name"] + "_" + iname)[:63]
            if ident in used:
                ident = ident[:60] + "_u"
            used.add(ident)
            idx_sql.append("ALTER TABLE %s.%s ADD CONSTRAINT %s UNIQUE (%s);" % (
                q(schema), q(t["name"]), q(ident), ", ".join(q(x) for x in cols)))
        for iname, cols in t["keys"]:
            ident = (t["name"] + "_" + iname)[:63]
            if ident in used:
                ident = ident[:60] + "_i"
            used.add(ident)
            idx_sql.append("CREATE INDEX %s ON %s.%s (%s);" % (
                q(ident), q(schema), q(t["name"]), ", ".join(q(x) for x in cols)))
        for fk in t["fks"]:
            fk_sql.append("ALTER TABLE %s.%s ADD CONSTRAINT %s FOREIGN KEY (%s) REFERENCES %s.%s (%s);" % (
                q(schema), q(t["name"]), q(fk["name"][:63]), ", ".join(q(x) for x in fk["cols"]),
                q(schema), q(fk["ref_table"].lower()), ", ".join(q(x) for x in fk["ref_cols"])))
    return "\n".join(out), "\n".join(idx_sql + fk_sql)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dump", default="/workspace/.local/sql/carmonitdb-2026-12-29.sql")
    ap.add_argument("--schema", default="carmonit")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", default="5433")
    ap.add_argument("--user", default="postgres")
    ap.add_argument("--dbname", default="traffic")
    ap.add_argument("--password", default=os.environ.get("PGPASSWORD", "pg-test-2026"))
    args = ap.parse_args()

    t0 = time.time()
    print("[1/5] 解析 DDL:", args.dump, flush=True)
    tables = parse_create_blocks(args.dump)
    print("      tables=%d, rows in schema: %d" % (
        len(tables), sum(1 for _ in tables)), flush=True)
    ddl, idx_sql = build_ddl(args.schema, tables)
    ddl_path = "/workspace/.local/sql/carmonit_ddl_generated.sql"
    idx_path = "/workspace/.local/sql/carmonit_indexes_generated.sql"
    open(ddl_path, "w", encoding="utf-8").write(ddl)
    open(idx_path, "w", encoding="utf-8").write(idx_sql + "\n")
    print("      ddl ->", ddl_path, "indexes ->", idx_path, flush=True)

    conn = psycopg.connect(host=args.host, port=args.port, user=args.user,
                           password=args.password, dbname=args.dbname, autocommit=False)
    cur = conn.cursor()
    print("[2/5] 建 schema/表/注释", flush=True)
    cur.execute(ddl)
    conn.commit()

    print("[3/5] 装载数据（COPY）", flush=True)
    q = lambda s: '"%s"' % s.replace('"', '""')
    counts = {}
    buf = []
    cur_table = None
    cur_cols = None
    cur_types = None
    col_type_map = {t["name"]: {c["name"]: pg_type(t["name"], c) for c in t["cols"]} for t in tables.values()}

    def flush():
        nonlocal buf, cur_table, cur_cols, cur_types
        if not buf:
            return
        sql = "COPY %s.%s (%s) FROM STDIN" % (
            q(args.schema), q(cur_table), ", ".join(q(x) for x in cur_cols))
        with cur.copy(sql) as cp:
            cp.write("".join(buf))
        counts[cur_table] = counts.get(cur_table, 0) + len(buf)
        buf = []

    def handle_insert_header(line):
        """处理 INSERT 头行，返回 (table, cols) 或 None；VALUES 之后的内容由调用方收集。"""
        m = re.match(r"^INSERT INTO `([^`]+)`\s*(?:\(([^)]*)\))?\s*VALUES\s*(.*)$", line, re.S)
        if not m:
            return None
        tname = m.group(1).lower()
        if tname not in tables:
            return None
        if m.group(2):
            cols = [x.strip().strip("`").lower() for x in m.group(2).split(",")]
        else:
            cols = [c["name"] for c in tables[tname]["cols"]]
        return tname, cols, m.group(3)

    def handle_values(tname, cols, body):
        nonlocal cur_table, cur_cols, cur_types, buf
        if cur_table != tname or buf:
            flush()
        cur_table = tname
        cur_cols = cols
        cur_types = [col_type_map[tname].get(c, "text") for c in cols]
        rows = split_fields(body.rstrip().rstrip(";"))
        for row in rows:
            if len(row) != len(cur_cols):
                raise RuntimeError("列数不匹配 %s: expect %d got %d" % (tname, len(cur_cols), len(row)))
            vals = []
            for tok, pt in zip(row, cur_types):
                v = literal_to_copy_text(tok, pt)
                vals.append("\\N" if v is None else v)
            buf.append("\t".join(vals) + "\n")
            if len(buf) >= 2000:
                flush()

    pending = None
    body_lines = []
    with open(args.dump, "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            if pending is None:
                if line.startswith("INSERT INTO `"):
                    hdr = handle_insert_header(line)
                    if hdr:
                        pending = hdr
                        body_lines = [hdr[2]] if hdr[2].strip() else []
                        if hdr[2].rstrip().endswith(";"):
                            handle_values(pending[0], pending[1], "\n".join(body_lines))
                            pending = None
                continue
            body_lines.append(line)
            if line.rstrip().endswith(";"):
                handle_values(pending[0], pending[1], "".join(body_lines))
                pending = None
                body_lines = []
    flush()
    conn.commit()
    print("      装载表数=%d 行数合计=%d 耗时=%.1fs" % (len(counts), sum(counts.values()), time.time() - t0), flush=True)

    # 校正 identity 序列
    print("[4/5] 校正 identity 序列", flush=True)
    seq_sql = []
    for t in tables.values():
        for c in t["cols"]:
            if c["auto_inc"]:
                seq_sql.append("SELECT setval(pg_get_serial_sequence('%s.%s', '%s'), COALESCE((SELECT max(%s) FROM %s.%s), 1));" % (
                    args.schema, t["name"], c["name"], q(c["name"]), q(args.schema), q(t["name"])))
    if seq_sql:
        cur.execute("\n".join(seq_sql))
        conn.commit()

    print("[5/5] 建索引/唯一约束/外键", flush=True)
    cur.execute(idx_sql)
    conn.commit()
    cur.execute("ANALYZE")
    conn.commit()
    print("完成: schema=%s tables=%d rows=%d elapsed=%.1fs" % (
        args.schema, len(counts), sum(counts.values()), time.time() - t0), flush=True)
    conn.close()


if __name__ == "__main__":
    main()
