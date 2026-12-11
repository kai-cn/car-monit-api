#!/usr/bin/env python3
"""openGauss 7 / PostgreSQL 18 DDL 可执行性验证台。

目的：把"SQL 从未被执行过"变成可复现证据。做法：
  1. 建 9 张 ODS 桩表 + 轨迹桩表 + 删除门禁探针表（模拟现网已存在的表）；
  2. 剥离单机不支持的 DISTRIBUTE BY（分布式部署下合法，见 ADR-058）；
  3. 逐条执行 sql/01_opengauss_ddl.sql，记录每条语句的成功/失败；
  4. 跑功能断言：分区创建、带水位校验的分区删除、媒体表分区、审计分区。

目标库是 openGauss 7，本地/CI 用 PostgreSQL 18 做回归；两者分区 DDL 不同，
DDL 内部用 lh_is_opengauss() 分支，本脚本按引擎切换断言写法。

用法：
  python3 tools/unified-platform/ddl_harness.py --dsn postgresql://...   # openGauss 7 或 PG18
  python3 tools/unified-platform/ddl_harness.py --embedded               # 内置 PG（仅应急，版本 <18 会告警）
  python3 tools/unified-platform/ddl_harness.py --json                   # CI 消费
退出码：0 = 全部语句与断言通过；1 = 有失败；2 = 引擎版本不满足基线。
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
DDL = ROOT / "docs/unified-platform/v1.0/sql/01_opengauss_ddl.sql"
MIN_PG = 18
MIN_OPENGAUSS = 7

def build_stubs() -> str:
    """桩表：模拟现网已存在的 9 张 ODS 表 + 轨迹表 + 一个用于验证删除门禁的探针表。

    openGauss 7 不支持「先建空壳分区表、再 PARTITION OF」，建表时必须内联至少一个分区，
    因此桩表统一带 p_init 种子分区（上界取运行日 -2），两种引擎都可执行。
    """
    import datetime as _dt

    seed = (_dt.date.today() - _dt.timedelta(days=2)).isoformat()
    probe = (_dt.date.today() - _dt.timedelta(days=10)).isoformat()
    parts = [
        ("ods_rt_szdn_snapshot_flow_addcode", "snapshottime"),
        ("ods_rt_szdn_snapshot_flow_stationcapture_addcode", "snapshottime"),
        ("ods_rt_szdn_snapshot_flow_provcapture_addcode", "headcapturetime"),
        ("ods_cxzt_fwqclls", "crosstime"),
        ("ods_szdn_province_border_vehicle_weight_newstructure", '"checkTime"'),
        ("ods_lwzxsfsj_fee_records_01", "transtime"),
        ("ods_lwzxsfsj_fee_station_enter_01", "entime"),
        ("ods_lwzxsfsj_fee_station_exit_01", "extime"),
    ]
    cols = {
        "ods_rt_szdn_snapshot_flow_addcode": "big_id varchar(64), platenumber varchar(32), direction varchar(8)",
        "ods_rt_szdn_snapshot_flow_stationcapture_addcode": "big_id varchar(64), platenumber varchar(32), direction varchar(8)",
        "ods_rt_szdn_snapshot_flow_provcapture_addcode": "guid varchar(64), platenumber varchar(32), direction varchar(8)",
        "ods_cxzt_fwqclls": "datauuid varchar(64), plateno varchar(32), direction varchar(8)",
        "ods_szdn_province_border_vehicle_weight_newstructure": 'datauuid varchar(64), "plateNo" varchar(32), direction varchar(8)',
        "ods_lwzxsfsj_fee_records_01": "big_id varchar(64), vehicleplate varchar(32), direction varchar(8)",
        "ods_lwzxsfsj_fee_station_enter_01": "big_id varchar(64), identifyvehicleid varchar(32), direction varchar(8)",
        "ods_lwzxsfsj_fee_station_exit_01": "big_id varchar(64), envehicleid varchar(32), direction varchar(8)",
    }
    out = ["CREATE SCHEMA IF NOT EXISTS jl_data01;",
           "SET search_path TO jl_data01, public;"]
    for name, key in parts:
        out.append(
            f"CREATE TABLE IF NOT EXISTS jl_data01.{name} (\n"
            f"  {cols[name]},\n"
            f"  {key} timestamptz NOT NULL, payload jsonb)\n"
            f"  PARTITION BY RANGE ({key}) (PARTITION p_init VALUES LESS THAN ('{seed} 00:00:00'));"
        )
    out.append(
        "CREATE TABLE IF NOT EXISTS jl_data01.zdata_trail_fitting (\n"
        "  cid varchar(64) NOT NULL, envehicleid varchar(32), entime timestamptz,\n"
        "  extime timestamptz NOT NULL, entollstationid varchar(32), extollstationid varchar(32),\n"
        "  trailpoints jsonb, trailtype varchar(16))\n"
        f"  PARTITION BY RANGE (extime) (PARTITION p_init VALUES LESS THAN ('{seed} 00:00:00'));"
    )
    out.append(
        "CREATE TABLE IF NOT EXISTS jl_data01.lh_drop_probe (\n"
        "  id bigint, created_at timestamptz NOT NULL)\n"
        f"  PARTITION BY RANGE (created_at) (PARTITION p_init VALUES LESS THAN ('{probe} 00:00:00'));"
    )
    return "\n".join(out)


# 单机 openGauss / PostgreSQL 都不支持 DISTRIBUTE BY（分布式 openGauss 才合法）
COMPAT = [
    (re.compile(r"\s+DISTRIBUTE\s+BY\s+(HASH|REPLICATION)\s*\([^)]*\)", re.I), ""),
    (re.compile(r"\s+DISTRIBUTE\s+BY\s+(HASH|REPLICATION)\b", re.I), ""),
]

# openGauss 的建表内联分区在 PostgreSQL 上不合法（PG 用 PARTITION OF / ATTACH）。
# PG 只作回归代理，故把内联种子分区翻译成「建父表 + 建子分区」两条语句。
INLINE_PART = re.compile(
    r"PARTITION\s+BY\s+RANGE\s*\((?P<key>[^)]*)\)\s*"
    r"\(\s*PARTITION\s+(?P<part>\w+)\s+VALUES\s+LESS\s+THAN\s*\((?P<bound>[^)]*)\)\s*\)",
    re.I | re.S,
)
CREATE_TABLE = re.compile(r"CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?(?P<name>[\w.]+)", re.I)


@dataclass
class Report:
    statements: int = 0
    engine: str = ""
    server_version: str = ""
    engine_ok: bool = True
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


def compat(stmt: str, engine: str = "opengauss") -> list[str]:
    for pattern, repl in COMPAT:
        stmt = pattern.sub(repl, stmt)
    if engine != "postgres":
        return [stmt]

    m = INLINE_PART.search(stmt)
    if not m:
        return [stmt]
    ct = CREATE_TABLE.search(stmt)
    if not ct:
        return [stmt]
    parent = ct.group("name")
    child = f"{parent}_{m.group('part')}"
    plain = INLINE_PART.sub(f"PARTITION BY RANGE ({m.group('key')})", stmt)
    # PG 的 RANGE 分区只有 FROM/TO，没有 LESS THAN；种子分区下界用 MINVALUE
    seed = (f"CREATE TABLE {child} PARTITION OF {parent} "
            f"FOR VALUES FROM (MINVALUE) TO ({m.group('bound')})")
    return [plain, seed]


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


def detect_engine(conn) -> tuple[str, str]:
    with conn.cursor() as cur:
        cur.execute("SELECT version()")
        ver = cur.fetchone()[0]
    conn.commit()
    if "openGauss" in ver:
        return "opengauss", ver
    return "postgres", ver


def engine_ok(engine: str, ver: str) -> tuple[bool, str]:
    import re as _re

    if engine == "opengauss":
        m = _re.search(r"openGauss\s+(\d+)", ver)
        major = int(m.group(1)) if m else 0
        return major >= MIN_OPENGAUSS, f"openGauss {major} (要求 >= {MIN_OPENGAUSS})"
    m = _re.search(r"PostgreSQL\s+(\d+)", ver)
    major = int(m.group(1)) if m else 0
    return major >= MIN_PG, f"PostgreSQL {major} (要求 >= {MIN_PG})"


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--embedded", action="store_true", help="使用 pgserver 内置 PostgreSQL（仅应急）")
    ap.add_argument("--dsn", default=os.environ.get("LH_PG_DSN", ""))
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--ddl", default=str(DDL), help="待验证的 DDL 文件")
    ap.add_argument("--allow-old-engine", action="store_true",
                    help="允许低于基线的引擎版本（只做语法冒烟，报告标记 warn）")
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

    engine, ver = detect_engine(conn)
    ok_engine, engine_note = engine_ok(engine, ver)
    if not ok_engine and not args.allow_old_engine:
        print(f"引擎版本不满足基线：{engine_note}；{ver[:80]}", file=sys.stderr)
        print("如只做语法冒烟，加 --allow-old-engine（结果不计入验收）。", file=sys.stderr)
        return 2

    report = Report()
    report.engine = engine
    report.server_version = ver
    report.engine_ok = ok_engine

    # 幂等：先清掉上一轮的 schema，避免残留分区干扰
    with conn.cursor() as cur:
        cur.execute("DROP SCHEMA IF EXISTS jl_data01 CASCADE")
    conn.commit()

    for no, stmt in split_statements(build_stubs()):
        for piece in compat(stmt, engine):
            run(conn, report, piece, f"stub L{no}")

    sql = Path(args.ddl).read_text(encoding="utf-8")
    for no, stmt in split_statements(sql):
        report.statements += 1
        for piece in compat(stmt, engine):
            run(conn, report, piece, f"L{no}")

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

    def part_exists_sql(parent: str, day_expr: str) -> str:
        """分区存在性断言：openGauss 查 pg_partition，PostgreSQL 查 pg_class。"""
        if engine == "opengauss":
            return ("SELECT 1 FROM pg_partition WHERE parentid = "
                    f"'jl_data01.{parent}'::regclass AND relname = 'p' || to_char({day_expr}, 'YYYYMMDD')")
        return ("SELECT 1 FROM pg_class WHERE relname = "
                f"'{parent}_p' || to_char({day_expr}, 'YYYYMMDD')")

    # A1: 水位表主键必须可写入（原 DDL 主键引用不存在的列，建表即失败）
    assert_sql(
        "A1 lh_sync_watermark 可写入",
        "INSERT INTO jl_data01.lh_sync_watermark(target,dataset,part_key,status,row_count) "
        "VALUES ('ICEBERG','ods_rt_szdn_snapshot_flow_addcode','2026-01-01','CONFIRMED',100) ON CONFLICT DO NOTHING",
    )
    # A2: 创建 T-1..T+3 分区
    assert_sql("A2 lh_create_partitions(3)", "SELECT jl_data01.lh_create_partitions(3)")
    assert_sql("A3 日分区已创建", part_exists_sql("ods_rt_szdn_snapshot_flow_addcode", "current_date + 1"), 1)

    # A4: 探针表建 11 个日分区，未确认水位时必须跳过删除
    assert_sql(
        "A4a 探针表分区就绪",
        "DO $$ DECLARE d date; BEGIN "
        "FOR d IN SELECT generate_series(current_date - 10, current_date, interval '1 day')::date LOOP "
        "PERFORM jl_data01.lh_create_daily_partition('jl_data01.lh_drop_probe'::regclass, d); "
        "END LOOP; END $$",
    )
    assert_sql("A4b 无水位时 drop 跳过", "SELECT jl_data01.lh_drop_partitions()")
    assert_sql("A4c 未确认分区仍存在", part_exists_sql("lh_drop_probe", "current_date - 10"), 1)

    # A5: 两个下游都确认后才允许删除
    assert_sql(
        "A5a 补齐两个下游水位",
        "INSERT INTO jl_data01.lh_sync_watermark(target,dataset,part_key,status) VALUES "
        "('ICEBERG','lh_drop_probe',to_char(current_date - 10,'YYYYMMDD'),'CONFIRMED'),"
        "('STARROCKS','lh_drop_probe',to_char(current_date - 10,'YYYYMMDD'),'CONFIRMED') "
        "ON CONFLICT DO NOTHING",
    )
    assert_sql("A5b 水位齐备后 drop", "SELECT jl_data01.lh_drop_partitions()")
    assert_sql("A5c 分区已删除", part_exists_sql("lh_drop_probe", "current_date - 10"), expect_value=None, expect_rows=0)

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
    assert_sql("A8 保留期配置可读", "SELECT jl_data01.lh_retention_days('gaussdb_online')", 1)

    if args.json:
        print(json.dumps({"ok": report.ok, "engine": engine, "server_version": ver,
                          "engine_ok": ok_engine, "statements": report.statements,
                          "failures": report.failures, "assertions": report.assertions},
                         ensure_ascii=False, indent=2))
    else:
        tag = "" if ok_engine else "  ⚠ 低于基线版本，仅语法冒烟"
        print(f"引擎：{engine_note}{tag}")
        print(f"DDL 语句 {report.statements} 条，失败 {len(report.failures)} 条")
        for f in report.failures:
            print(f"  ✗ {f['label']}: {f['error']}")
        print("功能断言：")
        for a in report.assertions:
            print(f"  {'✓' if a['ok'] else '✗'} {a['name']} ({a['detail']})")
    return 0 if report.ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
