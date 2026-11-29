import importlib.util
import sys
import unittest
from pathlib import Path

ROOT=Path(__file__).parents[1]
spec=importlib.util.spec_from_file_location("build_behavior_review_progress",ROOT/"runner"/"build_behavior_review_progress.py")
module=importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

class BehaviorReviewProgressTests(unittest.TestCase):
    def setUp(self):
        self.revision="a"*40
        self.repository="kai-cn/car-monit-backend"
        self.route_inventory={"schema_version":"1.0.0","source_repository":self.repository,"source_revision":self.revision,"routes":[]}
        self.behavior_catalog={"schema_version":"1.1.0","scenarios":[]}
        self.service_trace={"schema_version":"1.0.0","source_repository":self.repository,"source_revision":self.revision}
        self.oracle_queue={"schema_version":"1.0.0","queue_id":"car-monit-api.behavior-oracle-review-queue"}
        self.drafts={"schema_version":"1.0.0","scenarios":[{"behavior_id":"HIST-001"}]}
        self.source_report={
            "schema_version":"1.0.0","report_id":"car-monit-api.java-route-source-review-report",
            "source_repository":self.repository,"source_revision":self.revision,
            "route_inventory_sha256":module.canonical_sha256(self.route_inventory),
            "behavior_catalog_sha256":module.canonical_sha256(self.behavior_catalog),
            "summary":{"reviews_total":0,"reviews_pending":0,"mapped_to_java_source":0,"confirmed_not_implemented":0},
            "reviews":[]
        }
        self.oracle_candidate={"schema_version":"1.0.0","catalog_id":"oracle-candidate","scenarios":[]}
        self.oracle_ledger={"schema_version":"1.0.0","ledger_id":"car-monit-api.oracle-approval-ledger",
            "source_revision":self.revision,"reviews":[
                {"behavior_id":"ROUTE-001","decision":"PENDING"}
            ]}
        self.oracle_report={
            "schema_version":"1.0.0","report_id":"car-monit-api.oracle-approval-report",
            "source_repository":self.repository,"source_revision":self.revision,
            "route_inventory_sha256":module.canonical_sha256(self.route_inventory),
            "service_trace_sha256":module.canonical_sha256(self.service_trace),
            "oracle_queue_sha256":module.canonical_sha256(self.oracle_queue),
            "behavior_catalog_sha256":module.canonical_sha256(self.behavior_catalog),
            "source_review_report_sha256":module.canonical_sha256(self.source_report),
            "candidate_catalog_sha256":module.canonical_sha256(self.oracle_candidate),
            "normalized_ledger_sha256":module.canonical_sha256(self.oracle_ledger),
            "summary":{"reviews_total":1,"reviews_pending":1,"approved_scenarios":0,"rejected_reviews":0,"candidate_scenarios":0}
        }
        self.history_ledger={"schema_version":"1.0.0","ledger_id":"car-monit-api.historical-review-ledger",
            "reviews":[{"behavior_id":"HIST-001","decision":"PENDING"}]}
        self.history_candidate={"schema_version":"1.0.0","catalog_id":"historical-candidate","scenarios":[]}
        self.history_report={
            "schema_version":"1.0.0","report_id":"car-monit-api.historical-promotion-report",
            "source_repository":self.repository,"source_revision":self.revision,
            "historical_drafts_sha256":module.canonical_sha256(self.drafts),
            "historical_seeds_sha256":module.canonical_sha256({"cases":[{"seed_id":"HIST-001"}]}),
            "route_inventory_sha256":module.canonical_sha256(self.route_inventory),
            "behavior_catalog_sha256":module.canonical_sha256(self.behavior_catalog),
            "source_review_report_sha256":module.canonical_sha256(self.source_report),
            "oracle_approval_report_sha256":module.canonical_sha256(self.oracle_report),
            "oracle_candidate_catalog_sha256":module.canonical_sha256(self.oracle_candidate),
            "normalized_ledger_sha256":module.canonical_sha256(self.history_ledger),
            "candidate_catalog_sha256":module.canonical_sha256(self.history_candidate),
            "summary":{"draft_total":1,"pending_total":1,"approved_total":0,"rejected_total":0,
                "blocked_pending_total":0,"candidate_scenarios":0}
        }
        self.packet={
            "schema_version":"1.0.0","packet_id":"car-monit-api.behavior-review-packet",
            "source_repository":self.repository,"source_revision":self.revision,
            "input_digests":{
                "route_inventory_sha256":module.canonical_sha256(self.route_inventory),
                "behavior_catalog_sha256":module.canonical_sha256(self.behavior_catalog),
                "java_source_review_report_sha256":module.canonical_sha256(self.source_report),
                "service_trace_sha256":module.canonical_sha256(self.service_trace),
                "oracle_review_queue_sha256":module.canonical_sha256(self.oracle_queue),
                "historical_drafts_sha256":module.canonical_sha256(self.drafts),
                "historical_seeds_sha256":module.canonical_sha256({"cases":[{"seed_id":"HIST-001"}]})
            },
            "routes":[{"behavior_id":"ROUTE-001","method":"GET","path":"/api/items",
                "java_source_match_status":"EXACT_SOURCE_MATCH","java_source_review_state":"EXACT_SOURCE_MATCH_REQUIRES_SEMANTIC_REVIEW",
                "oracle_review_state":"PENDING","historical_cases":[{"behavior_id":"HIST-001","route_review":"FIXTURE_REQUIRED"}]}],
            "unmapped_historical_cases":[]
        }
        self.rebind_packet()

    def rebind_packet(self):
        unsigned={key:value for key,value in self.packet.items() if key!="packet_sha256"}
        self.packet["packet_sha256"]=module.canonical_sha256(unsigned)

    def build(self):
        return module.build_progress(self.packet,self.source_report,self.oracle_report,self.oracle_ledger,
            self.oracle_candidate,self.history_report,self.history_ledger,self.history_candidate)

    def test_progress_dashboard_overlays_real_ledger_decisions(self):
        report,markdown=self.build()
        self.assertEqual(report["summary"]["golden_routes"],1)
        self.assertEqual(report["routes"][0]["java_source_review_state"],"EXACT_SOURCE_MATCH")
        self.assertEqual(report["routes"][0]["oracle_decision"],"PENDING")
        self.assertEqual(report["routes"][0]["historical_cases"][0]["promotion_state"],"PENDING")
        self.assertIn("Oracle 待审/批准/拒绝：1 / 0 / 0",markdown)
        self.assertIn("progress_sha256",report)

    def test_reviewer_attribution_is_exposed_without_copying_evidence_values(self):
        self.oracle_ledger["reviews"][0].update({
            "decision":"REJECTED",
            "approval":{"reviewer":"reviewer-1","decision_id":"DEC-ORACLE-001",
                "approved_at":"2026-11-29T10:00:00+00:00","evidence_count":999,
                "rationale":"ORACLE_RATIONALE_PRIVATE https://private.example/oracle?token=do-not-export",
                "evidence":[{"type":"PRODUCT_SPEC","reference":"https://example.test/spec","sha256":"a"*64}]}
        })
        self.oracle_report["summary"].update({"reviews_pending":0,"rejected_reviews":1})
        self.oracle_report["normalized_ledger_sha256"]=module.canonical_sha256(self.oracle_ledger)
        self.history_ledger["reviews"][0].update({
            "decision":"REJECTED",
            "review":{"reviewer":"reviewer-2","decision_id":"DEC-HIST-001",
                "reviewed_at":"2026-11-29T10:01:00+00:00",
                "rationale":"HISTORY_RATIONALE_PRIVATE request_body=classified https://private.example/history", "evidence_count":999,
                "evidence":[{"type":"PRODUCT_SPEC","reference":"https://example.test/history","sha256":"b"*64}]}
        })
        self.history_report["summary"].update({"pending_total":0,"rejected_total":1,"blocked_pending_total":0})
        self.history_report["oracle_approval_report_sha256"]=module.canonical_sha256(self.oracle_report)
        self.history_report["normalized_ledger_sha256"]=module.canonical_sha256(self.history_ledger)
        report,markdown=self.build()
        route=report["routes"][0]
        self.assertEqual(route["oracle_review"]["reviewer"],"reviewer-1")
        self.assertEqual(route["oracle_review"]["evidence_count"],1)
        self.assertTrue(route["oracle_review"]["rationale_provided"])
        history=route["historical_cases"][0]["review_attribution"]
        self.assertEqual(history["reviewer"],"reviewer-2")
        self.assertEqual(history["evidence_count"],1)
        self.assertTrue(history["rationale_provided"])
        self.assertNotIn("example.test",str(report))
        self.assertNotIn("PRIVATE",str(report)+" "+markdown)
        self.assertNotIn("classified",str(report)+" "+markdown)
        self.assertNotIn("private.example",str(report)+" "+markdown)
        self.assertIn("reviewer-1",markdown)
        self.assertIn("reviewer-2",markdown)

    def test_java_source_reviewer_attribution_is_read_from_validated_report(self):
        self.source_report['reviews']=[{'behavior_id':'ROUTE-001','review_status':'MAPPED_TO_JAVA_SOURCE',
            'reviewer':'source-reviewer','decision_id':'DEC-SOURCE-001','reviewed_at':'2026-11-29T04:00:00+00:00',
            'rationale':'SOURCE_RATIONALE_PRIVATE https://private.example/source?token=never-export','evidence_count':2}]
        self.source_report['summary'].update({'reviews_total':1,'reviews_pending':0,'mapped_to_java_source':1})
        self.packet["input_digests"]["java_source_review_report_sha256"]=module.canonical_sha256(self.source_report)
        self.oracle_report['source_review_report_sha256']=module.canonical_sha256(self.source_report)
        self.history_report['source_review_report_sha256']=module.canonical_sha256(self.source_report)
        self.history_report['oracle_approval_report_sha256']=module.canonical_sha256(self.oracle_report)
        report,markdown=self.build()
        attribution=report['routes'][0]['java_source_review']
        self.assertEqual(attribution['reviewer'],'source-reviewer')
        self.assertEqual(attribution['decision_id'],'DEC-SOURCE-001')
        self.assertEqual(attribution['evidence_count'],2)
        self.assertTrue(attribution['rationale_provided'])
        self.assertNotIn("SOURCE_RATIONALE_PRIVATE",str(report)+" "+markdown)
        self.assertIn('source-reviewer',markdown)

    def test_source_review_report_digest_must_match_review_packet(self):
        self.packet["input_digests"]["java_source_review_report_sha256"]="f"*64
        self.rebind_packet()
        with self.assertRaisesRegex(ValueError,"source review report digest does not match"):
            self.build()

    def test_tampered_review_packet_content_is_rejected_by_packet_digest(self):
        self.packet["routes"][0]["path"]="/api/tampered"
        with self.assertRaisesRegex(ValueError,"packet digest is stale"):
            self.build()

    def test_stale_blocked_pending_count_is_rejected(self):
        self.history_report["summary"]["blocked_pending_total"]=999
        with self.assertRaisesRegex(ValueError,"blocked pending count does not match"):
            self.build()

    def test_stale_oracle_source_review_binding_is_rejected(self):
        self.oracle_report["source_review_report_sha256"]="f"*64
        with self.assertRaisesRegex(ValueError,"current Java source review report"):
            self.build()

    def test_oracle_report_counters_must_match_normalized_ledger(self):
        self.oracle_report["summary"]["reviews_pending"]=0
        self.oracle_report["normalized_ledger_sha256"]=module.canonical_sha256(self.oracle_ledger)
        self.history_report["oracle_approval_report_sha256"]=module.canonical_sha256(self.oracle_report)
        with self.assertRaisesRegex(ValueError,"counters do not match"):
            self.build()

    def test_oracle_ledger_decision_changes_are_rejected_even_when_counts_match(self):
        self.oracle_ledger["reviews"][0]["decision"]="REJECTED"
        with self.assertRaisesRegex(ValueError,"Oracle report normalized ledger digest is stale"):
            self.build()

    def test_historical_seed_inventory_digest_must_match_packet(self):
        self.history_report["historical_seeds_sha256"]="f"*64
        with self.assertRaisesRegex(ValueError,"historical report seeds digest"):
            self.build()

    def test_historical_blocking_reasons_are_exposed(self):
        self.history_ledger["reviews"][0]["blocking_reasons"]=["PARENT_ORACLE_PENDING"]
        self.history_report["normalized_ledger_sha256"]=module.canonical_sha256(self.history_ledger)
        self.history_report["summary"]["blocked_pending_total"]=1
        report,_=self.build()
        self.assertEqual(report["routes"][0]["historical_cases"][0]["review_blockers"],["PARENT_ORACLE_PENDING"])

    def test_oracle_ledger_decision_changes_are_rejected_even_when_counts_match(self):
        self.oracle_ledger['reviews'][0]['decision']='REJECTED'
        with self.assertRaisesRegex(ValueError,'Oracle report normalized ledger digest is stale'):
            self.build()

    def test_historical_seed_inventory_digest_must_match_packet(self):
        self.history_report['historical_seeds_sha256']='f'*64
        with self.assertRaisesRegex(ValueError,'historical report seeds digest'):
            self.build()

    def test_historical_blocking_reasons_are_exposed(self):
        self.history_ledger['reviews'][0]['blocking_reasons']=['PARENT_ORACLE_PENDING']
        self.history_report['normalized_ledger_sha256']=module.canonical_sha256(self.history_ledger)
        report,_=self.build()
        self.assertEqual(report['routes'][0]['historical_cases'][0]['review_blockers'],['PARENT_ORACLE_PENDING'])

    def test_unmapped_historical_blockers_and_reviewer_attribution_are_exposed(self):
        self.packet["routes"][0]["historical_cases"]=[]
        self.packet["unmapped_historical_cases"]=[{
            "behavior_id":"HIST-001","mapping_state":"UNMAPPED_OR_METHOD_MISMATCH",
            "unmatched_method":"GET","unmatched_path":"/api/unmapped",
            "route_review":"FIXTURE_REQUIRED"
        }]
        self.history_ledger["reviews"][0].update({
            "blocking_reasons":["PARENT_ORACLE_PENDING"],
            "review":{
                "reviewer":"history-reviewer",
                "decision_id":"DEC-HIST-ORPHAN-001",
                "reviewed_at":"2026-11-29T11:00:00+00:00",
                "rationale":"Historical case remains blocked pending parent Oracle approval.",
                "evidence":[{"type":"ROUTE_TRACE","reference":"https://example.test/trace","sha256":"c"*64}]
            }
        })
        self.history_report["normalized_ledger_sha256"]=module.canonical_sha256(self.history_ledger)
        report,markdown=self.build()
        orphan=report["unmapped_historical_cases"][0]
        self.assertEqual(orphan["review_blockers"],["PARENT_ORACLE_PENDING"])
        self.assertEqual(orphan["review_attribution"]["reviewer"],"history-reviewer")
        self.assertEqual(orphan["review_attribution"]["evidence_count"],1)
        self.assertNotIn("example.test",str(report))
        self.assertIn("history-reviewer",markdown)

    def test_unmapped_historical_blocking_reasons_are_exposed(self):
        self.packet["routes"][0]["historical_cases"]=[]
        self.packet["unmapped_historical_cases"]=[{
            "behavior_id":"HIST-001","mapping_state":"UNMAPPED_OR_METHOD_MISMATCH",
            "unmatched_method":"GET","unmatched_path":"/api/unmapped",
            "route_review":"FIXTURE_REQUIRED"
        }]
        self.history_ledger["reviews"][0]["blocking_reasons"]=["PARENT_ORACLE_PENDING"]
        self.history_report["normalized_ledger_sha256"]=module.canonical_sha256(self.history_ledger)
        self.history_report["summary"]["blocked_pending_total"]=1
        self.rebind_packet()
        report,_=self.build()
        self.assertEqual(report["unmapped_historical_cases"][0]["review_blockers"],
                         ["PARENT_ORACLE_PENDING"])

    def test_historical_candidate_ids_must_match_approved_decisions(self):
        self.history_ledger["reviews"][0]["decision"]="APPROVED"
        self.history_report["summary"].update({"pending_total":0,"approved_total":1,"blocked_pending_total":0,"candidate_scenarios":1})
        self.history_report["normalized_ledger_sha256"]=module.canonical_sha256(self.history_ledger)
        self.history_candidate["scenarios"]=[{"behavior_id":"HIST-OTHER","enabled":True}]
        self.history_report["candidate_catalog_sha256"]=module.canonical_sha256(self.history_candidate)
        with self.assertRaisesRegex(ValueError,"candidate IDs do not match"):
            self.build()

if __name__=="__main__":
    unittest.main()
