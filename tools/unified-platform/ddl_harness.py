#!/usr/bin/env python3
"""GaussDB DDL 可执行性验证台（PostgreSQL 兼容子集）。

目的：把"SQL 从未被执行过"变成可复现证据。做法：
  1. 建 9 张 ODS 桩表 + 轨迹桩表（模拟现网已存在的表）；
  2. 把 GaussDB 专有子句（DISTRIBUTE BY ...）剥离为 PG 可执行方言；
  3. 逐条执行 sql/01_gaussdb_ddl.sql，记录每条语句的成功/失败；
  4. 跑功能断言：分区创建、带水位校验的分区删除、媒体表分区、审计分区。

用法：
  python3 tools/unified-platform/ddl_harness.py --embedded          # 内置 PG（pgserver）
  python3 tools/unified-platform/ddl_harness.py --dsn postgresql://...  # 外部 PG
  python3 tools/unified-platform/ddl_harness.py --embedded --json   # CI 消费
退出码：0 = 全部语句与断言通过；1 = 有失败。
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DDL = ROOT / "docs/unified-platform/v1.0/sql/01_gaussdb_ddl.sql"

STUBS = """
CREATE SCHEMA IF NOT EXISTS jl_data01;
SET search_path TO jl_data01, public;
CREATE TABLE IF NOT EXISTS jl_data01.ods_rt_szdn_snapshot_flow_addcode (
  big_id varchar(64), platenumber varchar(32), direction varchar(8),
  snapshottime timestamptz NOT NULL, payload jsonb) PARTITION BY RANGE (snapshottime);
CREATE TABLE IF NOT EXISTS jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode (
  big_id varchar(64), platenumber varchar(32), direction varchar(8),
  snapshottime timestamptz NOT NULL, payload jsonb) PARTITION BY RANGE (snapshottime);
CREATE TABLE IF NOT EXISTS jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode (
  guid varchar(64), platenumber varchar(32), direction varchar(8),
  headcapturetime timestamptz NOT NULL, payload jsonb) PARTITION BY RANGE (headcapturetime);
CREATE TABLE IF NOT EXISTS jl_data01.ods_cxzt_fwqclls (
  datauuid varchar(64), plateno varchar(32), direction varchar(8),
  crosstime timestamptz NOT NULL, payload jsonb) PARTITION BY RANGE (crosstime);
CREATE TABLE IF NOT EXISTS jl_data01.ods_szdn_province_border_vehicle_weight_newstructure (
  datauuid varchar(64), "plateNo" varchar(32), direction varchar(8),
  "checkTime" timestamptz NOT NULL, payload jsonb) PARTITION BY RANGE ("checkTime");
CREATE TABLE IF NOT EXISTS jl_data01.ods_lwzxsfsj_fee_records_01 (
  big_id varchar(64), vehicleplate varchar(32), direction varchar(8),
  transtime timestamptz NOT NULL, payload jsonb) PARTITION BY RANGE (transtime);
CREATE TABLE IF NOT EXISTS jl_data01.ods_lwzxsfsj_fee_station_enter_01 (
  big_id varchar(64), identifyvehicleid varchar(32), direction varchar(8),
  entime timestamptz NOT NULL, payload jsonb) PARTITION BY RANGE (entime);
CREATE TABLE IF NOT EXISTS jl_data01.ods_lwzxsfsj_fee_station_exit_01 (
  big_id varchar(64), envehicleid varchar(32), direction varchar(8),
  extime timestamptz NOT NULL, payload jsonb) PARTITION BY RANGE (extime);
CREATE TABLE IF NOT EXISTS jl_data01.zdata_trail_fitting (
  cid varchar(64) NOT NULL, envehicleid varchar(32), entime timestamptz, extime timestamptz NOT NULL,
  entollstationid varchar(32), extollstationid varchar(32), trailpoints jsonb, trailtype varchar(16)
) PARTITION BY RANGE (extime);
CREATE TABLE IF NOT EXISTS jl_data01.zdata_trail_fitting_p20261212
  PARTITION OF jl_data01.zdata_trail_fitting
  FOR VALUES FROM ('2026-12-12') TO ('2026-12-13');
CREATE TABLE IF NOT EXISTS jl_data01.lh_partition_audit_stub (id int);
"""

# GaussDB 专有语法 → PostgreSQL 兼容
COMPAT = [
    (re.compile(r"\s+DISTRIBUTE\s+BY\s+(HASH|REPLICATION)\s*\([^)]*\)", re.I), ""),
    (re.compile(r"\s+DISTRIBUTE\s+BY\s+(HASH|REPLICATION)\b", re.I), ""),
]


@dataclass
class Report:
    statements: int = 0
    failures: list[dict] = field(default_factory=list)
    assertions: list[dict] = field(default_factory=list)

    @property
    def ok(self) -> bool:
        return not self.failures and all(a["ok"] for a in self.assertions)


def split_statements(sql: str) -> list[tuple[int, str]]:
    """按行号切分语句；识别 /* */ 注释块与 $$ 美元引用，避免函数体被截断。"""
    out: list[tuple[int, str]] = []
    buf: list[str] = []
    start = 0
    in_block = False
    in_dollar = False
    for no, line in enumerate(sql.splitlines(), 1):
        stripped = line.strip()
        if in_block:
            if "*/" in stripped:
                in_block = False
            continue
        if not in_dollar and stripped.startswith("/*"):
            in_block = "*/" not in stripped
            continue
        if not in_dollar and (stripped.startswith("--") or not stripped):
            continue
        if not buf:
            start = no
        buf.append(line)
        if stripped.count("$$") % 2 == 1:
            in_dollar = not in_dollar
        if not in_dollar and stripped.endswith(";"):
            out.append((start, "\n".join(buf)))
            buf = []
    if buf:
        out.append((start, "\n".join(buf)))
    return out


def compat(stmt: str) -> str:
    for pat, rep in COMPAT:
        stmt = pat.sub(rep, stmt)
    return stmt


def run(conn, report: Report, sql: str, label: str = "") -> bool:
    try:
        with conn.cursor() as cur:
            cur.execute(sql)
        conn.commit()
        return True
    except Exception as exc:  # noqa: BLE001
        conn.rollback()
        report.failures.append({"label": label, "error": str(exc).strip().splitlines()[0][:300]})
        return False


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--embedded", action="store_true", help="使用 pgserver 内置 PostgreSQL")
    ap.add_argument("--dsn", default=os.environ.get("LH_PG_DSN", ""))
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--ddl", default=str(DDL), help="待验证的 DDL 文件")
    args = ap.parse_args(argv)

    if args.embedded:
        sys.path.insert(0, "/usr/local/lib/python3.12/dist-packages")
        import pgserver  # type: ignore

        srv = pgserver.get_server("/tmp/pgdata", cleanup_mode=None)
        import psycopg  # type: ignore
        conn = psycopg.connect(srv.get_uri(), autocommit=False)
    else:
        import psycopg  # type: ignore
        conn = psycopg.connect(args.dsn, autocommit=False)

    report = Report()
    run(conn, report, STUBS, "stubs")

    sql = Path(args.ddl).read_text(encoding="utf-8")
    for no, stmt in split_statements(sql):
        report.statements += 1
        run(conn, report, compat(stmt), f"L{no}")

    # ---- 功能断言 ----
    def assert_sql(name: str, stmt: str, expect_rows: int | None = None,
                   expect_value=None):
        try:
            with conn.cursor() as cur:
                cur.execute(stmt)
                rows = cur.fetchall() if cur.description else []
            conn.commit()
            if expect_value is not None:
                ok = bool(rows) and rows[0][0] == expect_value
                detail = f"value={rows[0][0] if rows else None}"
            else:
                ok = True if expect_rows is None else len(rows) == expect_rows
                detail = f"rows={len(rows)}"
            report.assertions.append({"name": name, "ok": ok, "detail": detail})
        except Exception as exc:  # noqa: BLE001
            conn.rollback()
            report.assertions.append({"name": name, "ok": False, "detail": str(exc).splitlines()[0][:240]})

    # A1: 水位表主键必须可写入（原 DDL 主键引用不存在的列，建表即失败）
    assert_sql(
        "A1 lh_sync_watermark 可写入",
        "INSERT INTO jl_data01.lh_sync_watermark(target,dataset,part_key,status,row_count) "
        "VALUES ('ICEBERG','ods_rt_szdn_snapshot_flow_addcode','2026-01-01','CONFIRMED',100) ON CONFLICT DO NOTHING",
    )
    # A2: 创建 T-1..T+3 分区
    assert_sql("A2 lh_create_partitions(3)", "SELECT jl_data01.lh_create_partitions(3)")
    assert_sql(
        "A3 日分区已创建",
        "SELECT 1 FROM pg_class WHERE relname = 'ods_rt_szdn_snapshot_flow_addcode_p' "
        "|| to_char(current_date + 1, 'YYYYMMDD')",
        1,
    )
    # A4: 造一个 10 天前的分区，未确认水位时必须跳过
    assert_sql(
        "A4a 旧分区已创建",
        "SELECT jl_data01.lh_create_daily_partition('jl_data01.ods_rt_szdn_snapshot_flow_addcode'::regclass, "
        "current_date - 10)",
    )
    assert_sql("A4b 无水位时 drop 跳过", "SELECT jl_data01.lh_drop_partitions()")
    assert_sql(
        "A4c 未确认分区仍存在",
        "SELECT 1 FROM pg_class WHERE relname = 'ods_rt_szdn_snapshot_flow_addcode_p' "
        "|| to_char(current_date - 10, 'YYYYMMDD')",
        1,
    )
    # A5: 两个下游都确认后才允许删除
    assert_sql(
        "A5a 补齐两个下游水位",
        "INSERT INTO jl_data01.lh_sync_watermark(target,dataset,part_key,status) VALUES "
        "('ICEBERG','ods_rt_szdn_snapshot_flow_addcode',to_char(current_date - 10,'YYYYMMDD'),'CONFIRMED'),"
        "('STARROCKS','ods_rt_szdn_snapshot_flow_addcode',to_char(current_date - 10,'YYYYMMDD'),'CONFIRMED') "
        "ON CONFLICT DO NOTHING",
    )
    assert_sql("A5b 水位齐备后 drop", "SELECT jl_data01.lh_drop_partitions()")
    assert_sql(
        "A5c 分区已删除",
        "SELECT count(*) FROM pg_class WHERE relname = 'ods_rt_szdn_snapshot_flow_addcode_p' "
        "|| to_char(current_date - 10, 'YYYYMMDD')",
        expect_value=0,
    )
    # A6: 媒体表按 business_date 分区可写入
    assert_sql(
        "A6 lh_media_object 分区写入",
        "INSERT INTO jl_data01.lh_media_object(media_id,business_date,media_type,bucket,object_key,size_bytes,sha256) "
        "VALUES ('md_test',current_date,'IMAGE','jx-lh-capture-2026q4','capture/2026/12/12/10/0a/md_test.jpg',350000,"
        "repeat('a',64)) ON CONFLICT DO NOTHING",
    )
    # A7: 审计表月分区可写入
    assert_sql(
        "A7 lh_query_audit 月分区写入",
        "INSERT INTO jl_data01.lh_query_audit(request_id,chain_seq,row_hash) VALUES ('req-1',1,'h')",
    )
    # A8: 保留期配置可读
    assert_sql(
        "A8 保留期配置可读",
        "SELECT jl_data01.lh_retention_days('gaussdb_online')",
        1,
    )

    if args.json:
        print(json.dumps({"ok": report.ok, "statements": report.statements,
                          "failures": report.failures, "assertions": report.assertions},
                         ensure_ascii=False, indent=2))
    else:
        print(f"DDL 语句 {report.statements} 条，失败 {len(report.failures)} 条")
        for f in report.failures:
            print(f"  ✗ {f['label']}: {f['error']}")
        print("功能断言：")
        for a in report.assertions:
            print(f"  {'✓' if a['ok'] else '✗'} {a['name']} ({a['detail']})")
    return 0 if report.ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
