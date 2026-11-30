import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
sys.path.insert(0, str(ROOT / "runner"))
import build_oracle_review_packet as packet_builder


class OracleReviewPacketTests(unittest.TestCase):
    def setUp(self):
        repository="kai-cn/car-monit-backend"
        revision="a"*40
        self.queue={
            "schema_version":"1.0.0",
            "queue_id":"car-monit-api.oracle-review-queue",
            "source_repository":repository,
            "source_revision":revision,
            "oracle_review_queue":[
                {
                    "review_id":"ORACLE-REVIEW-001",
                    "method":"GET","path":"/api/items",
                    "source_match_status":"EXACT_SOURCE_MATCH",
                    "review_status":"PENDING",
                    "approval_blockers":["ORACLE_EXPECTATION_REQUIRES_REVIEW"],
                    "oracle_template":{"approved":False},
                    "scenario_template":{"enabled":False},
                    "required_review":["Review expected status and response contract."]
                },
                {
                    "review_id":"ORACLE-REVIEW-002",
                    "method":"POST","path":"/api/items",
                    "source_match_status":"JAVA_SOURCE_NOT_FOUND",
                    "review_status":"PENDING",
                    "approval_blockers":["JAVA_CONTROLLER_IMPLEMENTATION_NOT_FOUND"],
                    "oracle_template":{"approved":False},
                    "scenario_template":{"enabled":False},
                    "required_review":["Confirm gateway rewrite and implementation scope."]
                }
            ]
        }
        self.trace={
            "schema_version":"1.0.0",
            "source_repository":repository,
            "source_revision":revision,
            "routes":[
                {
                    "method":"GET","path":"/api/items",
                    "source_match_status":"EXACT_SOURCE_MATCH",
                    "java_sources":[{
                        "controller":"ItemController","method_name":"list",
                        "source_file":"src/ItemController.java","source_line":20,
                        "controller_direct_dependency_calls":[{
                            "field_type":"ItemService","method_name":"list",
                            "dependency_kind":"SERVICE"
                        }],
                        "service_call_traces":[{
                            "service_type":"ItemService","service_method":"list",
                            "status":"IMPLEMENTATION_FOUND",
                            "implementations":[{"source_file":"src/ItemServiceImpl.java"}]
                        }]
                    }]
                },
                {
                    "method":"POST","path":"/api/items",
                    "source_match_status":"JAVA_SOURCE_NOT_FOUND",
                    "java_sources":[]
                }
            ]
        }
        self.source_review={
            "schema_version":"1.0.0",
            "source_repository":repository,
            "source_revision":revision,
            "reviews":[{
                "review_id":"JAVA-SOURCE-ROUTE-002",
                "method":"POST","path":"/api/items",
                "behavior_id":"ROUTE-002",
                "review_status":"PENDING"
            }]
        }

    def test_packet_preserves_pending_state_and_source_trace(self):
        packet=packet_builder.build_packet(self.queue,self.trace,self.source_review)
        self.assertEqual(packet["status"],"PENDING_REVIEW")
        self.assertEqual(packet["summary"]["routes_total"],2)
        self.assertEqual(packet["summary"]["routes_with_exact_java_source"],1)
        self.assertEqual(packet["summary"]["routes_without_exact_java_source"],1)
        self.assertEqual(packet["summary"]["oracle_approved"],0)
        self.assertEqual(packet["summary"]["scenarios_enabled"],0)
        exact=packet["reviews"][0]
        self.assertEqual(exact["java_sources"][0]["controller"],"ItemController")
        self.assertIn("blob/"+"a"*40,exact["java_sources"][0]["source_permalink"])
        self.assertEqual(exact["service_implementations_found"],1)
        missing=packet["reviews"][1]
        self.assertEqual(missing["source_review_status"],"PENDING")
        self.assertFalse(missing["oracle_approved"])
        self.assertFalse(missing["scenario_enabled"])

    def test_markdown_includes_required_review_and_never_invents_oracle(self):
        packet=packet_builder.build_packet(self.queue,self.trace,self.source_review)
        rendered=packet_builder.render_markdown(packet)
        self.assertIn("No expected response or side-effect behavior is inferred",rendered)
        self.assertIn("ORACLE-REVIEW-001",rendered)
        self.assertIn("ItemController.list",rendered)
        self.assertIn("Confirm gateway rewrite",rendered)

    def test_source_revision_mismatch_is_rejected(self):
        trace=dict(self.trace,source_revision="b"*40)
        with self.assertRaisesRegex(ValueError,"pinned Oracle review source revision"):
            packet_builder.build_packet(self.queue,trace,self.source_review)

    def test_approved_oracle_or_enabled_scenario_is_rejected(self):
        queue=dict(self.queue)
        queue["oracle_review_queue"]=[
            dict(self.queue["oracle_review_queue"][0],
                 oracle_template={"approved":True})
        ]
        trace=dict(self.trace,routes=[self.trace["routes"][0]])
        with self.assertRaisesRegex(ValueError,"must not contain an approved Oracle"):
            packet_builder.build_packet(queue,trace,dict(self.source_review,reviews=[]))
        queue["oracle_review_queue"]=[
            dict(self.queue["oracle_review_queue"][0],
                 scenario_template={"enabled":True})
        ]
        with self.assertRaisesRegex(ValueError,"must remain disabled"):
            packet_builder.build_packet(queue,trace,dict(self.source_review,reviews=[]))

    def test_duplicate_oracle_route_is_rejected(self):
        queue=dict(self.queue)
        queue["oracle_review_queue"]=[
            self.queue["oracle_review_queue"][0],
            dict(self.queue["oracle_review_queue"][0],review_id="ORACLE-REVIEW-DUPLICATE")
        ]
        with self.assertRaisesRegex(ValueError,"duplicate routes"):
            packet_builder.build_packet(queue,self.trace,self.source_review)

if __name__ == "__main__":
    unittest.main()
