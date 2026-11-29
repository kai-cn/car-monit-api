import importlib.util
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).parents[1]
RUNNER = ROOT / "runner"
sys.path.insert(0, str(RUNNER))
SPEC = importlib.util.spec_from_file_location(
    "manage_historical_promotion_ledger", RUNNER / "manage_historical_promotion_ledger.py"
)
manager = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(manager)


class HistoricalPromotionLedgerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.repo = Path(self.temp.name)
        (self.repo / "behavior-spec" / "fixtures").mkdir(parents=True)
        (self.repo / "behavior-spec" / "decisions").mkdir(parents=True)
        runner = self.repo / "behavior-spec" / "runner"
        runner.mkdir(parents=True)
        self.patched = [
            patch.object(manager.behavior_compare, "__file__", str(runner / "behavior_compare.py")),
            patch.object(manager.promotion.behavior_compare, "__file__", str(runner / "behavior_compare.py")),
        ]
        for item in self.patched:
            item.start()
        self.fixture_manifest("parent-fixture-v1")
        self.fixture_manifest("history-fixture-v1")
        (self.repo / "behavior-spec" / "decisions" / "DEC-ORACLE-PARENT-001.md").write_text(
            "# Parent Oracle\n\nReviewed the synthetic Golden Route contract.\n", encoding="utf-8"
        )
        self.inputs = self.make_inputs()
        self.template = manager.build_ledger_template(*self.inputs)

    def tearDown(self):
        for item in reversed(self.patched):
            item.stop()
        self.temp.cleanup()

    def fixture_manifest(self, fixture_id):
        manifest = {
            "schema_version":"1.0.0",
            "fixture_id":fixture_id,
            "environment":"isolated-unit-test",
            "systems":["http"],
            "namespace":"historical-ledger-test",
            "setup":None,
            "teardown":None,
            "replay_safe":True,
            "concurrency_safe":True,
            "contains_production_data":False,
            "owner":"behavior-spec-tests",
            "notes":"Synthetic HTTP fixture used only by offline historical promotion tests."
        }
        path=self.repo/"behavior-spec"/"fixtures"/(fixture_id+".json")
        path.write_text(json.dumps(manifest),encoding="utf-8")

    def parent_scenario(self):
        return {
            "behavior_id":"ROUTE-001","domain":"items","title":"Golden route list",
            "description":"Approved synthetic behavior contract for the parent Golden Route.",
            "method":"GET","path":"/api/items","risk":"low","source":"PRODUCT_SPEC",
            "assertions":{"status":200,"body_mode":"empty"},
            "comparison":{"mode":"exact","ignore_json_paths":[]},
            "enabled":True,"query":{},"path_params":{},
            "fixture_ref":"behavior-spec/fixtures/parent-fixture-v1.json",
            "oracle_record":{
                "behavior_id":"ROUTE-001","source":"PRODUCT_SPEC","approved":True,
                "fixture_id":"parent-fixture-v1","reviewer":"parent-reviewer",
                "decision_id":"DEC-ORACLE-PARENT-001","approved_at":"2026-11-28T10:00:00+00:00",
                "evidence":["https://example.com/parent-spec"]
            }
        }

    def make_inputs(self, route_status="EXACT_SOURCE_MATCH", source_review_status=None, parent_approved=True):
        revision="a"*40
        java_source={
            "method":"GET","path":"/api/items","source_file":"src/ItemController.java",
            "package":"example","controller":"ItemController","method_name":"list",
            "source_line":20,"mapping_annotation":"GetMapping"
        }
        route={
            "method":"GET","path":"/api/items","source_match_status":route_status,
            "java_sources":[java_source] if route_status=="EXACT_SOURCE_MATCH" else []
        }
        inventory={
            "schema_version":"1.0.0","source_repository":"kai-cn/car-monit-backend",
            "source_revision":revision,"routes":[route],
            "java_routes":[java_source] if route_status=="EXACT_SOURCE_MATCH" else []
        }
        trace={
            "schema_version":"1.0.0","source_repository":inventory["source_repository"],
            "source_revision":revision,"routes":[{
                "method":"GET","path":"/api/items","source_match_status":route_status
            }]
        }
        queue={
            "schema_version":"1.0.0","queue_id":"car-monit-api.behavior-oracle-review-queue",
            "source_repository":inventory["source_repository"],"source_revision":revision,
            "oracle_review_queue":[{
                "review_id":"ORACLE-REVIEW-001","method":"GET","path":"/api/items",
                "source_match_status":route_status
            }]
        }
        behavior={
            "schema_version":"1.1.0","catalog_id":"car-monit-api.behavior",
            "scenarios":[{
                "behavior_id":"ROUTE-001","domain":"items","title":"Golden route list",
                "description":"Golden route metadata without an approved executable Oracle.",
                "method":"GET","path":"/api/items","risk":"low","source":"UNRESOLVED",
                "assertions":{"status":None,"body_mode":"observe"},
                "comparison":{"mode":"observe","ignore_json_paths":[]},
                "enabled":False,"disabled_reason":"Awaiting approval."
            }]
        }
        source_reviews=[]
        if route_status!="EXACT_SOURCE_MATCH":
            source_reviews=[{
                "review_id":"JAVA-SOURCE-ROUTE-001","behavior_id":"ROUTE-001",
                "method":"GET","path":"/api/items",
                "review_status":source_review_status or "PENDING"
            }]
        source_counts={
            "reviews_total":len(source_reviews),
            "reviews_pending":sum(x["review_status"]=="PENDING" for x in source_reviews),
            "mapped_to_java_source":sum(x["review_status"]=="MAPPED_TO_JAVA_SOURCE" for x in source_reviews),
            "confirmed_not_implemented":sum(x["review_status"]=="CONFIRMED_NOT_IMPLEMENTED" for x in source_reviews),
            "source_mapping_gaps_remaining":sum(x["review_status"] in {"PENDING","CONFIRMED_NOT_IMPLEMENTED"} for x in source_reviews)
        }
        source_status=("IN_PROGRESS" if source_counts["reviews_pending"] else
                       "REVIEWED_WITH_IMPLEMENTATION_GAPS" if source_counts["confirmed_not_implemented"] else "REVIEWED")
        source_report={
            "schema_version":"1.0.0","report_id":"car-monit-api.java-route-source-review-report",
            "source_repository":inventory["source_repository"],"source_revision":revision,
            "route_inventory_sha256":manager.canonical_sha256(inventory),
            "behavior_catalog_sha256":manager.canonical_sha256(behavior),
            "status":source_status,"summary":source_counts,"reviews":source_reviews,"errors":[]
        }
        parent={"scenarios":[self.parent_scenario()]} if parent_approved else {"scenarios":[]}
        parent.update({
            "schema_version":"1.0.0","catalog_id":"car-monit-api.approved-oracle-candidate",
            "description":"Test-only approved parent Golden Route catalog."
        })
        if not parent_approved:
            parent["scenarios"]=[]
        oracle_pending=0 if parent_approved else 1
        oracle_report={
            "schema_version":"1.0.0",
            "report_id":"car-monit-api.oracle-approval-report",
            "source_repository":inventory["source_repository"],
            "status":"ALL_REVIEWED" if parent_approved else "IN_PROGRESS",
            "source_revision":revision,
            "route_inventory_sha256":manager.canonical_sha256(inventory),
            "behavior_catalog_sha256":manager.canonical_sha256(behavior),
            "source_review_report_sha256":manager.canonical_sha256(source_report),
            "candidate_catalog_sha256":manager.canonical_sha256(parent),
            "errors":[],
            "summary":{
                "reviews_total":1,"reviews_pending":oracle_pending,
                "approved_scenarios":len(parent["scenarios"]),
                "rejected_reviews":0,"candidate_scenarios":len(parent["scenarios"])
            }
        }
        return ({
            "schema_version":"1.0.0","status":"DRAFT_NOT_EXECUTABLE",
            "summary":{"total":1,"by_route_review":{"FIXTURE_REQUIRED":1,"ROUTE_UNMAPPED":0,"METHOD_MISMATCH":0}},
            "scenarios":[{
                "behavior_id":"HIST-001","historical_case_id":"history-case-001",
                "route_review":"FIXTURE_REQUIRED",
                "request_template":{
                    "method":"GET","path":"/api/items","path_params":{},
                    "query":{"page":{"$env":"HIST_PAGE"}},
                    "body_present_in_history":False
                }
            }]
        },{
            "schema_version":"1.0.0","source_case_count":1,
            "cases":[{
                "seed_id":"HIST-001","historical_case_id":"history-case-001",
                "method":"GET","path":"/api/items",
                "route_contract_match":True,"method_matches_contract":True
            }]
        },inventory,behavior,source_report,oracle_report,parent)

    def approved_scenario_and_review(self):
        decision_id="DEC-HIST-TEST-001"
        (self.repo/"behavior-spec"/"decisions"/(decision_id+".md")).write_text(
            "# Historical Oracle\n\nReviewed synthetic history values against the approved parent contract.\n",
            encoding="utf-8"
        )
        reference="https://example.com/historical-contract"
        scenario={
            "behavior_id":"HIST-001","domain":"history","title":"Synthetic historical item list",
            "description":"Synthetic, sanitized paging example approved for historical parity.",
            "method":"GET","path":"/api/items","risk":"low","source":"PRODUCT_SPEC",
            "assertions":{"status":200,"body_mode":"empty"},
            "comparison":{"mode":"exact","ignore_json_paths":[]},
            "enabled":True,"query":{"page":1},"path_params":{},
            "fixture_ref":"behavior-spec/fixtures/history-fixture-v1.json",
            "oracle_record":{
                "behavior_id":"HIST-001","source":"PRODUCT_SPEC","approved":True,
                "fixture_id":"history-fixture-v1","reviewer":"history-reviewer",
                "decision_id":decision_id,"approved_at":"2026-11-28T11:00:00+00:00",
                "evidence":[reference]
            }
        }
        review={
            "reviewer":"history-reviewer","decision_id":decision_id,
            "reviewed_at":"2026-11-28T11:00:00+00:00",
            "rationale":"Reviewed the synthetic page parameter, parent Oracle and fixture isolation before approving the history case.",
            "evidence":[{
                "type":"PRODUCT_SPEC","reference":reference,"sha256":"b"*64,
                "note":"The referenced product contract confirms the expected synthetic paging behavior."
            }]
        }
        return scenario,review

    def validate(self, ledger=None, template=None, inputs=None):
        drafts,seeds,inventory,behavior,source_report,oracle_report,parent = inputs or self.inputs
        with patch.object(manager.behavior_compare,"__file__",str(self.repo/"behavior-spec"/"runner"/"behavior_compare.py")), \
             patch.object(manager.promotion.behavior_compare,"__file__",str(self.repo/"behavior-spec"/"runner"/"behavior_compare.py")):
            fresh_template=template or manager.build_ledger_template(
                drafts,seeds,inventory,behavior,source_report,oracle_report,parent
            )
            ledger=ledger or fresh_template
            return manager.validate_ledger(ledger,fresh_template,drafts,parent,self.repo)

    def test_empty_ledger_keeps_history_pending_and_candidate_unchanged(self):
        candidate,report,errors=self.validate()
        self.assertEqual(errors,[])
        self.assertEqual(report["status"],"IN_PROGRESS")
        self.assertEqual(report["summary"]["draft_total"],1)
        self.assertEqual(report["summary"]["pending_total"],1)
        self.assertEqual(report["summary"]["approved_total"],0)
        self.assertEqual(candidate["scenarios"],[self.parent_scenario()])

    def test_parent_oracle_must_be_approved_before_history(self):
        inputs=list(self.inputs)
        inputs[5],inputs[6]=self.make_inputs(parent_approved=False)[5:]
        drafts,seeds,inventory,behavior,source_report,oracle_report,parent=inputs
        template=manager.build_ledger_template(drafts,seeds,inventory,behavior,source_report,oracle_report,parent)
        entry=dict(template["reviews"][0])
        scenario,review=self.approved_scenario_and_review()
        entry.update({"decision":"APPROVED","scenario":scenario,"review":review})
        ledger=dict(template)
        ledger["reviews"]=[entry]
        candidate,report,errors=self.validate(ledger,template,inputs)
        self.assertEqual(report["status"],"INVALID")
        self.assertEqual(candidate["scenarios"],[])
        self.assertTrue(any("parent Golden Route Oracle has not been approved" in item for item in errors))

    def test_complete_synthetic_history_oracle_generates_candidate_only(self):
        entry=dict(self.template["reviews"][0])
        scenario,review=self.approved_scenario_and_review()
        entry.update({"decision":"APPROVED","scenario":scenario,"review":review})
        ledger=dict(self.template)
        ledger["reviews"]=[entry]
        candidate,report,errors=self.validate(ledger)
        self.assertEqual(errors,[])
        self.assertEqual(report["status"],"ALL_REVIEWED")
        self.assertEqual(report["summary"]["approved_total"],1)
        self.assertEqual(len(candidate["scenarios"]),2)
        self.assertEqual(candidate["scenarios"][1]["behavior_id"],"HIST-001")

    def test_unmapped_and_method_mismatch_cases_cannot_be_approved(self):
        for route_review in ("ROUTE_UNMAPPED","METHOD_MISMATCH"):
            with self.subTest(route_review=route_review):
                inputs=list(self.inputs)
                drafts=dict(inputs[0])
                draft=dict(inputs[0]["scenarios"][0],route_review=route_review)
                drafts["scenarios"]=[draft]
                drafts["summary"]={"total":1,"by_route_review":{
                    "FIXTURE_REQUIRED":0,"ROUTE_UNMAPPED":int(route_review=="ROUTE_UNMAPPED"),
                    "METHOD_MISMATCH":int(route_review=="METHOD_MISMATCH")
                }}
                seed=dict(inputs[1]["cases"][0],
                    route_contract_match=route_review!="ROUTE_UNMAPPED",
                    method_matches_contract=route_review!="METHOD_MISMATCH")
                seeds=dict(inputs[1],cases=[seed])
                inputs[0]=drafts
                inputs[1]=seeds
                template=manager.build_ledger_template(*inputs)
                entry=dict(template["reviews"][0])
                scenario,review=self.approved_scenario_and_review()
                entry.update({"decision":"APPROVED","scenario":scenario,"review":review})
                ledger=dict(template);ledger["reviews"]=[entry]
                candidate,report,errors=self.validate(ledger,template,tuple(inputs))
                self.assertEqual(report["status"],"INVALID")
                self.assertEqual(candidate["scenarios"],[])

    def test_unknown_source_review_status_is_rejected_even_when_counters_match(self):
        inputs=list(self.make_inputs(route_status="TEMPLATE_SHAPE_MATCH"))
        source_report=dict(inputs[4])
        source_report["reviews"]=[dict(source_report["reviews"][0],review_status="UNRECOGNIZED")]
        inputs[4]=source_report
        with self.assertRaisesRegex(ValueError,"invalid review_status"):
            manager.build_ledger_template(*inputs)

    def test_source_review_route_must_match_behavior_contract(self):
        inputs=list(self.make_inputs(route_status="TEMPLATE_SHAPE_MATCH"))
        source_report=dict(inputs[4])
        source_report["reviews"]=[dict(source_report["reviews"][0],path="/api/other")]
        inputs[4]=source_report
        with self.assertRaisesRegex(ValueError,"method/path does not match behavior catalog"):
            manager.build_ledger_template(*inputs)

    def test_stale_oracle_candidate_hash_and_source_report_are_rejected(self):
        drafts,seeds,inventory,behavior,source_report,oracle_report,parent=self.inputs
        stale=dict(oracle_report);stale["candidate_catalog_sha256"]="f"*64
        with self.assertRaisesRegex(ValueError,"candidate catalog does not match"):
            manager.build_ledger_template(drafts,seeds,inventory,behavior,source_report,stale,parent)
        stale_source=dict(source_report);stale_source["route_inventory_sha256"]="f"*64
        with self.assertRaisesRegex(ValueError,"does not match current route inventory"):
            manager.build_ledger_template(drafts,seeds,inventory,behavior,stale_source,oracle_report,parent)

    def test_rejected_entry_is_audited_but_never_promoted(self):
        entry=dict(self.template["reviews"][0])
        entry.update({
            "decision":"REJECTED","scenario":None,
            "rejection_reason":"Historical request contract could not be corroborated by independent source evidence.",
            "review":{
                "reviewer":"history-reviewer","decision_id":"DEC-HIST-REJECT-001",
                "reviewed_at":"2026-11-28T11:00:00+00:00",
                "rationale":"Rejected because the historical request could not be matched to a trusted product contract.",
                "evidence":[{
                    "type":"PRODUCT_SPEC","reference":"https://example.com/review",
                    "sha256":"c"*64,"note":"Reviewed the available product specification and found no supporting rule."
                }]
            }
        })
        ledger=dict(self.template);ledger["reviews"]=[entry]
        candidate,report,errors=self.validate(ledger)
        self.assertEqual(errors,[])
        self.assertEqual(report["status"],"REVIEWED_WITH_REJECTIONS")
        self.assertEqual(report["summary"]["rejected_total"],1)
        self.assertEqual(len(candidate["scenarios"]),1)

if __name__ == "__main__":
    unittest.main()
