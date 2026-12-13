#!/usr/bin/env python3
"""契约工具链自测（stdlib unittest，无额外依赖）。

覆盖三类断言：
1. JCS 规范化与 RFC 8785 向量一致
2. 契约生成可复现、无漂移
3. 校验器与门禁**确实能抓到错误**（只测"通过"等于没测）

运行：
    python3 tools/unified-platform/tests/test_toolchain.py
    python3 -m unittest discover -s tools/unified-platform/tests -v
"""

from __future__ import annotations

import json
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

TOOL_DIR = Path(__file__).resolve().parents[1]
REPO_ROOT = TOOL_DIR.parents[1]
sys.path.insert(0, str(TOOL_DIR))

import jcs  # noqa: E402
import validate_events  # noqa: E402


def run_tool(name: str, *args: str, cwd: Path | None = None) -> subprocess.CompletedProcess:
    return subprocess.run(
        [sys.executable, str(TOOL_DIR / name), *args],
        cwd=str(cwd or REPO_ROOT),
        capture_output=True,
        text=True,
    )


def golden(name: str) -> dict:
    return json.loads(
        (REPO_ROOT / "contracts/unified-platform/examples" / f"{name}.json").read_text(
            encoding="utf-8"
        )
    )


class TestJcs(unittest.TestCase):
    """RFC 8785 一致性与边界。"""

    def test_selftest_vectors(self) -> None:
        proc = run_tool("jcs.py", "--selftest")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)

    def test_key_order_is_utf16(self) -> None:
        # U+1F600（代理对 D83D DE00）在 UTF-16 下小于 U+FFFD，但码点更大
        got = jcs.canonicalize({"\ufffd": 1, "\U0001f600": 2})
        self.assertEqual(got, '{"\U0001f600":2,"\ufffd":1}')

    def test_number_formatting(self) -> None:
        cases = [
            (1.0, "1"),
            (1e21, "1e+21"),
            (1e-7, "1e-7"),
            (0.000001, "0.000001"),
            (-0.0, "0"),
            (123456789012345678901234.0, "1.2345678901234569e+23"),
        ]
        for value, expect in cases:
            self.assertEqual(jcs.canonicalize(value), expect, value)

    def test_rejects_nan_and_inf(self) -> None:
        for bad in (float("nan"), float("inf"), float("-inf")):
            with self.assertRaises(jcs.JcsError):
                jcs.canonicalize(bad)

    def test_rejects_non_string_key(self) -> None:
        with self.assertRaises(jcs.JcsError):
            jcs.canonicalize({1: "a"})

    def test_hash_excludes_volatile_fields(self) -> None:
        base = {
            "sourceSystem": "HUAWEI_IOTDA",
            "sourceEventType": "GantryCapture",
            "sourceKey": "k1",
            "operation": "INSERT",
            "payload": {"a": 1},
        }
        h1 = jcs.payload_hash(base)
        h2 = jcs.payload_hash({**base, "ingestTime": "2026-12-11T00:00:00Z", "kafkaOffset": 9})
        self.assertEqual(h1, h2, "ingestTime/kafkaOffset 不应参与 payloadHash")

    def test_hash_changes_with_payload(self) -> None:
        base = {
            "sourceSystem": "HUAWEI_IOTDA",
            "sourceEventType": "GantryCapture",
            "sourceKey": "k1",
            "operation": "INSERT",
            "payload": {"a": 1},
        }
        self.assertNotEqual(jcs.payload_hash(base), jcs.payload_hash({**base, "payload": {"a": 2}}))


class TestGeneration(unittest.TestCase):
    """契约产物必须可复现且与注册表同步。"""

    def test_no_drift(self) -> None:
        proc = run_tool("gen_contracts.py", "--check")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)

    def test_artifact_count(self) -> None:
        index = json.loads(
            (REPO_ROOT / "contracts/unified-platform/index.json").read_text(encoding="utf-8")
        )
        self.assertEqual(index["count"], 12)
        self.assertEqual(len(index["sources"]), 12)

    def test_schema_is_self_contained(self) -> None:
        """产物不得含外部 $ref，否则消费方需要联网或解析相对路径。"""
        for path in (REPO_ROOT / "contracts/unified-platform/json-schema").rglob("*.json"):
            text = path.read_text(encoding="utf-8")
            self.assertNotIn('"$ref": "..', text, f"{path} 含外部 $ref")
            self.assertNotIn('"$ref": "http', text, f"{path} 含远程 $ref")


class TestValidator(unittest.TestCase):
    """校验器必须放过合法事件、抓住非法事件。"""

    def setUp(self) -> None:
        self.validator = validate_events.Validator()
        self.sample = golden("HUAWEI_IOTDA.GantryCapture")

    def codes(self, event: dict) -> list[str]:
        return [i.code for i in self.validator.validate(event, 1)]

    def test_golden_passes(self) -> None:
        self.assertEqual(self.codes(self.sample), [])

    def test_unknown_source(self) -> None:
        bad = {**self.sample, "sourceSystem": "NOT_A_SOURCE"}
        self.assertIn("S003", self.codes(bad))

    def test_event_id_prefix_mismatch(self) -> None:
        bad = {**self.sample, "eventId": "ETC_CENTER:GantryCapture:SAMPLE-0001"}
        self.assertIn("E002", self.codes(bad))

    def test_event_id_type_mismatch(self) -> None:
        bad = {**self.sample, "eventId": "IOTDA:StationCapture:SAMPLE-0001"}
        self.assertIn("E003", self.codes(bad))

    def test_source_key_mismatch(self) -> None:
        bad = {**self.sample, "sourceKey": "OTHER"}
        self.assertIn("E006", self.codes(bad))

    def test_unsupported_operation(self) -> None:
        # GantryCapture 注册表只支持 INSERT/UPDATE
        bad = {**self.sample, "operation": "DELETE", "payload": {}}
        self.assertIn("E007", self.codes(bad))

    def test_delete_must_have_empty_payload(self) -> None:
        # FeeRecord 支持 DELETE 时才有意义；这里直接构造 GantryCapture 的 DELETE
        bad = {**self.sample, "operation": "DELETE"}
        self.assertIn("E007", self.codes(bad))

    def test_version_quality_mismatch(self) -> None:
        bad = {**self.sample, "sourceVersion": "lsn-1", "versionQuality": "SOURCE_VERSION_UNKNOWN"}
        self.assertIn("V002", self.codes(bad))

    def test_missing_version_must_be_unknown(self) -> None:
        bad = {**self.sample, "sourceVersion": None, "versionQuality": "ORDERED"}
        self.assertIn("V001", self.codes(bad))

    def test_business_date_mismatch(self) -> None:
        # eventTime 2026-12-11T02:20:30Z 在 Asia/Shanghai 是 10:20，业务日应为 12-11
        bad = {**self.sample, "businessDate": "2026-12-10"}
        self.assertIn("T006", self.codes(bad))

    def test_event_time_without_timezone(self) -> None:
        bad = {**self.sample, "eventTime": "2026-12-11 02:20:30"}
        self.assertIn("T002", self.codes(bad))

    def test_event_time_future_skew(self) -> None:
        bad = {**self.sample, "eventTime": "2026-12-11T02:30:00.000Z"}  # 比 ingest 晚 9 分钟
        self.assertIn("T004", self.codes(bad))

    def test_hash_mismatch(self) -> None:
        bad = {**self.sample, "payloadHash": "sha256:" + "0" * 64}
        self.assertIn("H002", self.codes(bad))

    def test_missing_primary_key_in_payload(self) -> None:
        payload = dict(self.sample["payload"])
        payload.pop("big_id")
        bad = {**self.sample, "payload": payload}
        self.assertIn("E005", self.codes(bad))

    def test_plate_group_mismatch_is_warning(self) -> None:
        bad = {**self.sample, "plateGroupKey": "赣B21E86"}
        issues = self.validator.validate(bad, 1)
        warn_codes = [i.code for i in issues if i.level == "warn"]
        self.assertIn("P002", warn_codes)

    def test_malformed_json_line(self) -> None:
        issues, count = validate_events.validate_stream(["{not json"])
        self.assertEqual(count, 1)
        self.assertIn("S000", [i.code for i in issues])

    def test_blank_lines_ignored(self) -> None:
        issues, count = validate_events.validate_stream(["", "   ", "// comment"])
        self.assertEqual(count, 0)
        self.assertEqual(issues, [])


class TestMetricDiff(unittest.TestCase):
    """双跑比对：四类阈值判定与缺失键处理。"""

    def test_selftest(self) -> None:
        proc = run_tool("metric_diff.py", "--selftest")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)

    def test_registry_rules_all_parse(self) -> None:
        import metric_diff

        rows = metric_diff.load_registry(
            REPO_ROOT / "docs/unified-platform/appendix/C-指标注册表.csv"
        )
        self.assertEqual(len(rows), 35)
        for mid, row in rows.items():
            metric_diff.tolerance_for(row)  # 不抛异常即通过

    def test_missing_key_is_failure_not_zero(self) -> None:
        """新实现漏算必须判失败，不能当成 0 后"恰好相等"。"""
        import metric_diff

        old = metric_diff.Series()
        new = metric_diff.Series()
        old.add("m", "p", "w", "100")
        registry = {"m": {"阈值": "0 差", "阈值规则": "exact"}}
        tols = {"m": metric_diff.tolerance_for(registry["m"])}
        diffs = metric_diff.diff_series(old, new, registry, tols)
        self.assertEqual(diffs[0].verdict, "MISSING_NEW")

    def test_blocked_metric_not_compared(self) -> None:
        import metric_diff

        old = metric_diff.Series()
        new = metric_diff.Series()
        old.add("m", "p", "w", "1")
        new.add("m", "p", "w", "999")
        registry = {"m": {"阈值": "BLOCKED", "阈值规则": "blocked"}}
        tols = {"m": metric_diff.tolerance_for(registry["m"])}
        diffs = metric_diff.diff_series(old, new, registry, tols)
        self.assertEqual(diffs[0].verdict, "BLOCKED")

    def test_unknown_metric_flagged(self) -> None:
        import metric_diff

        old = metric_diff.Series()
        new = metric_diff.Series()
        old.add("ghost", "p", "w", "1")
        new.add("ghost", "p", "w", "1")
        diffs = metric_diff.diff_series(old, new, {}, {})
        self.assertEqual(diffs[0].verdict, "UNKNOWN_METRIC")

    def test_topn_order_insensitive(self) -> None:
        import metric_diff

        tol = metric_diff.Tolerance("topn", 0.99)
        verdict, _, _ = metric_diff.compare_value("a|b|c", "c|a|b", tol)
        self.assertEqual(verdict, "PASS")

    def test_topn_detects_swap(self) -> None:
        import metric_diff

        tol = metric_diff.Tolerance("topn", 0.99)
        verdict, _, _ = metric_diff.compare_value("a|b|c", "a|b|x", tol)
        self.assertEqual(verdict, "FAIL")

    def test_unparsable_rule_raises(self) -> None:
        import metric_diff

        with self.assertRaises(ValueError):
            metric_diff.parse_rule("大概差不多")


class TestReconcile(unittest.TestCase):
    """Bronze 对账：缺口切分与登记表求差。"""

    def test_selftest(self) -> None:
        proc = run_tool("reconcile_bronze.py", "--selftest")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)

    def test_signed_gap_does_not_block(self) -> None:
        import reconcile_bronze as rb

        kafka = {("t", 0): rb.Partition("t", 0, 0, 10)}
        bronze = {("t", 0): [(0, 4)]}
        reg = [rb.Gap("t", 0, 5, 9, "SIGNED_GAP")]
        s = rb.summarize(rb.reconcile(kafka, bronze, reg))
        self.assertEqual(s["unexplained"], 0)
        self.assertEqual(s["pending"], 0)

    def test_pending_gap_blocks(self) -> None:
        import reconcile_bronze as rb

        kafka = {("t", 0): rb.Partition("t", 0, 0, 10)}
        bronze = {("t", 0): [(0, 4)]}
        reg = [rb.Gap("t", 0, 5, 9, "PENDING_GAP")]
        s = rb.summarize(rb.reconcile(kafka, bronze, reg))
        self.assertEqual(s["pending"], 5)

    def test_emit_sql_mentions_iceberg_table(self) -> None:
        proc = run_tool("reconcile_bronze.py", "--emit-sql")
        self.assertEqual(proc.returncode, 0)
        self.assertIn("lake.bronze.bronze_raw_event", proc.stdout)
        self.assertIn("ctl.pre_bronze_gap", proc.stdout)


class TestMigrations(unittest.TestCase):
    """迁移集必须与附录 E 同步，且按引擎分流。"""

    def test_no_drift(self) -> None:
        proc = run_tool("gen_migrations.py", "--check")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)

    def test_table_split(self) -> None:
        ctl = (REPO_ROOT / "deploy/sql/unified-platform/ctl/V1__baseline.sql").read_text(
            encoding="utf-8"
        )
        lake = "".join(
            p.read_text(encoding="utf-8")
            for p in sorted((REPO_ROOT / "deploy/sql/unified-platform/lake").glob("*.sql"))
        )
        self.assertIn("ctl.leader_epoch", ctl)
        self.assertNotIn("lake.", ctl)
        self.assertIn("lake.bronze.bronze_raw_event", lake)
        self.assertNotIn("ctl.", lake)


class FakeEs:
    """最小 ES 桩：只实现门禁用到的四个接口。"""

    def __init__(self) -> None:
        self.indices: dict[str, dict] = {}
        self.alias: dict[str, list[str]] = {}
        self.calls: list[tuple[str, str, dict | None]] = []

    def handle(self, method: str, path: str, body: dict | None) -> tuple[int, dict]:
        self.calls.append((method, path, body))
        parts = [p for p in path.strip("/").split("/") if p]
        if method == "GET" and parts and parts[-1] == "_count":
            index = parts[0]
            if index not in self.indices:
                return 404, {"error": "index_not_found"}
            return 200, {"count": self.indices[index]["count"]}
        if method == "GET" and parts[:1] == ["_alias"]:
            name = parts[1]
            idx = self.alias.get(name, [])
            if not idx:
                return 404, {"error": "alias_not_found"}
            return 200, {i: {"aliases": {name: {}}} for i in idx}
        if method == "GET" and parts[-1] == "_mapping":
            index = parts[0]
            if index not in self.indices:
                return 404, {"error": "index_not_found"}
            return 200, {index: {"mappings": {"_meta": self.indices[index].get("meta", {})}}}
        if method == "POST" and parts == ["_aliases"]:
            for action in (body or {}).get("actions", []):
                if "remove" in action:
                    name = action["remove"]["alias"]
                    self.alias[name] = [i for i in self.alias.get(name, []) if i != action["remove"]["index"]]
                if "add" in action:
                    name = action["add"]["alias"]
                    self.alias.setdefault(name, [])
                    if action["add"]["index"] not in self.alias[name]:
                        self.alias[name].append(action["add"]["index"])
            return 200, {"acknowledged": True}
        return 400, {"error": f"unhandled {method} {path}"}


class TestEsCutover(unittest.TestCase):
    """ES 五步门禁：逻辑自检 + 用桩服务器跑通 readiness→activate→rollback。"""

    def test_selftest(self) -> None:
        proc = run_tool("es_cutover.py", "selftest")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)

    def setUp(self) -> None:
        import es_cutover

        self.mod = es_cutover
        self.fake = FakeEs()
        self.fake.indices = {
            "traffic_v1": {"count": 1000, "meta": {"engine": "legacy"}},
            "traffic_v2": {"count": 1000, "meta": {"engine": "new", "mappingVersion": "v3"}},
        }
        self.fake.alias = {"traffic": ["traffic_v1"]}

        fake = self.fake

        class Client(es_cutover.EsClient):
            def __init__(self, base: str, timeout: float = 5.0) -> None:  # noqa: ARG002
                self.base = base
                self.timeout = timeout

            def request(self, method, path, body=None):
                return fake.handle(method, path, body)

        self.Client = Client
        self._orig = es_cutover.EsClient
        self._orig_state = es_cutover.STATE_DIR
        es_cutover.EsClient = Client
        self.tmp = Path(tempfile.mkdtemp(prefix="es-cutover-"))
        es_cutover.STATE_DIR = self.tmp / "state"

    def tearDown(self) -> None:
        self.mod.EsClient = self._orig
        self.mod.STATE_DIR = self._orig_state
        shutil.rmtree(self.tmp, ignore_errors=True)

    def readiness_report(self, **over) -> dict:
        base = {
            "counts": {"source": 1000, "target": 1000},
            "rebuild_domain": {"stale_docs": 0},
            "payload_hash": {"sampled": 200, "matched": 200},
            "attested_by": "张工",
            "mapping_version": "v3",
        }
        base.update(over)
        return base

    def test_activate_requires_report(self) -> None:
        code = self.mod.main(
            [
                "activate", "--es", "http://fake", "--alias", "traffic",
                "--target", "traffic_v2", "--report", str(self.tmp / "missing.json"),
            ]
        )
        self.assertEqual(code, 2)
        self.assertEqual(self.fake.alias["traffic"], ["traffic_v1"])

    def test_activate_refuses_bad_report(self) -> None:
        report = self.tmp / "r.json"
        report.write_text(json.dumps(self.readiness_report(counts={"source": 1000, "target": 900})), encoding="utf-8")
        code = self.mod.main(
            ["activate", "--es", "http://fake", "--alias", "traffic",
             "--target", "traffic_v2", "--report", str(report)]
        )
        self.assertEqual(code, 1)
        self.assertEqual(self.fake.alias["traffic"], ["traffic_v1"], "拒绝时不得改动别名")

    def test_activate_swaps_atomically(self) -> None:
        report = self.tmp / "r.json"
        report.write_text(json.dumps(self.readiness_report()), encoding="utf-8")
        code = self.mod.main(
            ["activate", "--es", "http://fake", "--alias", "traffic",
             "--target", "traffic_v2", "--report", str(report)]
        )
        self.assertEqual(code, 0)
        self.assertEqual(self.fake.alias["traffic"], ["traffic_v2"])
        swaps = [c for c in self.fake.calls if c[1] == "/_aliases"]
        self.assertEqual(len(swaps), 1, "别名切换必须是单次请求")

    def test_activate_rejects_source_mismatch(self) -> None:
        report = self.tmp / "r.json"
        report.write_text(json.dumps(self.readiness_report()), encoding="utf-8")
        code = self.mod.main(
            ["activate", "--es", "http://fake", "--alias", "traffic",
             "--target", "traffic_v2", "--source", "traffic_v0", "--report", str(report)]
        )
        self.assertEqual(code, 1)
        self.assertEqual(self.fake.alias["traffic"], ["traffic_v1"])

    def test_dry_run_does_not_change_alias(self) -> None:
        report = self.tmp / "r.json"
        report.write_text(json.dumps(self.readiness_report()), encoding="utf-8")
        code = self.mod.main(
            ["activate", "--es", "http://fake", "--alias", "traffic",
             "--target", "traffic_v2", "--report", str(report), "--dry-run"]
        )
        self.assertEqual(code, 0)
        self.assertEqual(self.fake.alias["traffic"], ["traffic_v1"])

    def test_readiness_reports_not_ready(self) -> None:
        out = self.tmp / "readiness.json"
        code = self.mod.main(
            ["readiness", "--es", "http://fake", "--alias", "traffic",
             "--target", "traffic_v2", "--source", "traffic_v1",
             "--mapping-version", "v3", "--stale-docs", "5",
             "--hash-sampled", "10", "--hash-matched", "9",
             "--attested-by", "", "--out", str(out)]
        )
        self.assertEqual(code, 1)
        data = json.loads(out.read_text(encoding="utf-8"))
        self.assertFalse(data["ok"])
        joined = " ".join(data["problems"])
        self.assertIn("REBUILD", joined)
        self.assertIn("payloadHash", joined)
        self.assertIn("attested_by", joined)


class TestSpecLint(unittest.TestCase):
    """门禁必须在文档被改坏时失败，而不是永远绿灯。"""

    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="speclint-"))
        # 整份 docs 复制（跳过大二进制），否则正文里指向 ../flink/*、../v3/*
        # 的相对链接会被误判为断链。附录 E 是 .sql，必须保留。
        def ignore(directory: str, names: list[str]) -> set[str]:
            keep = {"E-核心DDL.sql"}
            # v1.0/sql 是可执行 DDL，C01 会校验正文对它们的链接，必须保留
            in_baseline_sql = directory.replace("\\", "/").endswith("unified-platform/v1.0/sql")
            return {
                n
                for n in names
                if n.endswith((".pdf", ".xlsx"))
                or (n.endswith(".sql") and n not in keep and not in_baseline_sql)
            }

        shutil.copytree(REPO_ROOT / "docs", self.tmp / "docs", ignore=ignore)
        # C12 需要迁移集与 DDL 对照
        shutil.copytree(
            REPO_ROOT / "deploy/sql/unified-platform",
            self.tmp / "deploy/sql/unified-platform",
        )
        # README §2.3 链接到 tools/ 与 contracts/
        for rel in ("tools/unified-platform", "contracts/unified-platform"):
            shutil.copytree(REPO_ROOT / rel, self.tmp / rel)
        # C12 对"生成型"迁移（lake/V2、V3）要求生成器真实存在，
        # 否则等于允许用一行注释绕过反向检查。
        gen = REPO_ROOT / "car-monit-lakehouse/scripts/gen_lake_migrations.py"
        if gen.exists():
            (self.tmp / "car-monit-lakehouse/scripts").mkdir(parents=True, exist_ok=True)
            shutil.copy2(gen, self.tmp / "car-monit-lakehouse/scripts/gen_lake_migrations.py")

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def lint(self) -> subprocess.CompletedProcess:
        return run_tool("spec_lint.py", "--root", str(self.tmp), "-q")

    def test_clean_copy_passes(self) -> None:
        proc = self.lint()
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)

    # -- C12 反证：证明豁免不是"关掉门禁" ------------------------------

    def test_handwritten_migration_extra_table_detected(self) -> None:
        """手写迁移多出一张附录 E 没有的表 → 必须红。

        生成型文件（lake/V2、V3）豁免反向检查，但**手写**文件不豁免。
        如果这条不红，说明豁免范围写宽了，任何手写迁移都能偷偷加表。
        """

        extra = self.tmp / "deploy/sql/unified-platform/ctl/V9__rogue.sql"
        extra.write_text(
            "CREATE TABLE IF NOT EXISTS ctl.rogue_table (id bigint);\n", encoding="utf-8"
        )
        proc = self.lint()
        self.assertEqual(proc.returncode, 1, proc.stdout)
        self.assertIn("C12", proc.stdout)
        self.assertIn("ctl.rogue_table", proc.stdout)

    def test_generated_migration_without_generator_detected(self) -> None:
        """声称"由脚本生成"但生成器不存在 → 必须红。

        这是豁免机制自身的守卫：否则往手写文件头贴一行
        "由 gen_lake_migrations.py 生成" 就能绕过反向检查。
        """

        gen = self.tmp / "car-monit-lakehouse/scripts/gen_lake_migrations.py"
        self.assertTrue(gen.exists(), "夹具应已复制生成器")
        gen.unlink()
        proc = self.lint()
        self.assertEqual(proc.returncode, 1, proc.stdout)
        self.assertIn("C12", proc.stdout)
        self.assertIn("生成器不存在", proc.stdout)

    def test_broken_link_detected(self) -> None:
        readme = self.tmp / "docs/unified-platform/README.md"
        readme.write_text(
            readme.read_text(encoding="utf-8") + "\n[x](./not-exist.md)\n", encoding="utf-8"
        )
        proc = self.lint()
        self.assertEqual(proc.returncode, 1)
        self.assertIn("C01", proc.stdout)

    def test_matrix_row_removed_detected(self) -> None:
        csv_path = self.tmp / "docs/unified-platform/appendix/A-Portal接口迁移矩阵.csv"
        lines = csv_path.read_text(encoding="utf-8-sig").splitlines()
        csv_path.write_text("\n".join(lines[:-1]) + "\n", encoding="utf-8-sig")
        proc = self.lint()
        self.assertEqual(proc.returncode, 1)
        self.assertIn("C05", proc.stdout)

    def test_matrix_empty_cell_detected(self) -> None:
        csv_path = self.tmp / "docs/unified-platform/appendix/A-Portal接口迁移矩阵.csv"
        text = csv_path.read_text(encoding="utf-8-sig")
        # 把第一行数据的一个描述清空（最后一列）
        lines = text.splitlines()
        cols = lines[1].split(",")
        cols[-1] = ""
        lines[1] = ",".join(cols)
        csv_path.write_text("\n".join(lines) + "\n", encoding="utf-8-sig")
        proc = self.lint()
        self.assertEqual(proc.returncode, 1)
        self.assertIn("C05", proc.stdout)

    def test_adr_gap_detected(self) -> None:
        path = self.tmp / "docs/unified-platform/spec-legacy/05-ADR与待决事项.md"
        text = path.read_text(encoding="utf-8")
        path.write_text(text.replace("### ADR-015", "### ADR-099", 1), encoding="utf-8")
        proc = self.lint()
        self.assertEqual(proc.returncode, 1)
        self.assertIn("C03", proc.stdout)

    def test_open_gap_detected(self) -> None:
        path = self.tmp / "docs/unified-platform/spec-legacy/05-ADR与待决事项.md"
        text = path.read_text(encoding="utf-8")
        path.write_text(text.replace("OPEN-020", "OPEN-099", 1), encoding="utf-8")
        proc = self.lint()
        self.assertEqual(proc.returncode, 1)
        self.assertIn("C04", proc.stdout)

    def test_mermaid_imbalance_detected(self) -> None:
        path = self.tmp / "docs/unified-platform/spec-legacy/01-总体架构设计.md"
        text = path.read_text(encoding="utf-8")
        start = text.find("```mermaid\nflowchart")
        self.assertGreater(start, -1, "未找到 flowchart 块")
        fence_end = text.find("```", start + 3)
        block = text[start:fence_end]
        # 删掉该块最后一个 end 行（可能带缩进），制造 subgraph/end 不平衡
        matches = list(re.finditer(r"^[ \t]*end[ \t]*$", block, re.M))
        self.assertTrue(matches, "该块没有 end 行")
        last = matches[-1]
        mutated = block[: last.start()] + block[last.end() :]
        path.write_text(text[:start] + mutated + text[fence_end:], encoding="utf-8")
        proc = self.lint()
        self.assertEqual(proc.returncode, 1)
        self.assertIn("C08", proc.stdout)

    def test_metric_rule_inconsistent_detected(self) -> None:
        """阈值列说"0 差"，规则列写 topn，属于两列各说各话。"""
        path = self.tmp / "docs/unified-platform/appendix/C-指标注册表.csv"
        lines = path.read_text(encoding="utf-8-sig").splitlines()
        header = lines[0].split(",")
        i_rule = header.index("阈值规则")
        cols = lines[1].split(",")
        cols[i_rule] = "topn:0.99"
        lines[1] = ",".join(cols)
        path.write_text("\n".join(lines) + "\n", encoding="utf-8-sig")
        proc = self.lint()
        self.assertEqual(proc.returncode, 1)
        self.assertIn("C11", proc.stdout)

    def test_migration_table_missing_detected(self) -> None:
        path = self.tmp / "deploy/sql/unified-platform/ctl/V1__baseline.sql"
        text = path.read_text(encoding="utf-8")
        start = text.find("CREATE TABLE IF NOT EXISTS ctl.leader_epoch")
        self.assertGreater(start, -1)
        stop = text.find(";", start) + 1
        path.write_text(text[:start] + text[stop:], encoding="utf-8")
        proc = self.lint()
        self.assertEqual(proc.returncode, 1)
        self.assertIn("C12", proc.stdout)

    def test_ddl_table_removed_detected(self) -> None:
        path = self.tmp / "docs/unified-platform/appendix/E-核心DDL.sql"
        text = path.read_text(encoding="utf-8")
        start = text.find("CREATE TABLE IF NOT EXISTS ctl.leader_epoch")
        self.assertGreater(start, -1)
        stop = text.find(";", start) + 1
        path.write_text(text[:start] + text[stop:], encoding="utf-8")
        proc = self.lint()
        self.assertEqual(proc.returncode, 1)
        self.assertIn("C10", proc.stdout)

    def test_baseline_doc_link_broken_detected(self) -> None:
        """v1.0/ 是唯一架构基线，它的断链必须被查出来（2026-12-11 才纳入 C01）。

        回归背景：此前 C01 只扫 spec-legacy/，真正要照着做的基线文档反而没人查，
        首轮接入就查出 `v1.0/14` 指向 `../flink/23` 的真断链。
        """
        path = self.tmp / "docs/unified-platform/v1.0/14-版本基线与镜像清单.md"
        path.write_text(
            path.read_text(encoding="utf-8") + "\n[x](./not-exist.md)\n",
            encoding="utf-8",
        )
        proc = self.lint()
        self.assertEqual(proc.returncode, 1)
        self.assertIn("C01", proc.stdout)

    def test_legacy_move_does_not_silence_c01(self) -> None:
        """把 01–10 挪走后，门禁不能因为“扫不到文件”而静默变绿。"""
        moved = self.tmp / "docs/unified-platform/spec-legacy/01-总体架构设计.md"
        self.assertTrue(moved.exists(), "spec-legacy/ 下应能找到 01-总体架构设计.md")
        text = moved.read_text(encoding="utf-8")
        moved.write_text(text + "\n[x](./not-exist.md)\n", encoding="utf-8")
        proc = self.lint()
        self.assertEqual(proc.returncode, 1)
        self.assertIn("C01", proc.stdout)

    def test_spec_legacy_index_is_link_checked(self) -> None:
        """谱系索引页也要查链接，否则等于给读者一张错地图。"""
        path = self.tmp / "docs/unified-platform/spec-legacy/README.md"
        self.assertTrue(path.exists())
        path.write_text(
            path.read_text(encoding="utf-8") + "\n[x](../not-exist.md)\n",
            encoding="utf-8",
        )
        proc = self.lint()
        self.assertEqual(proc.returncode, 1)
        self.assertIn("C01", proc.stdout)


class WorkflowGateTest(unittest.TestCase):
    """CI 工作流自洽：门禁自己写错了必须能被门禁抓到。

    真实事故：第五轮新增 python-suites job 时漏了同步 gate.needs，gate 里的
    needs.python-suites.result 取到空串，导致 gate 恒红；日志只说"门禁未通过"。
    """

    def setUp(self) -> None:
        import workflow_check

        self.mod = workflow_check
        self.original = workflow_check.WORKFLOW.read_text(encoding="utf-8")

    def test_current_workflow_is_consistent(self) -> None:
        self.assertEqual(self.mod.check(), [])

    def test_missing_need_detected(self) -> None:
        broken = self.original.replace(", python-suites, ddl-harness]", ", ddl-harness]", 1)
        self.assertNotEqual(broken, self.original, "构造失败：没找到 needs 行")
        self.assertTrue(any("W01" in e for e in self.mod.check_text(broken)))

    def test_unknown_need_detected(self) -> None:
        broken = self.original.replace("toolchain-tests, lakehouse", "toolchain-tests, ghost-job", 1)
        self.assertTrue(any("W02" in e for e in self.mod.check_text(broken)))

    def test_gate_without_always_detected(self) -> None:
        broken = self.original.replace(
            "    if: always()\n    steps:\n      - name: 汇总",
            "    steps:\n      - name: 汇总",
            1,
        )
        self.assertNotEqual(broken, self.original, "构造失败：没找到 gate 的 if")
        self.assertTrue(any("W05" in e for e in self.mod.check_text(broken)))

    def test_tools_index_missing_entry_detected(self) -> None:
        """清单表漏登记门禁脚本必须报错（v1.3 之后六个脚本都没登记过）。"""

        readme = self.mod.TOOLS_README
        original = readme.read_text(encoding="utf-8")
        broken = original.replace("| `golive_check.py` |", "| `golive_check_x.py` |", 1)
        self.assertNotEqual(broken, original, "构造失败：没找到清单行")
        readme.write_text(broken, encoding="utf-8")
        try:
            errors = self.mod.check()
        finally:
            readme.write_text(original, encoding="utf-8")
        self.assertTrue(any("W06" in e for e in errors))
        self.assertEqual(self.mod.check(), [], "还原后必须重新全绿")

    def test_missing_gate_script_detected(self) -> None:
        broken = self.original.replace(
            "python tools/unified-platform/golive_check.py",
            "python tools/unified-platform/no_such_gate.py",
            1,
        )
        self.assertTrue(any("W04" in e for e in self.mod.check_text(broken)))



if __name__ == "__main__":
    unittest.main(verbosity=2)
