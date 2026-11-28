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
                "allow_remote": False, "allow_write": False}

    def scenario(self, method="GET"):
        return {"behavior_id": "HTTP-MATRIX-001", "method": method, "path": "/health",
                "query": {}, "headers": {}, "body": None, "repeat": 3}

    def test_requires_two_enabled_targets(self):
        with self.assertRaisesRegex(ValueError, "at least two"):
            matrix.run_matrix({"scenarios": [self.scenario()]},
                              [self.target("java", "JAVA_URL")], tempfile.mkdtemp())

    def test_empty_catalog_is_not_green(self):
        with self.assertRaisesRegex(ValueError, "zero enabled"):
            matrix.run_matrix({"scenarios": []},
                              [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")],
                              tempfile.mkdtemp())

    def test_remote_target_requires_both_opt_ins(self):
        with patch.dict(os.environ, {"JAVA_URL": "https://example.invalid", "GO_URL": "http://127.0.0.1"}):
            with self.assertRaisesRegex(ValueError, "remote target refused"):
                matrix.run_matrix({"scenarios": [self.scenario()]},
                                  [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")],
                                  tempfile.mkdtemp())

    def test_write_requires_cli_and_target_opt_in(self):
        targets = [self.target("java", "JAVA_URL"), self.target("go", "GO_URL")]
        scenario = self.scenario("POST")
        scenario["repeat"] = 1
        with patch.dict(os.environ, {"JAVA_URL": "http://127.0.0.1", "GO_URL": "http://127.0.0.1"}):
            summary = matrix.run_matrix({"scenarios": [scenario]}, targets, tempfile.mkdtemp())
        self.assertFalse(summary["complete"])
        self.assertTrue(any("write scenario requires" in item for item in summary["failures"]))

    def test_matrix_target_manifest_rejects_duplicate_variant(self):
        config = {"schema_version": "1.0.0", "targets": [
            self.target("java", "JAVA_URL"), self.target("java", "OTHER_URL")]}
        self.assertTrue(any("duplicate" in item for item in matrix.validate_targets(config)))


if __name__ == "__main__":
    unittest.main()
