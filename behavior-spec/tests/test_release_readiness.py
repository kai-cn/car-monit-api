import importlib.util
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
SPEC = importlib.util.spec_from_file_location(
    "audit_release_readiness", ROOT / "runner" / "audit_release_readiness.py"
)
audit = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(audit)


class ReleaseReadinessTests(unittest.TestCase):
    def inputs(self):
        return (
            {"source_revision":"a"*40,"summary":{
                "contract_routes":87,"java_routes_discovered":484,
                "exact_source_matches":41,"template_shape_matches":0,
                "ambiguous_matches":0,"java_source_not_found":46
            }},
            {"summary":{"service_implementations_found":25,"mapper_xml_statement_matches":23}},
            {"summary":{"routes_total":87,"pending_total":87,"approved_total":0}},
            {"scenarios":[{"behavior_id":f"HIST-{i:03d}"} for i in range(364)]},
            {"reviews":[]},
            {"targets":[{"variant":name,"enabled":False} for name in audit.EXPECTED_TARGETS]},
            {"scenarios":[]}
        )

    def test_offline_success_never_means_release_ready(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, ledger, targets, catalog = self.inputs()
            report = audit.build_report(route,service,queue,history,ledger,targets,catalog,Path(tmp))
            self.assertEqual(report["readiness"],"NOT_READY")
            self.assertEqual(report["summary"]["java_route_source_gaps"],46)
            self.assertEqual(report["summary"]["oracle_reviews_pending"],87)
            self.assertEqual(report["summary"]["historical_drafts_pending"],364)
            self.assertEqual(report["summary"]["enabled_targets"],0)
            self.assertEqual(report["summary"]["completed_live_matrix_runs"],0)
            blocker_ids={item["id"] for item in report["blockers"]}
            self.assertIn("JAVA_ROUTE_SOURCE_REVIEW",blocker_ids)
            self.assertIn("ORACLE_APPROVAL",blocker_ids)
            self.assertIn("HISTORICAL_CASE_PROMOTION",blocker_ids)
            self.assertIn("TARGET_ENVIRONMENTS",blocker_ids)
            self.assertIn("LIVE_ISOLATED_MATRIX_EVIDENCE",blocker_ids)

    def test_unapproved_live_evidence_does_not_clear_live_gate(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, ledger, targets, catalog = self.inputs()
            live={"completed_matrix_runs":10,"approved":False}
            report=audit.build_report(route,service,queue,history,ledger,targets,catalog,Path(tmp),live)
            self.assertEqual(report["summary"]["completed_live_matrix_runs"],0)
            self.assertIn("LIVE_ISOLATED_MATRIX_EVIDENCE",{item["id"] for item in report["blockers"]})

    def test_only_complete_approved_live_evidence_is_counted(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, ledger, targets, catalog = self.inputs()
            live={
                "completed_matrix_runs":2,"approved":True,
                "environment_id":"behavior-spec-isolated",
                "reviewer":"maintainer","decision_id":"DEC-LIVE-001",
                "artifact_sha256":"a"*64
            }
            report=audit.build_report(route,service,queue,history,ledger,targets,catalog,Path(tmp),live)
            self.assertEqual(report["summary"]["completed_live_matrix_runs"],2)
            self.assertNotIn("LIVE_ISOLATED_MATRIX_EVIDENCE",{item["id"] for item in report["blockers"]})


    def test_approved_ledgers_reduce_pending_counts(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, ledger, targets, catalog = self.inputs()
            ledger["reviews"] = [
                {"behavior_id":"HIST-001","decision":"APPROVED"},
                {"behavior_id":"HIST-002","decision":"APPROVED"}
            ]
            catalog["scenarios"] = [{
                "behavior_id":"ROUTE-001","enabled":True,
                "oracle_record":{"approved":True}
            }]
            report=audit.build_report(route,service,queue,history,ledger,targets,catalog,Path(tmp))
            self.assertEqual(report["summary"]["historical_drafts_pending"],362)
            self.assertEqual(report["summary"]["oracle_reviews_pending"],86)


if __name__ == "__main__":
    unittest.main()
