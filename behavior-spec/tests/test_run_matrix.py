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
        "method":"GET","path":"/health","risk":"low","source":"FIXED_EXPECTATION",
        "oracle_record":{"behavior_id":"MATRIX-001","source":"FIXED_EXPECTATION",
                         "evidence":["behavior-spec/tests/test_run_matrix.py"],
                         "fixture_id":"synthetic-health-v1","reviewer":"behavior-spec-test-suite",
                         "decision_id":"DEC-TEST-001","approved":True,
                         "approved_at":"2026-01-01T00:00:00Z"},
        "fixture_ref":"behavior-spec/fixtures/synthetic-health-v1.json",
        "assertions":{"status":200,"body_mode":"json"},
        "comparison":{"mode":"semantic","ignore_json_paths":[]},"enabled":True,
        "capture_body_preview":True}]}


def targets():
    return {"schema_version":"1.0.0","targets":[
        {"variant":"java","base_url_env":"JAVA_URL","enabled":True,"allow_remote":False,"allow_write":False,"allow_write_repeat":False,"allow_response_preview":True},
        {"variant":"go","base_url_env":"GO_URL","enabled":True,"allow_remote":False,"allow_write":False,"allow_write_repeat":False,"allow_response_preview":True}]}


class RunMatrixTests(unittest.TestCase):
    def test_incomplete_probe_does_not_compare_partial_artifacts(self):
        with tempfile.TemporaryDirectory() as tmp:
            with patch.object(runner.matrix_probe, "run_matrix", return_value={
                "complete":False,"results":[],"failures":["synthetic probe failure"]}):
                report=runner.run(catalog(),targets(),tmp)
                self.assertFalse(report["probe_complete"])
                self.assertIsNone(report["comparison"])
                self.assertTrue((Path(tmp)/"matrix-run.json").exists())

    def test_complete_probe_runs_pairwise_comparison_and_writes_reports(self):
        with tempfile.TemporaryDirectory() as tmp:
            summary = {"complete":True,"results":[
                {"variant":"java","artifact":str(Path(tmp)/"java.json")},
                {"variant":"go","artifact":str(Path(tmp)/"go.json")}
            ]}
            comparison = {"variant_count":2,"pair_count":2,"blocking_count":0,"pairs":[
                {"baseline":"go","candidate":"java","scenario_count":1,"blocking_count":0},
                {"baseline":"java","candidate":"go","scenario_count":1,"blocking_count":0}
            ]}
            with patch.object(runner.matrix_probe, "run_matrix", return_value=summary), \
                 patch.object(runner.matrix_compare, "run_matrix", return_value=comparison):
                report = runner.run(catalog(), targets(), tmp)
            self.assertTrue(report["probe_complete"])
            self.assertEqual(report["comparison"], comparison)
            self.assertTrue((Path(tmp)/"matrix-run.json").exists())
            self.assertTrue((Path(tmp)/"matrix-report.json").exists())
            self.assertTrue((Path(tmp)/"matrix-report.md").exists())

    def test_invalid_target_config_rejected(self):
        with self.assertRaisesRegex(ValueError,"invalid target matrix"):
            runner.run(catalog(),{"schema_version":"bad","targets":[]},tempfile.mkdtemp())


if __name__ == "__main__":
    unittest.main()
