import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
sys.path.insert(0, str(ROOT / "runner"))
import triage_java_route_source_gaps as triage


class JavaRouteSourceTriageTests(unittest.TestCase):
    def setUp(self):
        self.revision="a"*40
        self.inventory={
            "schema_version":"1.0.0",
            "source_repository":"kai-cn/car-monit-backend",
            "source_revision":self.revision,
            "routes":[],
            "java_routes":[
                {
                    "method":"GET","path":"/base/fwqjcxx/list",
                    "source_file":"src/FwqjcxxController.java",
                    "package":"example","controller":"FwqjcxxController",
                    "method_name":"list","source_line":44,
                    "mapping_annotation":"GetMapping"
                },
                {
                    "method":"POST","path":"/base/fwqjcxx",
                    "source_file":"src/FwqjcxxController.java",
                    "package":"example","controller":"FwqjcxxController",
                    "method_name":"add","source_line":88,
                    "mapping_annotation":"PostMapping"
                }
            ]
        }
        self.queue={
            "schema_version":"1.0.0",
            "source_repository":"kai-cn/car-monit-backend",
            "source_revision":self.revision,
            "review_items":[{
                "review_id":"JAVA-SOURCE-ROUTE-001",
                "behavior_id":"ROUTE-001",
                "method":"GET","path":"/base/fwqjcxx/listAll",
                "source_match_status":"JAVA_SOURCE_NOT_FOUND"
            }]
        }
        self.queue["route_inventory_sha256"]=triage.canonical_sha256(self.inventory)

    def test_candidate_ranking_is_explanatory_and_never_approves(self):
        report=triage.build_report(self.inventory,self.queue)
        item=report["reviews"][0]
        self.assertEqual(report["status"],"SUGGESTIONS_ONLY")
        self.assertEqual(item["review_status"],"PENDING")
        self.assertEqual(item["decision_effect"],"NONE_SUGGESTIONS_ONLY")
        self.assertEqual(report["summary"]["approved_mappings"],0)
        self.assertEqual(item["top_candidates"][0]["method_name"],"list")
        self.assertRegex(item["top_candidates"][0]["matched_source_id"],r"^[0-9a-f]{64}$")
        self.assertEqual(item["top_candidates"][0]["confidence"],"HIGH")
        self.assertTrue(item["top_candidates"][0]["reasons"])

    def test_http_method_mismatch_is_not_suggested(self):
        queue=dict(self.queue)
        queue["review_items"]=[dict(self.queue["review_items"][0],method="DELETE")]
        report=triage.build_report(self.inventory,queue)
        self.assertEqual(report["reviews"][0]["candidate_count"],0)
        self.assertEqual(report["summary"]["approved_mappings"],0)

    def test_stale_review_queue_inventory_digest_is_rejected(self):
        queue=dict(self.queue,route_inventory_sha256="f"*64)
        with self.assertRaisesRegex(ValueError,"does not match"):
            triage.build_report(self.inventory,queue)

    def test_candidate_order_is_deterministic(self):
        first=triage.build_report(self.inventory,self.queue)
        second=triage.build_report(self.inventory,self.queue)
        self.assertEqual(first,second)

    def test_top_k_is_bounded(self):
        with self.assertRaisesRegex(ValueError,"top_k"):
            triage.build_report(self.inventory,self.queue,top_k=21)

if __name__ == "__main__":
    unittest.main()
