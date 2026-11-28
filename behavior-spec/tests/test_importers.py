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


if __name__ == "__main__":
    unittest.main()
