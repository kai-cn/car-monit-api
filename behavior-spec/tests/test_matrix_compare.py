import importlib.util
import json
import tempfile
import unittest
from pathlib import Path
import hashlib

ROOT = Path(__file__).parents[1]
SPEC = importlib.util.spec_from_file_location("matrix_compare", ROOT / "runner" / "matrix_compare.py")
matrix = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(matrix)


def scenario():
    return {"behavior_id":"MATRIX-001","domain":"test","title":"test","description":"test",
            "method":"GET","path":"/health","risk":"low","source":"FIXED_EXPECTATION",
            "oracle_record":{"behavior_id":"MATRIX-001","source":"FIXED_EXPECTATION",
                             "evidence":["behavior-spec/tests/test_matrix_compare.py"],
                             "fixture_id":"synthetic-health-v1","reviewer":"behavior-spec-test-suite",
                             "decision_id":"DEC-TEST-001","approved":True,
                             "approved_at":"2026-01-01T00:00:00Z"},
            "fixture_ref":"behavior-spec/fixtures/synthetic-health-v1.json",
            "assertions":{"status":200,"body_mode":"json"},
            "comparison":{"mode":"semantic","ignore_json_paths":[]},"enabled":True,"capture_body_preview":True}


def artifact(variant, body):
    digest = hashlib.sha256(body.encode()).hexdigest()
    return {"variant":variant,"mode":"full","error":None,"endpoints":[{
        "behavior_id":"MATRIX-001","method":"GET","endpoint":"/health","status":200,
        "bytes":len(body.encode()),"body":body,"sha256_full":digest,
        "body_truncated":False,"error":None,"stable":True,
        "stability_samples":[{"status":200,"sha256_full":digest,"error":None} for _ in range(3)],
        "side_effects":[]}]}


def catalog():
    return {"schema_version":"1.0.0","catalog_id":"matrix-test","scenarios":[scenario()]}


class MatrixCompareTests(unittest.TestCase):
    def test_all_directed_pairs_are_compared(self):
        with tempfile.TemporaryDirectory() as tmp:
            paths=[]
            for variant, body in [("java",'{"ok":true}'),("go",'{"ok":true}'),("rust",'{"ok":false}')]:
                path=Path(tmp)/f"{variant}.json"
                path.write_text(json.dumps(artifact(variant,body)),encoding="utf-8")
                paths.append((variant,str(path)))
            report=matrix.run_matrix(catalog(),paths)
        self.assertEqual(report["variant_count"],3)
        self.assertEqual(report["pair_count"],6)
        self.assertGreater(report["blocking_count"],0)

    def test_empty_catalog_is_not_a_green_matrix(self):
        with self.assertRaisesRegex(ValueError, "zero enabled"):
            matrix.run_matrix({"schema_version":"1.0.0","catalog_id":"empty","scenarios":[]}, [("java","a"),("go","b")])

    def test_duplicate_variants_rejected(self):
        with self.assertRaisesRegex(ValueError,"unique"):
            matrix.run_matrix(catalog(),[("java","a"),("java","b")])

    def test_artifact_variant_must_match_label(self):
        with tempfile.TemporaryDirectory() as tmp:
            path=Path(tmp)/"artifact.json"
            path.write_text(json.dumps(artifact("go",'{"ok":true}')),encoding="utf-8")
            with self.assertRaisesRegex(ValueError,"does not match"):
                matrix.run_matrix(catalog(),[("java",str(path)),("go",str(path))])


if __name__ == "__main__":
    unittest.main()
