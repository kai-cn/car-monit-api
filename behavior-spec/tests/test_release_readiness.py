import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
RUNNER = ROOT / "runner"
sys.path.insert(0, str(RUNNER))
SPEC = importlib.util.spec_from_file_location(
    "audit_release_readiness", RUNNER / "audit_release_readiness.py"
)
audit = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(audit)
import live_evidence


class ReleaseReadinessTests(unittest.TestCase):
    def inputs(self):
        return (
            {"source_repository":"kai-cn/car-monit-backend","source_revision":"a"*40,"summary":{
                "contract_routes":87,"java_routes_discovered":484,
                "exact_source_matches":41,"template_shape_matches":0,
                "ambiguous_matches":0,"java_source_not_found":46
            }},
            {"summary":{"service_implementations_found":25,"mapper_xml_statement_matches":23}},
            {"summary":{"routes_total":87,"pending_total":87,"approved_total":0}},
            {"scenarios":[{"behavior_id":f"HIST-{i:03d}"} for i in range(364)]},
            {"reviews":[]},
            {"targets":[{"variant":name,"enabled":False} for name in audit.EXPECTED_TARGETS]},
            {"scenarios":[{
                "behavior_id":"HTTP-001","enabled":True,
                "oracle_record":{"approved":True}
            }]}
        )

    def approved_evidence(self, catalog):
        manifest = {
            "schema_version": "1.0.0",
            "status": "PENDING_REVIEW",
            "created_at": "2026-11-29T02:00:00+00:00",
            "source_revision": "b" * 40,
            "environment_id": "behavior-spec-isolated",
            "approved_catalog_sha256": live_evidence.canonical_sha256(catalog),
            "preflight": {
                "report_sha256":"9"*64,
                "catalog_sha256":live_evidence.canonical_sha256(catalog),
                "target_matrix_sha256":"e"*64,
                "target_matrix_file_sha256":"f"*64,
                "environment_id_sha256":__import__("hashlib").sha256(b"behavior-spec-isolated").hexdigest(),
                "source_revision":"b"*40,"workflow_run_id":12345,"workflow_run_attempt":1
            },
            "enabled_behavior_ids": ["HTTP-001"],
            "workflow": {
                "repository": "kai-cn/car-monit-api",
                "ref": "refs/heads/master",
                "commit_sha": "b" * 40,
                "run_id": 12345,
                "run_attempt": 1,
                "run_url": "https://github.com/kai-cn/car-monit-api/actions/runs/12345"
            },
            "matrix": {
                "scenario_count": 1, "target_count": 2, "pair_count": 2,
                "blocking_count": 0, "completed_matrix_runs": 1,
                "variants": ["java", "python"]
            },
            "files": [
                {"name":"matrix-run.json","relative_path":"matrix-run.json","role":"matrix_run","size_bytes":10,"sha256":"a"*64},
                {"name":"matrix-report.json","relative_path":"matrix-report.json","role":"matrix_report","size_bytes":10,"sha256":"b"*64},
                {"name":"matrix-summary.json","relative_path":"probes/matrix-summary.json","role":"probe_summary","size_bytes":10,"sha256":"e"*64},
                {"name":"matrix-run.json","relative_path":"matrix-run.json","role":"matrix_run","size_bytes":10,"sha256":"a"*64},
                {"name":"matrix-report.json","relative_path":"matrix-report.json","role":"matrix_report","size_bytes":10,"sha256":"b"*64},
                {"name":"matrix-summary.json","relative_path":"probes/matrix-summary.json","role":"probe_summary","size_bytes":10,"sha256":"e"*64},
                {"name":"isolated-preflight-report.json","relative_path":"isolated-preflight-report.json","role":"preflight_report","size_bytes":10,"sha256":"9"*64},
                {"name":"target-matrix.json","relative_path":"target-matrix.json","role":"target_matrix","size_bytes":10,"sha256":"f"*64},
                {"name":"java.json","relative_path":"probes/java.json","role":"target_probe","variant":"java","environment_id":"behavior-spec-isolated","build_ref":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","identity_sha256":"1"*64,"endpoint_count":1,"size_bytes":10,"sha256":"c"*64},
                {"name":"python.json","relative_path":"probes/python.json","role":"target_probe","variant":"python","environment_id":"behavior-spec-isolated","build_ref":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","identity_sha256":"2"*64,"endpoint_count":1,"size_bytes":10,"sha256":"d"*64}
            ]
        }
        manifest["evidence_sha256"] = live_evidence.canonical_sha256(manifest)
        approval = {
            "schema_version": "1.0.0",
            "approved": True,
            "evidence_sha256": manifest["evidence_sha256"],
            "environment_id": "behavior-spec-isolated",
            "reviewer": "maintainer-1",
            "decision_id": "DEC-LIVE-001",
            "approved_at": "2026-11-29T03:00:00+00:00",
            "review_url": "https://github.com/kai-cn/car-monit-api/pull/19#pullrequestreview-123"
        }
        return manifest, approval

    def verified_live_review(self, manifest, approval):
        return {
            "schema_version":"1.0.0",
            "report_id":"car-monit-api.live-evidence-review-verification",
            "status":"VERIFIED",
            "repository":"kai-cn/car-monit-api",
            "pull_number":19,
            "review_id":123,
            "reviewer":approval["reviewer"],
            "reviewer_association":"COLLABORATOR",
            "pull_request_author":"different-author",
            "base_branch":"master",
            "default_branch":"master",
            "pull_request_state":"closed",
            "pull_request_merged":True,
            "review_state":"APPROVED",
            "review_submitted_at":approval["approved_at"],
            "review_commit_sha":"d"*40,
            "pull_request_head_sha":"d"*40,
            "evidence_sha256":manifest["evidence_sha256"],
            "environment_id":manifest["environment_id"],
            "review_url":approval["review_url"],
            "errors":[]
        }

    def test_release_audit_rejects_untrusted_reviewer_association(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, ledger, targets, catalog = self.inputs()
            manifest, approval = self.approved_evidence(catalog)
            verification = self.verified_live_review(manifest,approval)
            verification["reviewer_association"]="CONTRIBUTOR"
            report = audit.build_report(
                route,service,queue,history,ledger,targets,catalog,Path(tmp),manifest,approval,
                live_evidence_review_verification=verification
            )
            self.assertEqual(report["summary"]["completed_live_matrix_runs"],0)
            blocker = next(item for item in report["blockers"] if item["id"]=="LIVE_ISOLATED_MATRIX_EVIDENCE")
            self.assertIn("trusted repository-associated reviewer",blocker["detail"])

    def test_live_evidence_requires_online_github_review_verification(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, ledger, targets, catalog = self.inputs()
            manifest, approval = self.approved_evidence(catalog)
            report = audit.build_report(
                route,service,queue,history,ledger,targets,catalog,Path(tmp),manifest,approval
            )
            self.assertEqual(report["summary"]["completed_live_matrix_runs"],0)
            self.assertIn("LIVE_ISOLATED_MATRIX_EVIDENCE",{item["id"] for item in report["blockers"]})

    def test_workflow_defers_live_approval_lookup_until_default_branch_after_merge(self):
        workflow = (ROOT.parent / ".github" / "workflows" / "behavior-spec.yml").read_text(encoding="utf-8")
        audit_start = workflow.index("      - name: Audit behavior benchmark release readiness")
        audit_end = workflow.index("      - name: Run offline unit tests",audit_start)
        audit_step = workflow[audit_start:audit_end]
        guard = 'if [[ "$GITHUB_REF" == "refs/heads/master" ]]; then'
        self.assertIn(guard,audit_step)
        self.assertLess(audit_step.index(guard),audit_step.index("verify_live_approval_review.py"))
        self.assertIn("Deferring accepted live-evidence verification until the evidence PR is merged into master",audit_step)
        self.assertIn('LIVE_ARGS+=(--live-evidence-manifest "$LIVE_MANIFEST"',audit_step)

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

    def test_unapproved_or_unbound_live_evidence_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, ledger, targets, catalog = self.inputs()
            manifest, approval = self.approved_evidence(catalog)
            approval["approved"] = False
            report = audit.build_report(route,service,queue,history,ledger,targets,catalog,Path(tmp),manifest,approval)
            self.assertEqual(report["summary"]["completed_live_matrix_runs"],0)
            self.assertIn("LIVE_ISOLATED_MATRIX_EVIDENCE",{item["id"] for item in report["blockers"]})
            approval["approved"] = True
            approval["evidence_sha256"] = "f" * 64
            report = audit.build_report(route,service,queue,history,ledger,targets,catalog,Path(tmp),manifest,approval)
            self.assertEqual(report["summary"]["completed_live_matrix_runs"],0)

    def test_only_complete_hash_bound_approval_is_counted(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, ledger, targets, catalog = self.inputs()
            manifest, approval = self.approved_evidence(catalog)
            verification = {
                "schema_version":"1.0.0",
                "report_id":"car-monit-api.live-evidence-review-verification",
                "status":"VERIFIED",
                "errors":[],
                "evidence_sha256":manifest["evidence_sha256"],
                "environment_id":manifest["environment_id"],
                "review_url":approval["review_url"],
                "reviewer":approval["reviewer"],
                "review_state":"APPROVED"
            }
            report = audit.build_report(
                route,service,queue,history,ledger,targets,catalog,Path(tmp),manifest,approval,
                live_evidence_review_verification=verification
            )
            self.assertEqual(report["summary"]["completed_live_matrix_runs"],1)
            self.assertNotIn("LIVE_ISOLATED_MATRIX_EVIDENCE",{item["id"] for item in report["blockers"]})

    def test_tampered_manifest_digest_is_rejected(self):
        manifest, approval = self.approved_evidence(self.inputs()[-1])
        manifest["matrix"]["blocking_count"] = 1
        errors = live_evidence.validate_approval(manifest, approval)
        self.assertTrue(any("canonical evidence manifest" in item for item in errors))

    def test_approval_for_old_catalog_is_not_reused(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, ledger, targets, catalog = self.inputs()
            manifest, approval = self.approved_evidence(catalog)
            catalog["scenarios"][0]["title"] = "Changed after evidence run"
            report = audit.build_report(
                route, service, queue, history, ledger, targets, catalog, Path(tmp), manifest, approval
            )
            self.assertEqual(report["summary"]["completed_live_matrix_runs"], 0)
            blocker = next(item for item in report["blockers"] if item["id"] == "LIVE_ISOLATED_MATRIX_EVIDENCE")
            self.assertIn("approved catalog content", blocker["detail"])

    def source_review_report(self, route_inventory, pending=0, mapped=46, absent=0, status="REVIEWED"):
        return {
            "schema_version": "1.0.0",
            "report_id": "car-monit-api.java-route-source-review-report",
            "status": status,
            "source_repository": "kai-cn/car-monit-backend",
            "source_revision": route_inventory["source_revision"],
            "route_inventory_sha256": live_evidence.canonical_sha256(route_inventory),
            "behavior_catalog_sha256": "b" * 64,
            "summary": {
                "reviews_total": 46,
                "reviews_pending": pending,
                "mapped_to_java_source": mapped,
                "confirmed_not_implemented": absent,
                "source_mapping_gaps_remaining": pending + absent
            },
            "reviews": [],
            "errors": []
        }

    def oracle_approval_report(self, route, service, queue, catalog, source_review):
        return {
            "schema_version":"1.0.0",
            "report_id":"car-monit-api.oracle-approval-report",
            "status":"IN_PROGRESS",
            "source_repository":route["source_repository"],
            "source_revision":route["source_revision"],
            "route_inventory_sha256":live_evidence.canonical_sha256(route),
            "service_trace_sha256":live_evidence.canonical_sha256(service),
            "oracle_queue_sha256":live_evidence.canonical_sha256(queue),
            "behavior_catalog_sha256":live_evidence.canonical_sha256(catalog),
            "source_review_report_sha256":live_evidence.canonical_sha256(source_review),
            "summary":{
                "reviews_total":87,"reviews_pending":87,
                "approved_scenarios":0,"rejected_reviews":0,
                "candidate_scenarios":0
            },
            "errors":[]
        }

    def historical_promotion_report(self, route, service, queue, drafts, seeds, catalog,
                                     source_review, oracle_report, oracle_candidate, ledger,
                                     combined_candidate):
        return {
            "schema_version":"1.0.0",
            "report_id":"car-monit-api.historical-promotion-report",
            "status":"IN_PROGRESS",
            "source_repository":route["source_repository"],
            "source_revision":route["source_revision"],
            "historical_seeds_sha256":live_evidence.canonical_sha256(seeds),
            "historical_drafts_sha256":live_evidence.canonical_sha256(drafts),
            "route_inventory_sha256":live_evidence.canonical_sha256(route),
            "behavior_catalog_sha256":live_evidence.canonical_sha256(catalog),
            "source_review_report_sha256":live_evidence.canonical_sha256(source_review),
            "oracle_approval_report_sha256":live_evidence.canonical_sha256(oracle_report),
            "oracle_candidate_catalog_sha256":live_evidence.canonical_sha256(oracle_candidate),
            "normalized_ledger_sha256":live_evidence.canonical_sha256(ledger),
            "candidate_catalog_sha256":live_evidence.canonical_sha256(combined_candidate),
            "summary":{
                "draft_total":len(drafts["scenarios"]),
                "pending_total":len(drafts["scenarios"]),
                "approved_total":0,
                "rejected_total":0,
                "blocked_pending_total":len(drafts["scenarios"]),
                "candidate_scenarios":len(combined_candidate["scenarios"])
            },
            "errors":[]
        }

    def test_historical_promotion_report_is_bound_to_all_current_artifacts(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, old_ledger, targets, catalog = self.inputs()
            source_review = self.source_review_report(route)
            seeds={"schema_version":"1.0.0","source_case_count":364,"cases":[]}
            normalized_ledger={"schema_version":"1.0.0","reviews":[
                {"review_id":f"HISTORICAL-HIST-{i:03d}","decision":"PENDING"} for i in range(364)
            ]}
            parent={"schema_version":"1.0.0","catalog_id":"parent","scenarios":[
                {"behavior_id":"ROUTE-001","enabled":True}
            ]}
            combined={"schema_version":"1.0.0","catalog_id":"combined","scenarios":list(parent["scenarios"])}
            oracle_report=self.oracle_approval_report(route,service,queue,catalog,source_review)
            oracle_report["summary"]={
                "reviews_total":87,"reviews_pending":86,"approved_scenarios":1,
                "rejected_reviews":0,"candidate_scenarios":1
            }
            oracle_report["candidate_catalog_sha256"]=live_evidence.canonical_sha256(parent)
            oracle_report["status"]="IN_PROGRESS"
            report_data=self.historical_promotion_report(
                route,service,queue,history,seeds,catalog,source_review,
                oracle_report,parent,normalized_ledger,combined
            )
            report=audit.build_report(
                route,service,queue,history,normalized_ledger,targets,catalog,Path(tmp),
                java_route_source_review=source_review,
                behavior_catalog=catalog,
                oracle_approval_report=oracle_report,
                oracle_candidate_catalog=parent,
                historical_seeds=seeds,
                historical_promotion_report=report_data,
                historical_candidate_catalog=combined
            )
            self.assertEqual(report["summary"]["historical_ledger_review_status"],"IN_PROGRESS")
            self.assertEqual(report["summary"]["historical_ledger_pending"],364)
            self.assertEqual(report["summary"]["historical_ledger_approved"],0)
            self.assertNotIn("HISTORICAL_PROMOTION_LEDGER_INVALID",{x["id"] for x in report["blockers"]})

    def test_stale_historical_ledger_report_blocks_release_readiness(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, old_ledger, targets, catalog = self.inputs()
            source_review = self.source_review_report(route)
            seeds={"schema_version":"1.0.0","source_case_count":364,"cases":[]}
            normalized_ledger={"schema_version":"1.0.0","reviews":[]}
            parent={"schema_version":"1.0.0","catalog_id":"parent","scenarios":[]}
            combined=dict(parent)
            oracle_report=self.oracle_approval_report(route,service,queue,catalog,source_review)
            oracle_report["candidate_catalog_sha256"]=live_evidence.canonical_sha256(parent)
            oracle_report["summary"]={
                "reviews_total":87,"reviews_pending":87,"approved_scenarios":0,
                "rejected_reviews":0,"candidate_scenarios":0
            }
            report_data=self.historical_promotion_report(
                route,service,queue,history,seeds,catalog,source_review,
                oracle_report,parent,normalized_ledger,combined
            )
            report_data["historical_drafts_sha256"]="f"*64
            report=audit.build_report(
                route,service,queue,history,normalized_ledger,targets,catalog,Path(tmp),
                java_route_source_review=source_review,behavior_catalog=catalog,
                oracle_approval_report=oracle_report,oracle_candidate_catalog=parent,
                historical_seeds=seeds,historical_promotion_report=report_data,
                historical_candidate_catalog=combined
            )
            self.assertEqual(report["summary"]["historical_ledger_review_status"],"INVALID")
            self.assertIn("HISTORICAL_PROMOTION_LEDGER_INVALID",{x["id"] for x in report["blockers"]})
            self.assertEqual(report["summary"]["historical_drafts_pending"],364)

    def test_raw_historical_approval_entries_do_not_clear_gate_without_promotion_report(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, ledger, targets, catalog = self.inputs()
            ledger = {"reviews":[
                {"behavior_id":f"HIST-{i:03d}","decision":"APPROVED"}
                for i in range(364)
            ]}
            report = audit.build_report(
                route,service,queue,history,ledger,targets,catalog,Path(tmp)
            )
            self.assertEqual(report["summary"]["historical_drafts_pending"],364)
            self.assertEqual(report["summary"]["historical_ledger_approved"],0)
            self.assertEqual(report["summary"]["historical_ledger_review_status"],"NOT_STARTED")
            self.assertIn(
                "HISTORICAL_CASE_PROMOTION",
                {item["id"] for item in report["blockers"]}
            )

    def test_oracle_ledger_report_is_bound_to_current_review_inputs(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, ledger, targets, catalog = self.inputs()
            source_review = self.source_review_report(route)
            oracle_report = self.oracle_approval_report(route,service,queue,catalog,source_review)
            candidate = {"schema_version":"1.0.0","catalog_id":"candidate","scenarios":[]}
            oracle_report["candidate_catalog_sha256"] = live_evidence.canonical_sha256(candidate)
            report = audit.build_report(
                route,service,queue,history,ledger,targets,catalog,Path(tmp),
                java_route_source_review=source_review,
                behavior_catalog=catalog,
                oracle_approval_report=oracle_report,
                oracle_candidate_catalog=candidate
            )
            self.assertEqual(report["summary"]["oracle_ledger_review_status"],"IN_PROGRESS")
            self.assertEqual(report["summary"]["oracle_ledger_reviews_pending"],87)
            self.assertEqual(report["summary"]["oracle_reviews_pending"],87)
            self.assertNotIn("ORACLE_APPROVAL_LEDGER_INVALID",{item["id"] for item in report["blockers"]})

    def test_exactly_activated_oracle_candidate_is_counted(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, ledger, targets, catalog = self.inputs()
            scenario = {
                "behavior_id":"ROUTE-001","enabled":True,
                "oracle_record":{"approved":True}
            }
            candidate = {
                "schema_version":"1.0.0","catalog_id":"candidate",
                "scenarios":[scenario]
            }
            catalog["scenarios"] = [scenario]
            source_review = self.source_review_report(route)
            oracle_report = self.oracle_approval_report(route,service,queue,catalog,source_review)
            oracle_report["summary"] = {
                "reviews_total":87,"reviews_pending":86,
                "approved_scenarios":1,"rejected_reviews":0,"candidate_scenarios":1
            }
            oracle_report["status"] = "IN_PROGRESS"
            oracle_report["candidate_catalog_sha256"] = live_evidence.canonical_sha256(candidate)
            report = audit.build_report(
                route,service,queue,history,ledger,targets,catalog,Path(tmp),
                java_route_source_review=source_review,
                behavior_catalog=catalog,
                oracle_approval_report=oracle_report,
                oracle_candidate_catalog=candidate
            )
            self.assertEqual(report["summary"]["oracle_reviews_pending"],86)
            self.assertNotIn(
                "APPROVED_CATALOG_ORACLE_BINDING",
                {item["id"] for item in report["blockers"]}
            )

    def test_approved_oracle_candidate_must_be_activated_exactly_before_counting(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, ledger, targets, catalog = self.inputs()
            candidate_scenario = {
                "behavior_id":"ROUTE-001","enabled":True,
                "oracle_record":{"approved":True}
            }
            candidate = {
                "schema_version":"1.0.0","catalog_id":"candidate",
                "scenarios":[candidate_scenario]
            }
            catalog["scenarios"] = [{
                "behavior_id":"ROUTE-001","enabled":True,
                "oracle_record":{"approved":True},
                "assertions":{"status":200}
            }]
            source_review = self.source_review_report(route)
            oracle_report = self.oracle_approval_report(route,service,queue,catalog,source_review)
            oracle_report["summary"] = {
                "reviews_total":87,"reviews_pending":86,
                "approved_scenarios":1,"rejected_reviews":0,"candidate_scenarios":1
            }
            oracle_report["status"] = "IN_PROGRESS"
            oracle_report["candidate_catalog_sha256"] = live_evidence.canonical_sha256(candidate)
            report = audit.build_report(
                route,service,queue,history,ledger,targets,catalog,Path(tmp),
                java_route_source_review=source_review,
                behavior_catalog=catalog,
                oracle_approval_report=oracle_report,
                oracle_candidate_catalog=candidate
            )
            self.assertEqual(report["summary"]["oracle_reviews_pending"],87)
            self.assertIn(
                "APPROVED_CATALOG_ORACLE_BINDING",
                {item["id"] for item in report["blockers"]}
            )

    def test_stale_oracle_ledger_report_blocks_readiness(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, ledger, targets, catalog = self.inputs()
            source_review = self.source_review_report(route)
            oracle_report = self.oracle_approval_report(route,service,queue,catalog,source_review)
            oracle_report["service_trace_sha256"] = "f"*64
            report = audit.build_report(
                route,service,queue,history,ledger,targets,catalog,Path(tmp),
                java_route_source_review=source_review,
                behavior_catalog=catalog,
                oracle_approval_report=oracle_report
            )
            self.assertEqual(report["summary"]["oracle_ledger_review_status"],"INVALID")
            self.assertIn("ORACLE_APPROVAL_LEDGER_INVALID",{item["id"] for item in report["blockers"]})

    def test_completed_java_source_review_clears_only_source_mapping_blocker(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, ledger, targets, catalog = self.inputs()
            source_review = self.source_review_report(route)
            report = audit.build_report(
                route, service, queue, history, ledger, targets, catalog, Path(tmp),
                java_route_source_review=source_review
            )
            self.assertEqual(report["summary"]["java_route_source_gaps"], 0)
            self.assertEqual(report["summary"]["java_route_source_reviews_pending"], 0)
            self.assertNotIn("JAVA_ROUTE_SOURCE_REVIEW", {item["id"] for item in report["blockers"]})
            self.assertEqual(report["readiness"], "NOT_READY")

    def test_confirmed_missing_java_routes_remain_release_blockers(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, ledger, targets, catalog = self.inputs()
            source_review = self.source_review_report(
                route, pending=0, mapped=45, absent=1, status="REVIEWED_WITH_IMPLEMENTATION_GAPS"
            )
            report = audit.build_report(
                route, service, queue, history, ledger, targets, catalog, Path(tmp),
                java_route_source_review=source_review
            )
            self.assertEqual(report["summary"]["java_routes_confirmed_absent"], 1)
            self.assertIn("JAVA_ROUTE_CONFIRMED_ABSENT", {item["id"] for item in report["blockers"]})

    def test_stale_java_source_review_report_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            route, service, queue, history, ledger, targets, catalog = self.inputs()
            source_review = self.source_review_report(route)
            source_review["route_inventory_sha256"] = "f" * 64
            report = audit.build_report(
                route, service, queue, history, ledger, targets, catalog, Path(tmp),
                java_route_source_review=source_review
            )
            self.assertEqual(report["summary"]["java_route_source_review_status"], "INVALID")
            self.assertEqual(report["summary"]["java_route_source_gaps"], 46)
            self.assertIn("JAVA_ROUTE_SOURCE_REVIEW_LEDGER_INVALID", {item["id"] for item in report["blockers"]})

    def test_raw_approved_ledger_entries_do_not_reduce_pending_counts_without_report(self):
    def test_unbound_historical_decisions_do_not_reduce_pending_counts(self):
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
            self.assertEqual(report["summary"]["historical_drafts_pending"],364)
            self.assertEqual(report["summary"]["historical_ledger_approved"],0)
            self.assertEqual(report["summary"]["historical_ledger_review_status"],"NOT_STARTED")
            self.assertEqual(report["summary"]["oracle_reviews_pending"],87)


if __name__ == "__main__":
    unittest.main()
