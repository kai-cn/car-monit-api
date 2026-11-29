import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
SPEC = importlib.util.spec_from_file_location(
    "build_oracle_review_queue", ROOT / "runner" / "build_oracle_review_queue.py"
)
builder = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(builder)


class OracleReviewQueueTests(unittest.TestCase):
    def test_queue_contains_source_evidence_but_no_invented_oracle_values(self):
        route_inventory = {
            "source_repository":"kai-cn/car-monit-backend",
            "source_revision":"a"*40,
            "summary":{"exact_source_matches":1,"template_shape_matches":0,"ambiguous_matches":0,"java_source_not_found":1},
            "routes":[
                {"method":"GET","path":"/items/list","source_match_status":"EXACT_SOURCE_MATCH",
                 "java_sources":[{"controller":"ItemController","method_name":"list",
                    "source_file":"ItemController.java","source_line":10,
                    "preauthorize_annotation_present":True,"transactional_annotation_present":False}]},
                {"method":"POST","path":"/items/save","source_match_status":"JAVA_SOURCE_NOT_FOUND","java_sources":[]}
            ]
        }
        service_trace = {
            "summary":{"service_implementations_found":1,"mapper_xml_statement_matches":1},
            "routes":[
                {"method":"GET","path":"/items/list","java_sources":[{
                    "controller":"ItemController","method_name":"list","source_file":"ItemController.java",
                    "service_call_traces":[{"status":"SERVICE_IMPLEMENTATION_FOUND","service_type":"IItemService",
                        "implementations":[{"implementation_class":"ItemServiceImpl","direct_dependency_calls":[
                            {"field_name":"itemMapper","method_name":"selectItems","dependency_kind":"MAPPER",
                             "mapper_evidence":{"status":"XML_STATEMENT_FOUND"}}
                        ]}]}],
                    "controller_direct_dependency_calls":[]
                }]},
                {"method":"POST","path":"/items/save","java_sources":[]}
            ]
        }
        result = builder.build_review_queue(route_inventory, service_trace)
        self.assertEqual(result["summary"]["routes_total"],2)
        self.assertEqual(result["summary"]["approved_total"],0)
        first = result["oracle_review_queue"][0]
        self.assertEqual(first["review_status"],"PENDING")
        self.assertFalse(first["oracle_template"]["approved"])
        self.assertIsNone(first["scenario_template"]["assertions"])
        self.assertEqual(first["java_source_evidence"][0]["service_call_traces"][0]["implementations"][0]["implementation_class"],"ItemServiceImpl")
        second = result["oracle_review_queue"][1]
        self.assertIn("JAVA_ROUTE_SOURCE_MAPPING_REQUIRES_REVIEW",second["approval_blockers"])
        self.assertFalse(second["scenario_template"]["enabled"])

    def test_requires_route_trace_and_service_trace_to_cover_same_routes(self):
        with self.assertRaisesRegex(ValueError,"service trace is missing route"):
            builder.build_review_queue(
                {"routes":[{"method":"GET","path":"/missing","source_match_status":"JAVA_SOURCE_NOT_FOUND","java_sources":[]}]},
                {"routes":[]}
            )


if __name__ == "__main__":
    unittest.main()
