import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

MODULE_PATH = Path(__file__).parents[1] / "runner" / "behavior_compare.py"
SPEC = importlib.util.spec_from_file_location("behavior_compare", MODULE_PATH)
module = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(module)


def scenario(**overrides):
    value = {
        "behavior_id": "TEST-001", "domain": "test", "title": "test",
        "description": "test", "method": "GET", "path": "/health", "risk": "low",
        "source": "PRODUCT_SPEC", "assertions": {"status": 200, "body_mode": "json"},
        "comparison": {"mode": "semantic", "ignore_json_paths": []}, "enabled": True,
    }
    value.update(overrides)
    return value


def probe(body, status=200, stable=True):
    return {"variant": "test", "endpoints": [{
        "endpoint": "/health", "status": status, "bytes": len(body.encode()),
        "body": body, "stable": stable,
    }]}


class CatalogTests(unittest.TestCase):
    def test_duplicate_ids_rejected(self):
        catalog = {"schema_version": "1.0.0", "catalog_id": "x",
                   "scenarios": [scenario(), scenario()]}
        self.assertTrue(any("duplicate" in e for e in module.validate_catalog(catalog)))

    def test_unresolved_scenario_cannot_be_enabled(self):
        catalog = {"schema_version": "1.0.0", "catalog_id": "x",
                   "scenarios": [scenario(source="UNRESOLVED")]}
        self.assertTrue(any("UNRESOLVED" in e for e in module.validate_catalog(catalog)))


class ComparisonTests(unittest.TestCase):
    def catalog(self, **overrides):
        return {"scenarios": [scenario(**overrides)]}

    def test_exact_match(self):
        report = module.compare(self.catalog(), probe('{"ok":true}'), probe('{"ok":true}'))
        self.assertEqual(report["results"][0]["verdict"], "PASS_EXACT")

    def test_exact_mode_rejects_different_bytes(self):
        s = scenario(comparison={"mode": "exact", "ignore_json_paths": []})
        report = module.compare({"scenarios": [s]}, probe('{"ok": true}'),
                                probe('{"ok":true}'))
        self.assertEqual(report["results"][0]["verdict"], "DIFF_BODY")

    def test_semantic_match_requires_explicit_path_rule(self):
        s = scenario(comparison={"mode": "semantic", "ignore_json_paths": ["$.requestId"]})
        report = module.compare({"scenarios": [s]}, probe('{"ok":true,"requestId":"a"}'),
                                probe('{"ok":true,"requestId":"b"}'))
        self.assertEqual(report["results"][0]["verdict"], "PASS_SEMANTIC")

    def test_no_global_volatile_field_ignoring(self):
        report = module.compare(self.catalog(), probe('{"timestamp":1}'), probe('{"timestamp":2}'))
        self.assertEqual(report["results"][0]["verdict"], "DIFF_BODY")

    def test_status_mismatch(self):
        report = module.compare(self.catalog(), probe('{"ok":true}', 200), probe('{"ok":true}', 500))
        self.assertEqual(report["results"][0]["verdict"], "DIFF_STATUS")

    def test_unstable_is_not_pass(self):
        report = module.compare(self.catalog(), probe('{"ok":true}', stable=False), probe('{"ok":true}'))
        self.assertEqual(report["results"][0]["verdict"], "NONDET")

    def test_missing_route(self):
        report = module.compare(self.catalog(), probe('{"ok":true}'), {"endpoints": []})
        self.assertEqual(report["results"][0]["verdict"], "MISSING_ROUTE")

    def test_unresolved_is_not_pass(self):
        report = module.compare(self.catalog(source="UNRESOLVED"), probe('{}'), probe('{}'))
        self.assertEqual(report["results"][0]["verdict"], "UNRESOLVED")


if __name__ == "__main__":
    unittest.main()
