import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
SPEC = importlib.util.spec_from_file_location("promote_historical_cases", ROOT / "runner" / "promote_historical_cases.py")
promotion = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(promotion)


class HistoricalPromotionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        fixture_dir = self.root / "behavior-spec" / "fixtures"
        fixture_dir.mkdir(parents=True)
        (self.root / "behavior-spec" / "decisions").mkdir(parents=True)
        (self.root / "behavior-spec" / "decisions" / "DEC-HIST-001.md").write_text(
            "# Decision DEC-HIST-001\\n\\nSynthetic unit-test approval record.\\n", encoding="utf-8"
        )
        (self.root / "behavior-spec" / "runner").mkdir(parents=True)
        self.original_compare_path = promotion.behavior_compare.__file__
        promotion.behavior_compare.__file__ = str(
            self.root / "behavior-spec" / "runner" / "behavior_compare.py"
        )
        manifest = {
            "schema_version": "1.0.0", "fixture_id": "synthetic-history-v1",
            "environment": "unit-test", "systems": ["http"],
            "namespace": "synthetic-history", "setup": None, "teardown": None,
            "replay_safe": True, "concurrency_safe": True,
            "contains_production_data": False, "owner": "tests"
        }
        (fixture_dir / "synthetic-history-v1.json").write_text(json.dumps(manifest), encoding="utf-8")
        self.draft = {
            "behavior_id": "HIST-001", "route_review": "FIXTURE_REQUIRED",
            "request_template": {
                "method": "GET", "path": "/base/vehicle/list",
                "path_params": {}, "query": {
                    "pageNum": {"$env": "BEHAVIOR_SPEC_FIXTURE_HIST_001_QUERY_PAGENUM"},
                    "pageSize": {"$env": "BEHAVIOR_SPEC_FIXTURE_HIST_001_QUERY_PAGESIZE"}
                },
                "body_present_in_history": False
            }
        }
        self.drafts = {
            "status": "DRAFT_NOT_EXECUTABLE", "scenarios": [self.draft],
            "summary": {"by_route_review": {"FIXTURE_REQUIRED": 1}}
        }
        self.base = {"schema_version": "1.0.0", "catalog_id": "approved", "scenarios": []}

    def tearDown(self):
        promotion.behavior_compare.__file__ = self.original_compare_path
        self.temp.cleanup()

    def scenario(self):
        return {
            "behavior_id": "HIST-001", "domain": "vehicle",
            "title": "Synthetic vehicle list paging",
            "description": "Verify the approved synthetic vehicle list paging behavior.",
            "method": "GET", "path": "/base/vehicle/list", "risk": "low",
            "source": "PRODUCT_SPEC",
            "assertions": {"status": 200, "body_mode": "observe"},
            "comparison": {"mode": "status_only", "ignore_json_paths": []},
            "enabled": True,
            "query": {"pageNum": 1, "pageSize": 20},
            "fixture_ref": "behavior-spec/fixtures/synthetic-history-v1.json",
            "oracle_record": {
                "behavior_id": "HIST-001", "source": "PRODUCT_SPEC",
                "evidence": ["docs/product-api-spec.md#vehicle-list"],
                "fixture_id": "synthetic-history-v1", "reviewer": "maintainer",
                "decision_id": "DEC-HIST-001", "approved": True,
                "approved_at": "2026-11-29T00:00:00Z"
            }
        }

    def test_empty_ledger_keeps_all_drafts_unpromoted(self):
        catalog, report = promotion.build_catalog(
            self.drafts, {"reviews": []}, self.base, self.root
        )
        self.assertEqual(catalog["scenarios"], [])
        self.assertEqual(report["promoted_total"], 0)
        self.assertEqual(report["pending_total"], 1)

    def test_complete_approved_synthetic_case_is_promoted(self):
        ledger = {"reviews": [{
            "behavior_id": "HIST-001", "decision": "APPROVED",
            "scenario": self.scenario()
        }]}
        catalog, report = promotion.build_catalog(self.drafts, ledger, self.base, self.root)
        self.assertEqual(len(catalog["scenarios"]), 1)
        self.assertTrue(catalog["scenarios"][0]["enabled"])
        self.assertEqual(report["promoted_behavior_ids"], ["HIST-001"])

    def test_route_or_method_cannot_be_changed_during_promotion(self):
        scenario = self.scenario()
        scenario["path"] = "/admin/all"
        with self.assertRaisesRegex(ValueError, "method/path must match"):
            promotion.build_catalog(
                self.drafts,
                {"reviews": [{"behavior_id": "HIST-001", "decision": "APPROVED", "scenario": scenario}]},
                self.base, self.root
            )

    def test_fixture_and_oracle_ids_must_match(self):
        scenario = self.scenario()
        scenario["oracle_record"]["fixture_id"] = "another-fixture"
        with self.assertRaisesRegex(ValueError, "Oracle fixture_id does not match"):
            promotion.build_catalog(
                self.drafts,
                {"reviews": [{"behavior_id": "HIST-001", "decision": "APPROVED", "scenario": scenario}]},
                self.base, self.root
            )

    def test_unmapped_or_method_mismatch_drafts_are_not_promotable(self):
        draft = dict(self.draft, route_review="METHOD_MISMATCH")
        drafts = dict(self.drafts, scenarios=[draft])
        with self.assertRaisesRegex(ValueError, "only FIXTURE_REQUIRED"):
            promotion.build_catalog(
                drafts,
                {"reviews": [{"behavior_id": "HIST-001", "decision": "APPROVED", "scenario": self.scenario()}]},
                self.base, self.root
            )

    def test_duplicate_review_entries_are_rejected(self):
        entry = {"behavior_id": "HIST-001", "decision": "PENDING"}
        with self.assertRaisesRegex(ValueError, "duplicate review"):
            promotion.build_catalog(self.drafts, {"reviews": [entry, entry]}, self.base, self.root)


if __name__ == "__main__":
    unittest.main()
