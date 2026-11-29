import importlib.util
import json
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
def load_module(name, path):
    spec = importlib.util.spec_from_file_location(name, ROOT / "runner" / path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

routes = load_module("import_routes", "import_routes.py")
history = load_module("import_historical_cases", "import_historical_cases.py")
readonly = load_module("import_readonly_endpoints", "import_readonly_endpoints.py")


class RouteImporterTests(unittest.TestCase):
    def test_generates_disabled_unresolved_routes(self):
        result = routes.build_catalog({"endpoints":[
            {"method":"GET","path":"/items/{id}","kind":"table"},
            {"method":"POST","path":"/items","kind":"ajax"}
        ]})
        self.assertEqual(len(result["scenarios"]), 2)
        self.assertEqual(result["scenarios"][0]["behavior_id"], "ROUTE-001")
        self.assertEqual(result["scenarios"][0]["source"], "UNRESOLVED")
        self.assertFalse(result["scenarios"][0]["enabled"])
        self.assertEqual(result["scenarios"][1]["risk"], "high")

    def test_duplicate_route_rejected(self):
        with self.assertRaises(ValueError):
            routes.build_catalog({"endpoints":[
                {"method":"GET","path":"/items","kind":"table"},
                {"method":"GET","path":"/items","kind":"table"}
            ]})

    def test_repository_catalog_is_reproducible(self):
        contract = json.loads((ROOT.parent / "car-monit-api-cpp/contracts/endpoints.golden.json").read_text(encoding="utf-8"))
        catalog = json.loads((ROOT / "catalog/behavior-catalog.json").read_text(encoding="utf-8"))
        self.assertEqual(routes.build_catalog(contract), catalog)
        self.assertEqual(len(catalog["scenarios"]), 87)


class HistoricalImporterTests(unittest.TestCase):
    def test_importer_redacts_all_fixture_values(self):
        secret = "SENSITIVE-PLATE-AND-TOKEN-123"
        source = [{"id":"case-1","group":"cars","method":"GET","path":"/cars/1",
                   "params":{"plateNo":secret,"token":secret},"body":{"secret":secret}}]
        contract = {"endpoints":[{"method":"GET","path":"/cars/{id}","kind":"ajax_entity"}]}
        result = history.build_inventory(source, contract)
        encoded = json.dumps(result, ensure_ascii=False)
        self.assertNotIn(secret, encoded)
        case = result["cases"][0]
        self.assertEqual(case["path"], "/cars/{id}")
        self.assertEqual(case["query_parameter_names"], ["plateNo", "token"])
        self.assertEqual(case["body_type"], "object")
        self.assertFalse(case["enabled"])
        self.assertEqual(case["source"], "UNRESOLVED")

    def test_unknown_route_is_retained_as_observation_seed(self):
        result = history.build_inventory([
            {"id":"404","group":"routing","method":"GET","path":"/not-found",
             "params":None,"body":None}
        ], {"endpoints":[]})
        case = result["cases"][0]
        self.assertFalse(case["route_contract_match"])
        self.assertEqual(case["path"], "/not-found")

    def test_repository_historical_inventory_is_reproducible(self):
        cases = json.loads((ROOT.parent / "car-monit-api-go/docs/parity-2026-11-02/tools/cases.json").read_text(encoding="utf-8"))
        contract = json.loads((ROOT.parent / "car-monit-api-cpp/contracts/endpoints.golden.json").read_text(encoding="utf-8"))
        inventory = json.loads((ROOT / "catalog/historical-case-seeds.json").read_text(encoding="utf-8"))
        self.assertEqual(history.build_inventory(cases, contract), inventory)
        self.assertEqual(len(inventory["cases"]), 364)
        self.assertTrue(all(not item["enabled"] for item in inventory["cases"]))


class ReadOnlyEndpointImporterTests(unittest.TestCase):
    def test_redacts_concrete_path_values(self):
        result = readonly.build_inventory("/cars/123456/list\n", {
            "endpoints":[{"method":"GET","path":"/cars/{id}/list","kind":"table"}]
        })
        self.assertEqual(result["seeds"][0]["route_template"], "/cars/{id}/list")
        self.assertNotIn("123456", json.dumps(result))

    def test_unmatched_read_only_route_fails_closed(self):
        with self.assertRaisesRegex(ValueError, "maps to 0"):
            readonly.build_inventory("/unknown/123\n", {"endpoints":[]})

    def test_repository_read_only_inventory_is_reproducible(self):
        endpoint_text = (ROOT.parent / "scripts/v3/ops/parity/endpoints/api-read-only.txt").read_text(encoding="utf-8")
        contract = json.loads((ROOT.parent / "car-monit-api-cpp/contracts/endpoints.golden.json").read_text(encoding="utf-8"))
        inventory = json.loads((ROOT / "catalog/read-only-endpoint-seeds.json").read_text(encoding="utf-8"))
        self.assertEqual(readonly.build_inventory(endpoint_text, contract), inventory)
        self.assertEqual(inventory["matched_count"], 52)
        self.assertEqual(inventory["unique_route_count"], 52)
        self.assertTrue(all(not item["enabled"] for item in inventory["seeds"]))


class SchemaTests(unittest.TestCase):
    def test_schema_is_valid_json_and_draft_2020_12(self):
        schema = json.loads((ROOT / "schemas/behavior-catalog.schema.json").read_text(encoding="utf-8"))
        self.assertEqual(schema["$schema"], "https://json-schema.org/draft/2020-12/schema")
        self.assertIn("scenario", schema["$defs"])
        artifact_schema = json.loads((ROOT / "schemas/probe-artifact.schema.json").read_text(encoding="utf-8"))
        self.assertEqual(artifact_schema["properties"]["schema_version"]["const"], "1.0.0")
        side_effect_schema = json.loads((ROOT / "schemas/side-effect-snapshot.schema.json").read_text(encoding="utf-8"))
        self.assertEqual(side_effect_schema["properties"]["schema_version"]["const"], "1.0.0")
        target_schema = json.loads((ROOT / "schemas/target-matrix.schema.json").read_text(encoding="utf-8"))
        self.assertEqual(target_schema["properties"]["schema_version"]["const"], "1.0.0")
        fixture_schema = json.loads((ROOT / "schemas/fixture-manifest.schema.json").read_text(encoding="utf-8"))
        self.assertEqual(fixture_schema["properties"]["contains_production_data"]["const"], False)
        oracle_schema = json.loads((ROOT / "oracles/oracle-record.schema.json").read_text(encoding="utf-8"))
        self.assertEqual(oracle_schema["properties"]["approved"]["const"], True)
        fixture = json.loads((ROOT / "fixtures/synthetic-health-v1.json").read_text(encoding="utf-8"))
        self.assertFalse(fixture["contains_production_data"])
        self.assertTrue((ROOT / "decisions/DEC-TEST-001.md").is_file())


if __name__ == "__main__":
    unittest.main()
