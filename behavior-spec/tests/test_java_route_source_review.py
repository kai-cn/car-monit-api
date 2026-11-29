import importlib.util
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
RUNNER = ROOT / "runner"
sys.path.insert(0, str(RUNNER))


def load_module(name, filename):
    spec = importlib.util.spec_from_file_location(name, RUNNER / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


queue_builder = load_module("build_java_route_source_review_queue", "build_java_route_source_review_queue.py")
ledger_validator = load_module("validate_java_route_source_ledger", "validate_java_route_source_ledger.py")


class JavaRouteSourceReviewTests(unittest.TestCase):
    def fixture(self):
        template_source = {
            "method": "GET",
            "path": "/api/items/{id}",
            "source_file": "ruoyi-admin/src/main/java/com/example/ItemController.java",
            "package": "com.example",
            "controller": "ItemController",
            "method_name": "get",
            "source_line": 42,
            "mapping_annotation": "GetMapping",
        }
        exact_source = {
            "method": "GET",
            "path": "/api/items/list",
            "source_file": "ruoyi-admin/src/main/java/com/example/ItemController.java",
            "package": "com.example",
            "controller": "ItemController",
            "method_name": "list",
            "source_line": 30,
            "mapping_annotation": "GetMapping",
        }
        inventory = {
            "schema_version": "1.0.0",
            "source_repository": "kai-cn/car-monit-backend",
            "source_revision": "a" * 40,
            "summary": {
                "contract_routes": 2, "java_routes_discovered": 2,
                "exact_source_matches": 1, "template_shape_matches": 1,
                "ambiguous_matches": 0, "java_source_not_found": 0
            },
            "routes": [
                {"method":"GET","path":"/api/items/list","contract_kind":"table",
                 "source_match_status":"EXACT_SOURCE_MATCH","java_sources":[exact_source]},
                {"method":"GET","path":"/api/items/{itemId}","contract_kind":"entity",
                 "source_match_status":"TEMPLATE_MATCH_PARAMETER_NAMES_DIFFER",
                 "java_sources":[template_source]}
            ],
            "java_routes": [exact_source, template_source]
        }
        catalog = {
            "schema_version": "1.1.0",
            "catalog_id": "car-monit-api.behavior",
            "scenarios": [
                {"behavior_id":"ROUTE-001","method":"GET","path":"/api/items/list","enabled":False},
                {"behavior_id":"ROUTE-002","method":"GET","path":"/api/items/{itemId}","enabled":False}
            ]
        }
        queue, ledger = queue_builder.build_review_queue(inventory, catalog)
        return inventory, catalog, queue, ledger

    def approved_decision(self, entry, inventory, decision="MAPPED_TO_JAVA_SOURCE"):
        entry["decision"] = decision
        entry["matched_source_id"] = (
            ledger_validator.source_id(inventory["java_routes"][1])
            if decision == "MAPPED_TO_JAVA_SOURCE" else None
        )
        entry["rationale"] = (
            "Reviewed the gateway path variable rewrite and traced the final request to the pinned Java controller method."
        )
        entry["evidence"] = [{
            "type": "GATEWAY_REWRITE" if decision == "MAPPED_TO_JAVA_SOURCE" else "IMPLEMENTATION_SCOPE",
            "reference": "https://github.com/kai-cn/car-monit-backend/blob/" + "a" * 40 + "/docs/route-mapping.md",
            "sha256": "b" * 64,
            "note": "Reviewed source mapping evidence and captured the pinned configuration digest."
        }]
        entry["reviewer"] = "reviewer-1"
        entry["decision_id"] = "DEC-SOURCE-001"
        entry["reviewed_at"] = "2026-11-29T04:00:00+00:00"
        return entry

    def test_builds_only_non_exact_routes_and_pending_ledger_template(self):
        inventory, catalog, queue, ledger = self.fixture()
        self.assertEqual(queue["summary"]["contract_routes"], 2)
        self.assertEqual(queue["summary"]["exact_source_matches"], 1)
        self.assertEqual(queue["summary"]["review_required"], 1)
        self.assertEqual(queue["review_items"][0]["behavior_id"], "ROUTE-002")
        self.assertEqual(queue["review_items"][0]["source_match_status"],
                         "TEMPLATE_MATCH_PARAMETER_NAMES_DIFFER")
        self.assertEqual(ledger["reviews"][0]["decision"], "PENDING")
        self.assertIsNone(ledger["reviews"][0]["matched_source_id"])

    def test_empty_ledger_keeps_all_items_pending(self):
        inventory, catalog, queue, ledger = self.fixture()
        ledger["reviews"] = []
        report, errors = ledger_validator.validate_ledger(queue, inventory, catalog, ledger)
        self.assertEqual(errors, [])
        self.assertEqual(report["status"], "IN_PROGRESS")
        self.assertEqual(report["summary"]["reviews_pending"], 1)
        self.assertEqual(report["summary"]["source_mapping_gaps_remaining"], 1)

    def test_matched_source_requires_existing_pinned_java_route_and_evidence(self):
        inventory, catalog, queue, ledger = self.fixture()
        entry = self.approved_decision(ledger["reviews"][0], inventory)
        report, errors = ledger_validator.validate_ledger(queue, inventory, catalog, ledger)
        self.assertEqual(errors, [])
        self.assertEqual(report["status"], "REVIEWED")
        self.assertEqual(report["summary"]["mapped_to_java_source"], 1)
        self.assertEqual(report["summary"]["source_mapping_gaps_remaining"], 0)

    def test_confirmed_absence_remains_a_migration_blocker(self):
        inventory, catalog, queue, ledger = self.fixture()
        self.approved_decision(ledger["reviews"][0], inventory, "CONFIRMED_NOT_IMPLEMENTED")
        report, errors = ledger_validator.validate_ledger(queue, inventory, catalog, ledger)
        self.assertEqual(errors, [])
        self.assertEqual(report["status"], "REVIEWED_WITH_IMPLEMENTATION_GAPS")
        self.assertEqual(report["summary"]["confirmed_not_implemented"], 1)
        self.assertEqual(report["summary"]["source_mapping_gaps_remaining"], 1)

    def test_rejects_stale_inventory_and_unknown_source_references(self):
        inventory, catalog, queue, ledger = self.fixture()
        inventory["source_revision"] = "c" * 40
        report, errors = ledger_validator.validate_ledger(queue, inventory, catalog, ledger)
        self.assertEqual(report["status"], "INVALID")
        self.assertTrue(any("source revision" in item or "content does not match" in item for item in errors))

        inventory, catalog, queue, ledger = self.fixture()
        entry = self.approved_decision(ledger["reviews"][0], inventory)
        entry["matched_source_id"] = "f" * 64
        report, errors = ledger_validator.validate_ledger(queue, inventory, catalog, ledger)
        self.assertEqual(report["status"], "INVALID")
        self.assertTrue(any("matched_source_id" in item for item in errors))

    def test_rejects_decisions_without_reviewer_evidence_and_timezone(self):
        inventory, catalog, queue, ledger = self.fixture()
        entry = ledger["reviews"][0]
        entry["decision"] = "CONFIRMED_NOT_IMPLEMENTED"
        entry["matched_source_id"] = None
        entry["rationale"] = "No Java route found."
        entry["evidence"] = []
        entry["reviewer"] = "not a login"
        entry["decision_id"] = "DEC-1"
        entry["reviewed_at"] = "2026-11-29T04:00:00"
        report, errors = ledger_validator.validate_ledger(queue, inventory, catalog, ledger)
        self.assertEqual(report["status"], "INVALID")
        self.assertTrue(any("evidence must contain" in item for item in errors))
        self.assertTrue(any("GitHub login" in item for item in errors))
        self.assertTrue(any("timezone" in item for item in errors))

    def test_malformed_types_are_rejected_without_crashing(self):
        inventory, catalog, queue, ledger = self.fixture()
        ledger["reviews"][0]["decision"] = ["MAPPED_TO_JAVA_SOURCE"]
        report, errors = ledger_validator.validate_ledger(queue, inventory, catalog, ledger)
        self.assertEqual(report["status"], "INVALID")
        self.assertTrue(any("decision is invalid" in item for item in errors))

        inventory, catalog, queue, ledger = self.fixture()
        entry = self.approved_decision(ledger["reviews"][0], inventory)
        entry["evidence"][0]["type"] = ["GATEWAY_REWRITE"]
        report, errors = ledger_validator.validate_ledger(queue, inventory, catalog, ledger)
        self.assertEqual(report["status"], "INVALID")
        self.assertTrue(any("evidence[0].type is invalid" in item for item in errors))

    def test_review_queue_rejects_tampered_inventory_summary_and_candidates(self):
        inventory, catalog, queue, ledger = self.fixture()
        inventory["summary"]["java_routes_discovered"] = 999
        with self.assertRaisesRegex(ValueError, "summary.java_routes_discovered"):
            queue_builder.build_review_queue(inventory, catalog)

        inventory, catalog, queue, ledger = self.fixture()
        inventory["routes"][1]["java_sources"] = [{"method":"GET","path":"/evil"}]
        with self.assertRaisesRegex(ValueError, "candidate source is not present"):
            queue_builder.build_review_queue(inventory, catalog)

    def test_duplicate_review_entries_are_rejected(self):
        inventory, catalog, queue, ledger = self.fixture()
        ledger["reviews"].append(dict(ledger["reviews"][0]))
        report, errors = ledger_validator.validate_ledger(queue, inventory, catalog, ledger)
        self.assertEqual(report["status"], "INVALID")
        self.assertTrue(any("duplicate review" in item or "unknown or duplicate" in item for item in errors))


if __name__ == "__main__":
    unittest.main()
