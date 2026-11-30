import importlib.util
import sys
import unittest
from pathlib import Path

ROOT=Path(__file__).parents[1]
sys.path.insert(0,str(ROOT/"runner"))
spec=importlib.util.spec_from_file_location("build_behavior_review_packet",ROOT/"runner"/"build_behavior_review_packet.py")
module=importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

class BehaviorReviewPacketTests(unittest.TestCase):
    def setUp(self):
        self.inventory={
            "schema_version":"1.0.0","source_repository":"kai-cn/car-monit-backend","source_revision":"a"*40,
            "routes":[{"method":"GET","path":"/api/items","contract_kind":"READ","source_match_status":"EXACT_SOURCE_MATCH",
                "java_sources":[{"source_file":"src/ItemController.java","method_name":"list"}]}]
        }
        self.catalog={"schema_version":"1.1.0","scenarios":[
            {"behavior_id":"ROUTE-001","method":"GET","path":"/api/items","enabled":False}
        ]}
        self.trace={"schema_version":"1.0.0","source_repository":self.inventory["source_repository"],
            "source_revision":self.inventory["source_revision"],"routes":[
                {"method":"GET","path":"/api/items","service_call_traces":[{"service":"ItemService"}]}
            ]}
        self.source_queue={"schema_version":"1.0.0","queue_id":"car-monit-api.java-route-source-review-queue",
            "source_repository":self.inventory["source_repository"],"source_revision":self.inventory["source_revision"],
            "route_inventory_sha256":module.canonical_sha256(self.inventory),
            "behavior_catalog_sha256":module.canonical_sha256(self.catalog),"review_items":[]}
        self.source_report={
            "schema_version":"1.0.0","report_id":"car-monit-api.java-route-source-review-report",
            "source_repository":self.inventory["source_repository"],"source_revision":self.inventory["source_revision"],
            "route_inventory_sha256":module.canonical_sha256(self.inventory),
            "behavior_catalog_sha256":module.canonical_sha256(self.catalog),
            "status":"REVIEWED","summary":{"reviews_total":0,"reviews_pending":0,
                "mapped_to_java_source":0,"confirmed_not_implemented":0},"reviews":[],"errors":[]}
        self.oracle_queue={"schema_version":"1.0.0","queue_id":"car-monit-api.behavior-oracle-review-queue",
            "source_repository":self.inventory["source_repository"],"source_revision":self.inventory["source_revision"],
            "oracle_review_queue":[{"review_id":"ORACLE-REVIEW-001","method":"GET","path":"/api/items",
                "review_status":"PENDING","approval_blockers":[],"required_review":["inspect runtime evidence"]}]}
        self.drafts={"status":"DRAFT_NOT_EXECUTABLE","scenarios":[
            {"behavior_id":"HIST-001","historical_case_id":"case-001","route_review":"FIXTURE_REQUIRED",
                "request_template":{"method":"GET","path":"/api/items","path_params":{},
                    "query":{"page":{"$env":"PAGE"}},"body_present_in_history":False}}
        ]}
        self.seeds={"source_case_count":1,"cases":[
            {"seed_id":"HIST-001","historical_case_id":"case-001","method":"GET","path":"/api/items",
                "request_body_present":False}
        ]}

    def build(self):
        return module.build_review_packet(self.inventory,self.catalog,self.trace,self.source_queue,self.source_report,
            self.oracle_queue,self.drafts,self.seeds)

    def test_packet_joins_route_source_oracle_and_history(self):
        packet,markdown=self.build()
        self.assertEqual(packet["summary"]["golden_routes"],1)
        self.assertEqual(packet["routes"][0]["behavior_id"],"ROUTE-001")
        self.assertEqual(packet["routes"][0]["java_source_review_state"],"EXACT_SOURCE_MATCH_REQUIRES_SEMANTIC_REVIEW")
        self.assertEqual(packet["routes"][0]["oracle_queue_state"],"PENDING")
        self.assertEqual(packet["routes"][0]["oracle_decision_state"],"NOT_EVALUATED")
        self.assertEqual(packet["routes"][0]["historical_cases"][0]["behavior_id"],"HIST-001")
        self.assertNotIn("PAGE",str(packet))
        self.assertIn("禁止事项",markdown)
        self.assertIn("packet_sha256",packet)

    def test_stale_source_queue_digest_is_rejected(self):
        self.source_queue["route_inventory_sha256"]="f"*64
        with self.assertRaisesRegex(ValueError,"stale"):
            self.build()

    def test_stale_behavior_catalog_digest_is_rejected(self):
        self.source_queue["behavior_catalog_sha256"]="f"*64
        with self.assertRaisesRegex(ValueError,"stale for the behavior catalog"):
            self.build()

    def test_oracle_and_service_route_sets_must_match_inventory(self):
        self.oracle_queue["oracle_review_queue"].append({
            "review_id":"ORACLE-REVIEW-EXTRA","method":"GET","path":"/api/extra","review_status":"PENDING"
        })
        with self.assertRaisesRegex(ValueError,"Oracle review queue route set"):
            self.build()

    def test_non_exact_route_requires_source_review_entry(self):
        self.inventory["routes"][0]["source_match_status"]="JAVA_SOURCE_NOT_FOUND"
        self.source_queue["route_inventory_sha256"]=module.canonical_sha256(self.inventory)
        self.source_report["route_inventory_sha256"]=module.canonical_sha256(self.inventory)
        with self.assertRaisesRegex(ValueError,"no source review item"):
            self.build()

    def test_source_review_and_oracle_queues_must_pin_same_revision(self):
        self.oracle_queue["source_revision"]="b"*40
        with self.assertRaisesRegex(ValueError,"pinned Java source revision"):
            self.build()

    def test_validated_source_decisions_replace_permanently_pending_queue_state(self):
        self.inventory["routes"][0]["source_match_status"]="JAVA_SOURCE_NOT_FOUND"
        self.inventory["routes"][0]["java_sources"]=[]
        self.source_queue["route_inventory_sha256"]=module.canonical_sha256(self.inventory)
        # The validated report is also pinned to the exact mutated route inventory.
        self.source_report["route_inventory_sha256"]=module.canonical_sha256(self.inventory)
        self.source_queue["review_items"]=[{
            "review_id":"JAVA-SOURCE-ROUTE-001","behavior_id":"ROUTE-001",
            "method":"GET","path":"/api/items","source_match_status":"JAVA_SOURCE_NOT_FOUND",
            "review_status":"PENDING","candidate_java_sources":[]
        }]
        self.source_report.update({
            "status":"REVIEWED_WITH_IMPLEMENTATION_GAPS",
            "summary":{"reviews_total":1,"reviews_pending":0,
                "mapped_to_java_source":0,"confirmed_not_implemented":1},
            "reviews":[{"review_id":"JAVA-SOURCE-ROUTE-001","behavior_id":"ROUTE-001",
                "method":"GET","path":"/api/items","source_match_status":"JAVA_SOURCE_NOT_FOUND",
                "review_status":"CONFIRMED_NOT_IMPLEMENTED"}]
        })
        packet,markdown=self.build()
        self.assertEqual(packet["routes"][0]["java_source_review_state"],"CONFIRMED_NOT_IMPLEMENTED")
        self.assertEqual(packet["routes"][0]["java_source_review_decision"],"CONFIRMED_NOT_IMPLEMENTED")
        self.assertEqual(packet["summary"]["java_source_reviews_pending"],0)

    def test_source_report_must_match_queue_review_ids_and_catalog_digest(self):
        self.source_report["reviews"]=[{"behavior_id":"STALE-BEHAVIOR","method":"GET",
            "path":"/api/items","source_match_status":"EXACT_SOURCE_MATCH","review_status":"PENDING"}]
        self.source_report["summary"].update({"reviews_total":1,"reviews_pending":1})
        with self.assertRaisesRegex(ValueError,"review IDs do not match"):
            self.build()
        self.source_report["reviews"]=[]
        self.source_report["summary"].update({"reviews_total":0,"reviews_pending":0})
        self.source_report["behavior_catalog_sha256"]="f"*64
        with self.assertRaisesRegex(ValueError,"stale for the behavior catalog"):
            self.build()

    def test_historical_seed_route_must_match_draft(self):
        self.seeds["cases"][0]["path"]="/api/other"
        with self.assertRaisesRegex(ValueError,"does not match its draft"):
            self.build()

    def test_history_outside_golden_routes_is_preserved_as_blocked_orphan(self):
        self.drafts["scenarios"][0]["request_template"]["path"]="/api/other"
        self.seeds["cases"][0]["path"]="/api/other"
        packet,markdown=self.build()
        self.assertEqual(packet["summary"]["historical_cases_without_golden_route"],1)
        orphan=packet["unmapped_historical_cases"][0]
        self.assertEqual(orphan["behavior_id"],"HIST-001")
        self.assertEqual(orphan["mapping_state"],"UNMAPPED_OR_METHOD_MISMATCH")
        self.assertEqual(orphan["promotion_state"],"BLOCKED_PENDING_ROUTE_REVIEW")
        self.assertIn("无法严格映射的历史用例",markdown)

    def test_behavior_catalog_must_cover_exact_route_set(self):
        self.catalog["scenarios"]=[]
        self.source_queue["behavior_catalog_sha256"]=module.canonical_sha256(self.catalog)
        self.source_report["behavior_catalog_sha256"]=module.canonical_sha256(self.catalog)
        with self.assertRaisesRegex(ValueError,"route sets differ"):
            self.build()

if __name__=="__main__":
    unittest.main()
