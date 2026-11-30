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
    "manage_oracle_approval_ledger", RUNNER / "manage_oracle_approval_ledger.py"
)
manager = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(manager)


class OracleApprovalLedgerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.repo = Path(self.temp.name)
        (self.repo / "behavior-spec" / "fixtures").mkdir(parents=True)
        (self.repo / "behavior-spec" / "decisions").mkdir(parents=True)
        self.compare_file = self.repo / "behavior-spec" / "runner" / "behavior_compare.py"
        with patch.object(manager.behavior_compare, "__file__", str(self.compare_file)):
            self.inventory, self.trace, self.queue, self.catalog, self.source_report = self.inputs()
            self.template = manager.build_ledger_template(
                self.inventory, self.trace, self.queue, self.catalog, self.source_report
            )

    def tearDown(self):
        self.temp.cleanup()

    def inputs(self, source_status="EXACT_SOURCE_MATCH", source_review_status=None):
        route = {
            "method": "GET", "path": "/api/test/ready",
            "source_match_status": source_status,
            "java_sources": [{
                "method": "GET", "path": "/api/test/ready",
                "source_file": "ruoyi-admin/src/main/java/com/example/ReadyController.java",
                "package": "com.example", "controller": "ReadyController",
                "method_name": "ready", "source_line": 20,
                "mapping_annotation": "GetMapping",
            }] if source_status == "EXACT_SOURCE_MATCH" else []
        }
        revision = "a" * 40
        inventory = {
            "schema_version": "1.0.0",
            "source_repository": "kai-cn/car-monit-backend",
            "source_revision": revision,
            "routes": [route],
            "java_routes": route["java_sources"],
        }
        trace = {
            "schema_version": "1.0.0",
            "source_repository": inventory["source_repository"],
            "source_revision": revision,
            "routes": [{"method":"GET","path":"/api/test/ready","source_match_status":source_status,"java_sources":[]}],
        }
        queue = {
            "schema_version": "1.0.0",
            "queue_id": "car-monit-api.behavior-oracle-review-queue",
            "source_repository": inventory["source_repository"],
            "source_revision": revision,
            "oracle_review_queue": [{
                "review_id":"ORACLE-REVIEW-001","method":"GET","path":"/api/test/ready",
                "source_match_status":source_status,"review_status":"PENDING",
                "approval_blockers":[]
            }],
        }
        catalog = {
            "schema_version": "1.1.0",
            "catalog_id": "car-monit-api.behavior",
            "source_contract": "contracts/endpoints.golden.json",
            "scenarios": [{
                "behavior_id":"ROUTE-001","domain":"test","title":"GET /api/test/ready",
                "description":"Route inventory only; Oracle has not been approved.",
                "method":"GET","path":"/api/test/ready","risk":"low","source":"UNRESOLVED",
                "assertions":{"status":None,"body_mode":"observe"},
                "comparison":{"mode":"observe","ignore_json_paths":[]},
                "enabled":False,"disabled_reason":"Awaiting behavior Oracle review."
            }]
        }
        source_reviews = []
        if source_status != "EXACT_SOURCE_MATCH":
            source_reviews.append({
                "review_id":"JAVA-SOURCE-ROUTE-001","behavior_id":"ROUTE-001",
                "method":"GET","path":"/api/test/ready",
                "source_match_status":source_status,
                "review_status":source_review_status or "PENDING",
            })
        source_report = {
            "schema_version":"1.0.0",
            "report_id":"car-monit-api.java-route-source-review-report",
            "source_repository":inventory["source_repository"],
            "source_revision":revision,
            "route_inventory_sha256":manager.canonical_sha256(inventory),
            "behavior_catalog_sha256":manager.canonical_sha256(catalog),
            "status":"REVIEWED" if not source_reviews or all(x["review_status"] != "PENDING" for x in source_reviews) else "IN_PROGRESS",
            "summary":{
                "reviews_total":len(source_reviews),
                "reviews_pending":sum(x["review_status"]=="PENDING" for x in source_reviews),
                "mapped_to_java_source":sum(x["review_status"]=="MAPPED_TO_JAVA_SOURCE" for x in source_reviews),
                "confirmed_not_implemented":sum(x["review_status"]=="CONFIRMED_NOT_IMPLEMENTED" for x in source_reviews),
                "source_mapping_gaps_remaining":sum(x["review_status"] in {"PENDING","CONFIRMED_NOT_IMPLEMENTED"} for x in source_reviews)
            },
            "reviews":source_reviews,"errors":[]
        }
        if source_reviews:
            if source_report["summary"]["reviews_pending"]:
                source_report["status"]="IN_PROGRESS"
            elif source_report["summary"]["confirmed_not_implemented"]:
                source_report["status"]="REVIEWED_WITH_IMPLEMENTATION_GAPS"
            else:
                source_report["status"]="REVIEWED"
        return inventory, trace, queue, catalog, source_report

    def approved_entry(self):
        fixture = {
            "schema_version":"1.0.0",
            "fixture_id":"fixture-test-v1",
            "environment":"isolated-unit-test",
            "systems":["http"],
            "namespace":"behavior-spec-oracle-unit-test",
            "setup":None,"teardown":None,
            "replay_safe":True,"concurrency_safe":True,
            "contains_production_data":False,
            "owner":"behavior-spec-tests",
            "notes":"Synthetic HTTP-only fixture used exclusively by the offline Oracle ledger unit test."
        }
        fixture_path = self.repo / "behavior-spec" / "fixtures" / "fixture-test.json"
        fixture_path.write_text(json.dumps(fixture), encoding="utf-8")
        decision_id = "DEC-ORACLE-TEST-001"
        decision_path = self.repo / "behavior-spec" / "decisions" / (decision_id + ".md")
        decision_path.write_text(
            "# Oracle decision\n\nApproved a fixed HTTP health response for the synthetic unit-test service.\n",
            encoding="utf-8"
        )
        approved_at = "2026-11-28T10:00:00+00:00"
        evidence = [{
            "type":"FIXED_EXPECTATION",
            "reference":"https://github.com/kai-cn/car-monit-api/blob/master/docs/test-oracle.md",
            "sha256":"b"*64,
            "note":"Reviewed the repository-owned fixed expectation and confirmed its relevance to this route."
        }]
        scenario = {
            "behavior_id":"ROUTE-001",
            "domain":"test",
            "title":"GET /api/test/ready",
            "description":"Approved synthetic readiness contract used only to exercise the Oracle ledger validator.",
            "method":"GET",
            "path":"/api/test/ready",
            "risk":"low",
            "source":"FIXED_EXPECTATION",
            "assertions":{"status":200,"body_mode":"empty"},
            "comparison":{"mode":"exact","ignore_json_paths":[]},
            "enabled":True,
            "repeat":3,
            "path_params":{},
            "query":{},
            "headers":{},
            "fixture_ref":"behavior-spec/fixtures/fixture-test.json",
            "oracle_record":{
                "behavior_id":"ROUTE-001",
                "source":"FIXED_EXPECTATION",
                "approved":True,
                "fixture_id":"fixture-test-v1",
                "reviewer":"reviewer-1",
                "decision_id":decision_id,
                "approved_at":approved_at,
                "evidence":[item["reference"] for item in evidence],
            }
        }
        approval = {
            "reviewer":"reviewer-1",
            "decision_id":decision_id,
            "approved_at":approved_at,
            "rationale":"Reviewed the fixed HTTP response contract, synthetic fixture isolation and the decision record before approval.",
            "evidence":evidence,
        }
        entry = dict(self.template["reviews"][0])
        entry.update({"decision":"APPROVED","scenario":scenario,"approval":approval})
        return entry

    def validate(self, ledger=None, template=None, source_report=None):
        ledger = ledger or self.template
        template = template or self.template
        source_report = source_report or self.source_report
        with patch.object(manager.behavior_compare, "__file__", str(self.compare_file)):
            return manager.validate_ledger(ledger, template, source_report, self.repo)

    def test_default_ledger_remains_pending_and_emits_empty_candidate(self):
        candidate, report, errors = self.validate()
        self.assertEqual(errors, [])
        self.assertEqual(report["status"],"IN_PROGRESS")
        self.assertEqual(report["summary"]["reviews_total"],1)
        self.assertEqual(report["summary"]["reviews_pending"],1)
        self.assertEqual(candidate["scenarios"],[])

    def test_only_complete_approved_oracle_and_fixture_produce_candidate(self):
        ledger = dict(self.template)
        ledger["reviews"] = [self.approved_entry()]
        candidate, report, errors = self.validate(ledger)
        self.assertEqual(errors,[])
        self.assertEqual(report["status"],"ALL_REVIEWED")
        self.assertEqual(report["summary"]["approved_scenarios"],1)
        self.assertEqual(len(candidate["scenarios"]),1)
        self.assertTrue(candidate["scenarios"][0]["enabled"])

    def test_rejects_stale_source_or_catalog_binding(self):
        ledger = dict(self.template)
        ledger["behavior_catalog_sha256"] = "f"*64
        candidate, report, errors = self.validate(ledger)
        self.assertEqual(report["status"],"INVALID")
        self.assertEqual(candidate["scenarios"],[])
        self.assertTrue(any("behavior_catalog_sha256" in item for item in errors))

    def test_java_observed_oracle_requires_approved_source_mapping(self):
        inventory, trace, queue, catalog, source_report = self.inputs(
            "TEMPLATE_MATCH_PARAMETER_NAMES_DIFFER","PENDING"
        )
        template = manager.build_ledger_template(inventory,trace,queue,catalog,source_report)
        ledger = dict(template)
        entry = self.approved_entry()
        entry["source_match_status"] = "TEMPLATE_MATCH_PARAMETER_NAMES_DIFFER"
        entry["source_review_status"] = "PENDING"
        entry["scenario"]["source"] = "JAVA_OBSERVED"
        entry["scenario"]["oracle_record"]["source"] = "JAVA_OBSERVED"
        ledger["reviews"] = [entry]
        candidate, report, errors = self.validate(ledger,template,source_report)
        self.assertEqual(report["status"],"INVALID")
        self.assertTrue(any("requires an approved Java route source mapping" in item for item in errors))

    def test_template_rejects_stale_or_inconsistent_source_review_report(self):
        inventory, trace, queue, catalog, source_report = self.inputs(
            "TEMPLATE_MATCH_PARAMETER_NAMES_DIFFER","PENDING"
        )
        source_report["summary"]["reviews_pending"] = 0
        with self.assertRaisesRegex(ValueError, "counters are inconsistent"):
            manager.build_ledger_template(inventory,trace,queue,catalog,source_report)

        inventory, trace, queue, catalog, source_report = self.inputs()
        source_report["source_repository"] = "other/backend"
        with self.assertRaisesRegex(ValueError, "source review report is invalid"):
            manager.build_ledger_template(inventory,trace,queue,catalog,source_report)

    def test_template_rejects_mismatched_service_trace_route_status(self):
        inventory, trace, queue, catalog, source_report = self.inputs()
        trace["routes"][0]["source_match_status"] = "JAVA_SOURCE_NOT_FOUND"
        with self.assertRaisesRegex(ValueError, "service trace source status differs"):
            manager.build_ledger_template(inventory,trace,queue,catalog,source_report)

    def test_rejected_oracle_is_not_promoted(self):
        ledger = dict(self.template)
        entry = dict(self.template["reviews"][0])
        entry.update({
            "decision":"REJECTED",
            "scenario":None,
            "approval":{
                "reviewer":"reviewer-1",
                "decision_id":"DEC-ORACLE-TEST-002",
                "approved_at":"2026-11-28T10:00:00+00:00"
            },
            "rejection_reason":"The proposed expected result is not supported by an authoritative contract."
        })
        ledger["reviews"] = [entry]
        candidate, report, errors = self.validate(ledger)
        self.assertEqual(errors,[])
        self.assertEqual(report["status"],"REVIEWED_WITH_REJECTIONS")
        self.assertEqual(candidate["scenarios"],[])

    def test_incomplete_approval_never_yields_a_candidate(self):
        ledger = dict(self.template)
        entry = self.approved_entry()
        entry["approval"]["evidence"] = []
        ledger["reviews"] = [entry]
        candidate, report, errors = self.validate(ledger)
        self.assertEqual(report["status"],"INVALID")
        self.assertEqual(candidate["scenarios"],[])
        self.assertTrue(any("evidence must contain" in item for item in errors))

    def test_missing_ledger_entries_are_blocked(self):
        ledger = dict(self.template)
        ledger["reviews"] = []
        candidate, report, errors = self.validate(ledger)
        self.assertEqual(report["status"],"INVALID")
        self.assertEqual(candidate["scenarios"],[])
        self.assertTrue(any("missing 1 required" in item for item in errors))


if __name__ == "__main__":
    unittest.main()
