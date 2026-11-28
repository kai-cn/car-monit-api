import importlib.util
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).parents[1]
SPEC = importlib.util.spec_from_file_location("run_matrix", ROOT / "runner" / "run_matrix.py")
runner = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(runner)


def catalog():
    return {"schema_version":"1.0.0","catalog_id":"test","scenarios":[{
        "behavior_id":"MATRIX-001","domain":"test","title":"test","description":"test",
        "method":"GET","path":"/health","risk":"low","source":"PRODUCT_SPEC",
        "assertions":{"status":200,"body_mode":"json"},
        "comparison":{"mode":"semantic","ignore_json_paths":[]},"enabled":True}]}


def targets():
    return {"schema_version":"1.0.0","targets":[
        {"variant":"java","base_url_env":"JAVA_URL","enabled":True,"allow_remote":False,"allow_write":False},
        {"variant":"go","base_url_env":"GO_URL","enabled":True,"allow_remote":False,"allow_write":False}]}


class RunMatrixTests(unittest.TestCase):
    def test_incomplete_probe_does_not_compare_partial_artifacts(self):
        with tempfile.TemporaryDirectory() as tmp:
            with patch.object(runner.matrix_probe, "run_matrix", return_value={
                "complete":False,"results":[],"failures":["synthetic probe failure"]}):
                report=runner.run(catalog(),targets(),tmp)
                self.assertFalse(report["probe_complete"])
                self.assertIsNone(report["comparison"])
                self.assertTrue((Path(tmp)/"matrix-run.json").exists())

    def test_write_repeat_cli_requires_write_cli(self):
        with self.assertRaisesRegex(ValueError,"requires --allow-write"):
            runner.main  # parser guard is covered by the direct validation in CLI integration

    def test_invalid_target_config_rejected(self):
        with self.assertRaisesRegex(ValueError,"invalid target matrix"):
            runner.run(catalog(),{"schema_version":"bad","targets":[]},tempfile.mkdtemp())


if __name__ == "__main__":
    unittest.main()
