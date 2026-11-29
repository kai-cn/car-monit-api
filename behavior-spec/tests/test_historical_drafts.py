import importlib.util
import json
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
SPEC = importlib.util.spec_from_file_location(
    "materialize_historical_drafts",
    ROOT / "runner" / "materialize_historical_drafts.py",
)
drafts = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(drafts)


class HistoricalDraftTests(unittest.TestCase):
    def seed(self, **updates):
        value = {
            "seed_id": "HIST-001",
            "historical_case_id": "vehicle-list-page-1",
            "group": "vehicle",
            "title": "Vehicle list first page",
            "method": "GET",
            "path": "/base/vehicle/list",
            "route_contract_match": True,
            "method_matches_contract": True,
            "query_parameter_names": ["pageNum", "pageSize"],
            "body_present": False,
            "body_type": "none",
            "risk": "medium",
        }
        value.update(updates)
        return value

    def test_creates_disabled_request_draft_without_values(self):
        result = drafts.build_drafts({"cases": [self.seed()]})
        item = result["scenarios"][0]
        self.assertEqual(result["status"], "DRAFT_NOT_EXECUTABLE")
        self.assertFalse(item["enabled"])
        self.assertFalse(item["execution_ready"])
        self.assertEqual(item["request_template"]["query"]["pageNum"],
                         {"$env": "BEHAVIOR_SPEC_FIXTURE_HIST_001_QUERY_PAGENUM"})
        self.assertIn("query_value_types", item["unresolved_fixture_fields"])
        self.assertEqual(item["source"], "UNRESOLVED")

    def test_path_placeholders_become_synthetic_environment_references(self):
        result = drafts.build_drafts({"cases": [self.seed(path="/base/vehicle/{vehicleId}/detail",
                                                          query_parameter_names=[])]})
        item = result["scenarios"][0]
        self.assertEqual(item["request_template"]["path_params"]["vehicleId"],
                         {"$env": "BEHAVIOR_SPEC_FIXTURE_HIST_001_PATH_VEHICLEID"})
        self.assertIn("path_params", item["unresolved_fixture_fields"])

    def test_method_mismatch_is_quarantined(self):
        result = drafts.build_drafts({"cases": [self.seed(method_matches_contract=False)]})
        item = result["scenarios"][0]
        self.assertEqual(item["route_review"], "METHOD_MISMATCH")
        self.assertEqual(item["request_template"]["query"]["pageNum"],
                         {"$env": "BEHAVIOR_SPEC_FIXTURE_HIST_001_QUERY_PAGENUM"})

    def test_unmapped_route_is_quarantined(self):
        result = drafts.build_drafts({"cases": [self.seed(route_contract_match=False)]})
        self.assertEqual(result["scenarios"][0]["route_review"], "ROUTE_UNMAPPED")

    def test_body_values_are_never_synthesized(self):
        result = drafts.build_drafts({"cases": [self.seed(method="POST", body_present=True,
                                                          body_type="object")]})
        item = result["scenarios"][0]
        self.assertIn("body", item["unresolved_fixture_fields"])
        self.assertNotIn("body", item["request_template"])
        self.assertFalse(item["execution_ready"])

    def test_duplicate_seed_ids_are_rejected(self):
        with self.assertRaisesRegex(ValueError, "duplicate seed_id"):
            drafts.build_drafts({"cases": [self.seed(), self.seed()]})

    def test_query_names_that_normalize_to_same_environment_name_are_rejected(self):
        with self.assertRaisesRegex(ValueError, "collide after environment-variable normalization"):
            drafts.build_drafts({"cases": [self.seed(query_parameter_names=["page-size", "page_size"])]})

    def test_invalid_path_placeholder_names_are_rejected(self):
        with self.assertRaisesRegex(ValueError, "simple identifiers"):
            drafts.build_drafts({"cases": [self.seed(path="/base/items/{item-id}/detail")]})

    def test_no_historical_value_can_leak_from_seed(self):
        secret = "PRIVATE-PLATE-AND-TOKEN"
        seed = self.seed()
        seed["params"] = {"plateNo": secret}
        seed["body"] = {"token": secret}
        encoded = json.dumps(drafts.build_drafts({"cases": [seed]}))
        self.assertNotIn(secret, encoded)


if __name__ == "__main__":
    unittest.main()
