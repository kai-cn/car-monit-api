import importlib.util
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).parents[1]
SPEC = importlib.util.spec_from_file_location("matrix_probe", ROOT / "runner" / "matrix_probe.py")
matrix = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(matrix)


class MatrixProbeTests(unittest.TestCase):
    def target(self, variant, env):
        return {"variant": variant, "base_url_env": env, "enabled": True,
                "allow_remote": False, "allow_write": False, "allow_write_repeat": False,
                "allow_response_preview": False}

    def catalog(self, scenarios):
        return {"schema_version": "1.0.0", "catalog_id": "matrix-test", "scenarios": scenarios}

    def scenario(self, method="GET"):
        return {"behavior_id": "HTTP-MATRIX-001", "domain": "diagnostics",
                "title": "health endpoint", "description": "synthetic test scenario",
                "method": method, "path": "/health", "risk": "low", "source": "FIXED_EXPECTATION",
                "oracle_record": {"behavior_id":"HTTP-MATRIX-001","source":"FIXED_EXPECTATION",
                                  "evidence":["behavior-spec/tests/test_matrix_probe.py"],
                                  "fixture_id":"synthetic-health-v1","reviewer":"behavior-spec-test-suite",
                                  "decision_id":"DEC-TEST-001","approved":True,
                                  "approved_at":"2026-01-01T00:00:00Z"},
                "fixture_ref":"behavior-spec/fixtures/synthetic-health-v1.json",
                "capture_body_preview": False,
                "assertions": {"status": 200, "body_mode": "json"},
                "comparison": {"mode": "exact", "ignore_json_paths": []},
                "query": {}, "headers": {}, "body": None, "repeat": 3 if method in {"GET","HEAD","OPTIONS"} else 1, "enabled": True}

    def test_requires_two_enabled_targets(self):
        with self.assertRaisesRegex(ValueError, "at least two"):
            matrix.run_matrix(self.catalog([self.scenario()]),
                              [self.target("java", "JAVA_URL")], tempfile.mkdtemp())

    def test_empty_catalog_is_not_green(self):
        with self.assertRaisesRegex(ValueError, "zero enabled"):
            matrix.run_matrix(self.catalog([]),
                              [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")],
                              tempfile.mkdtemp())

    def test_remote_target_requires_both_opt_ins(self):
        with patch.dict(os.environ, {"JAVA_URL": "https://example.invalid", "GO_URL": "http://127.0.0.1"}):
            with patch.object(matrix.scenario_probe, "run_scenario", return_value={"endpoints": []}):
                summary = matrix.run_matrix(self.catalog([self.scenario()]),
                                            [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")],
                                            tempfile.mkdtemp())
                matrix.scenario_probe.run_scenario.assert_not_called() if hasattr(matrix.scenario_probe.run_scenario, "assert_not_called") else None
        self.assertFalse(summary["complete"])
        self.assertTrue(any("remote target refused" in item for item in summary["failures"]))

    def test_missing_later_target_url_prevents_all_requests(self):
        targets = [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")]
        with patch.dict(os.environ, {"JAVA_URL": "http://127.0.0.1"}, clear=True):
            with patch.object(matrix.scenario_probe, "run_scenario") as send:
                summary = matrix.run_matrix(self.catalog([self.scenario()]), targets, tempfile.mkdtemp())
        self.assertFalse(summary["complete"])
        self.assertTrue(any("GO_URL is not set" in item for item in summary["failures"]))
        send.assert_not_called()

    def test_write_requires_cli_and_target_opt_in(self):
        targets = [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")]
        scenario = self.scenario("POST")
        scenario["repeat"] = 1
        with patch.dict(os.environ, {"JAVA_URL": "http://127.0.0.1", "GO_URL": "http://127.0.0.1"}):
            with patch.object(matrix.scenario_probe, "run_scenario") as send:
                summary = matrix.run_matrix(self.catalog([scenario]), targets, tempfile.mkdtemp())
        self.assertFalse(summary["complete"])
        send.assert_not_called()
        self.assertTrue(any("write scenario requires" in item for item in summary["failures"]))

    def test_repeated_write_requires_three_way_opt_in(self):
        targets = [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")]
        for target in targets:
            target["allow_write"] = True
            target["allow_write_repeat"] = False
        scenario = self.scenario("POST")
        scenario.update(repeat=2, repeat_safe=True)
        with patch.dict(os.environ, {"JAVA_URL": "http://127.0.0.1", "GO_URL": "http://127.0.0.1"}):
            summary = matrix.run_matrix(self.catalog([scenario]), targets, tempfile.mkdtemp(),
                                        allow_write=True, allow_write_repeat=False)
        self.assertFalse(summary["complete"])
        self.assertTrue(any("repeated write requires" in item for item in summary["failures"]))

    def test_repeated_write_requires_explicit_second_opt_in(self):
        targets = [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")]
        for target in targets:
            target["allow_write"] = True
        scenario = self.scenario("POST")
        scenario.update(repeat=3, repeat_safe=True)
        with patch.dict(os.environ, {"JAVA_URL":"http://127.0.0.1","GO_URL":"http://127.0.0.1"}):
            summary = matrix.run_matrix(self.catalog([scenario]), targets, tempfile.mkdtemp(),
                                        allow_write=True, allow_write_repeat=False)
        self.assertFalse(summary["complete"])
        self.assertTrue(any("allow-write-repeat" in item for item in summary["failures"]))

    def test_repository_target_matrix_template_has_seven_disabled_variants(self):
        template = json.loads((ROOT / "adapters/target-matrix.example.json").read_text(encoding="utf-8"))
        self.assertEqual(matrix.validate_targets(template), [])
        self.assertEqual(len(template["targets"]), 7)
        self.assertTrue(all(not target["enabled"] for target in template["targets"]))

    def test_target_matrix_rejects_unknown_fields_and_non_boolean_flags(self):
        target = self.target("java", "JAVA_URL")
        target["allow_remote"] = 1
        target["token"] = "must-not-be-stored"
        errors = matrix.validate_targets({"schema_version":"1.0.0","targets":[target]})
        self.assertTrue(any("unsupported field: token" in item for item in errors))
        self.assertTrue(any("allow_remote must be boolean" in item for item in errors))

    def test_response_preview_requires_target_and_cli_opt_in(self):
        targets = [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")]
        scenario = self.scenario()
        scenario["capture_body_preview"] = True
        with patch.dict(os.environ, {"JAVA_URL": "http://127.0.0.1", "GO_URL": "http://127.0.0.1"}):
            summary = matrix.run_matrix(self.catalog([scenario]), targets, tempfile.mkdtemp(),
                                        allow_response_preview=True)
        self.assertFalse(summary["complete"])
        self.assertTrue(any("target allow_response_preview=true" in item for item in summary["failures"]))

    def test_matrix_target_manifest_rejects_duplicate_variant(self):
        config = {"schema_version": "1.0.0", "targets": [
            self.target("java", "JAVA_URL"), self.target("java", "OTHER_URL")]}
        self.assertTrue(any("duplicate" in item for item in matrix.validate_targets(config)))


if __name__ == "__main__":
    unittest.main()
