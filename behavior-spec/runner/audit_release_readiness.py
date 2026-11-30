#!/usr/bin/env python3
"""汇总行为基准的真实交付门槛，阻止把离线框架通过误报为业务验证完成。"""
from __future__ import annotations

import argparse
import importlib.util
import json
import sys
from pathlib import Path
from typing import Any

LIVE_SPEC = importlib.util.spec_from_file_location(
    "live_evidence", Path(__file__).resolve().parent / "live_evidence.py"
)
if LIVE_SPEC is None or LIVE_SPEC.loader is None:
    raise RuntimeError("cannot load live evidence validation module")
live_evidence_utils = importlib.util.module_from_spec(LIVE_SPEC)
LIVE_SPEC.loader.exec_module(live_evidence_utils)

SUPPORTED_LIFECYCLE_SYSTEMS = [
    "gaussdb", "postgresql", "mysql", "redis", "elasticsearch", "kafka"
]
EXPECTED_TARGETS = ["java", "python", "go", "cpp", "rust", "kotlin", "csharp"]


def load_json(path: str) -> Any:
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"cannot read readiness input {path}: {type(exc).__name__}") from None


def build_report(route_inventory: dict[str, Any], service_trace: dict[str, Any],
                 review_queue: dict[str, Any], historical_drafts: dict[str, Any],
                 historical_ledger: dict[str, Any], target_matrix: dict[str, Any],
                 approved_catalog: dict[str, Any], collector_root: Path,
                 live_evidence_manifest: dict[str, Any] | None = None,
                 live_evidence_approval: dict[str, Any] | None = None,
                 java_route_source_review: dict[str, Any] | None = None,
                 behavior_catalog: dict[str, Any] | None = None,
                 oracle_approval_report: dict[str, Any] | None = None,
                 oracle_candidate_catalog: dict[str, Any] | None = None,
                 historical_seeds: dict[str, Any] | None = None,
                 historical_promotion_report: dict[str, Any] | None = None,
                 historical_candidate_catalog: dict[str, Any] | None = None,
                 live_evidence_review_verification: dict[str, Any] | None = None) -> dict[str, Any]:
    route_summary = route_inventory.get("summary", {})
    service_summary = service_trace.get("summary", {})
    review_summary = review_queue.get("summary", {})
    targets = target_matrix.get("targets", [])
    enabled_targets = [
        item.get("variant") for item in targets
        if isinstance(item, dict) and item.get("enabled") is True
    ]
    enabled_scenarios = [
        item.get("behavior_id") for item in approved_catalog.get("scenarios", [])
        if isinstance(item, dict) and item.get("enabled") is True
    ]
    collector_manifests = {
        target: len(list((collector_root / target).glob("*.json")))
        for target in EXPECTED_TARGETS
    }

    evidence_errors: list[str] = []
    live_runs = 0
    if live_evidence_manifest is not None or live_evidence_approval is not None:
        evidence_errors = live_evidence_utils.validate_approval(
            live_evidence_manifest, live_evidence_approval
        )
        verification = live_evidence_review_verification
        if not isinstance(verification, dict):
            evidence_errors.append("GitHub live evidence review verification is required")
        else:
            if verification.get("schema_version") != "1.0.0" or verification.get("report_id") != "car-monit-api.live-evidence-review-verification":
                evidence_errors.append("GitHub live evidence review verification identity is invalid")
            if verification.get("status") != "VERIFIED" or verification.get("errors") not in ([], None):
                evidence_errors.append("GitHub live evidence review is not verified")
            manifest_digest = live_evidence_manifest.get("evidence_sha256") if isinstance(live_evidence_manifest, dict) else None
            environment_id = live_evidence_manifest.get("environment_id") if isinstance(live_evidence_manifest, dict) else None
            approval_url = live_evidence_approval.get("review_url") if isinstance(live_evidence_approval, dict) else None
            approval_reviewer = live_evidence_approval.get("reviewer") if isinstance(live_evidence_approval, dict) else None
            if verification.get("evidence_sha256") != manifest_digest:
                evidence_errors.append("GitHub review verification does not match live evidence digest")
            if verification.get("environment_id") != environment_id:
                evidence_errors.append("GitHub review verification does not match evidence environment")
            if verification.get("review_url") != approval_url:
                evidence_errors.append("GitHub review verification does not match approval review URL")
            if verification.get("reviewer") != approval_reviewer:
                evidence_errors.append("GitHub review verification does not match approval reviewer")
            if verification.get("reviewer_association") not in {"OWNER", "MEMBER", "COLLABORATOR"}:
                evidence_errors.append("GitHub review verification does not confirm a trusted repository-associated reviewer")
            if verification.get("review_state") != "APPROVED":
                evidence_errors.append("GitHub review verification does not confirm APPROVED state")
        expected_catalog_digest = live_evidence_utils.canonical_sha256(approved_catalog)
        expected_behavior_ids = sorted(
            item.get("behavior_id") for item in approved_catalog.get("scenarios", [])
            if isinstance(item, dict) and item.get("enabled") is True
        )
        if isinstance(live_evidence_manifest, dict):
            if live_evidence_manifest.get("approved_catalog_sha256") != expected_catalog_digest:
                evidence_errors.append("approved catalog content does not match the live evidence manifest")
            if live_evidence_manifest.get("enabled_behavior_ids") != expected_behavior_ids:
                evidence_errors.append("enabled behavior IDs do not match the current approved catalog")
        if not evidence_errors:
            live_runs = 1

    oracle_ledger_errors: list[str] = []
    oracle_ledger_status = "NOT_STARTED"
    if oracle_approval_report is None:
        oracle_ledger_errors.append("Oracle approval report is missing")
    oracle_ledger_summary: dict[str, int] = {
        "reviews_total": 0, "reviews_pending": 0,
        "approved_scenarios": 0, "rejected_reviews": 0,
    }
    if oracle_approval_report is not None:
        if not isinstance(oracle_approval_report, dict):
            oracle_ledger_errors.append("Oracle approval report must be an object")
        else:
            if oracle_approval_report.get("schema_version") != "1.0.0":
                oracle_ledger_errors.append("Oracle approval report schema is invalid")
            if oracle_approval_report.get("report_id") != "car-monit-api.oracle-approval-report":
                oracle_ledger_errors.append("Oracle approval report ID is invalid")
            if oracle_approval_report.get("source_repository") != route_inventory.get("source_repository"):
                oracle_ledger_errors.append("Oracle approval report source repository is invalid")
            if oracle_approval_report.get("source_revision") != route_inventory.get("source_revision"):
                oracle_ledger_errors.append("Oracle approval report source revision is stale")
            expected_digests = {
                "route_inventory_sha256": live_evidence_utils.canonical_sha256(route_inventory),
                "service_trace_sha256": live_evidence_utils.canonical_sha256(service_trace),
                "oracle_queue_sha256": live_evidence_utils.canonical_sha256(review_queue),
            }
            if behavior_catalog is not None:
                expected_digests["behavior_catalog_sha256"] = live_evidence_utils.canonical_sha256(behavior_catalog)
            if oracle_candidate_catalog is not None:
                expected_digests["candidate_catalog_sha256"] = live_evidence_utils.canonical_sha256(oracle_candidate_catalog)
                candidate_scenarios = oracle_candidate_catalog.get("scenarios")
                if not isinstance(candidate_scenarios, list):
                    oracle_ledger_errors.append("Oracle candidate catalog scenarios must be an array")
                elif any(not isinstance(item, dict) or item.get("enabled") is not True for item in candidate_scenarios):
                    oracle_ledger_errors.append("Oracle candidate catalog may contain only enabled validated scenarios")
            if java_route_source_review is not None:
                expected_digests["source_review_report_sha256"] = live_evidence_utils.canonical_sha256(java_route_source_review)
            for field, expected_digest in expected_digests.items():
                if oracle_approval_report.get(field) != expected_digest:
                    oracle_ledger_errors.append(f"Oracle approval report {field} does not match current input")
            raw_summary = oracle_approval_report.get("summary")
            if not isinstance(raw_summary, dict):
                oracle_ledger_errors.append("Oracle approval report summary is missing")
            else:
                for field in (
                    "reviews_total", "reviews_pending", "approved_scenarios",
                    "rejected_reviews", "candidate_scenarios",
                ):
                    value = raw_summary.get(field)
                    if not isinstance(value, int) or isinstance(value, bool) or value < 0:
                        oracle_ledger_errors.append(f"Oracle approval report summary.{field} is invalid")
                if not oracle_ledger_errors:
                    oracle_ledger_summary = {
                        field: raw_summary[field]
                        for field in ("reviews_total", "reviews_pending", "approved_scenarios", "rejected_reviews")
                    }
                    expected_total = route_summary.get("contract_routes", review_summary.get("routes_total", 0))
                    if raw_summary["reviews_total"] != expected_total:
                        oracle_ledger_errors.append("Oracle approval report review total does not match route inventory")
                    if raw_summary["reviews_pending"] + raw_summary["approved_scenarios"] + raw_summary["rejected_reviews"] != raw_summary["reviews_total"]:
                        oracle_ledger_errors.append("Oracle approval report counters are inconsistent")
                    if raw_summary["candidate_scenarios"] != raw_summary["approved_scenarios"]:
                        oracle_ledger_errors.append("Oracle approval candidate count does not match approved decision count")
                    expected_status = (
                        "IN_PROGRESS" if raw_summary["reviews_pending"] else
                        "REVIEWED_WITH_REJECTIONS" if raw_summary["rejected_reviews"] else
                        "ALL_REVIEWED"
                    )
                    if oracle_approval_report.get("status") != expected_status:
                        oracle_ledger_errors.append("Oracle approval report status does not match summary")
            if oracle_approval_report.get("errors") not in ([], None):
                oracle_ledger_errors.append("Oracle approval report contains validation errors")
            if not oracle_ledger_errors:
                oracle_ledger_status = oracle_approval_report["status"]
            else:
                oracle_ledger_status = "INVALID"

    blockers = []
    base_source_gaps = (
        route_summary.get("java_source_not_found", 0)
        + route_summary.get("ambiguous_matches", 0)
        + route_summary.get("template_shape_matches", 0)
    )
    source_review_pending = base_source_gaps
    source_confirmed_absent = 0
    source_review_status = "NOT_STARTED"
    source_review_errors: list[str] = []
    source_gaps = base_source_gaps
    if java_route_source_review is not None:
        source_review_summary = (
            java_route_source_review.get("summary", {})
            if isinstance(java_route_source_review, dict) else {}
        )
        if not isinstance(java_route_source_review, dict):
            source_review_errors.append("Java route source review report must be an object")
        elif not isinstance(source_review_summary, dict):
            source_review_errors.append("Java route source review report summary must be an object")
            source_review_summary = {}
        else:
            if java_route_source_review.get("schema_version") != "1.0.0":
                source_review_errors.append("Java route source review report schema is invalid")
            if java_route_source_review.get("report_id") != "car-monit-api.java-route-source-review-report":
                source_review_errors.append("Java route source review report ID is invalid")
            if java_route_source_review.get("source_revision") != route_inventory.get("source_revision"):
                source_review_errors.append("Java route source review report source revision is stale")
            if java_route_source_review.get("source_repository") != route_inventory.get("source_repository"):
                source_review_errors.append("Java route source review report source repository is invalid")
            expected_inventory_digest = live_evidence_utils.canonical_sha256(route_inventory)
            if java_route_source_review.get("route_inventory_sha256") != expected_inventory_digest:
                source_review_errors.append("Java route source review report does not match route inventory content")
            integer_fields = (
                "reviews_total", "reviews_pending", "mapped_to_java_source",
                "confirmed_not_implemented", "source_mapping_gaps_remaining",
            )
            for field in integer_fields:
                value = source_review_summary.get(field)
                if not isinstance(value, int) or isinstance(value, bool) or value < 0:
                    source_review_errors.append(f"Java route source review summary.{field} is invalid")
            if not source_review_errors:
                source_review_pending = source_review_summary["reviews_pending"]
                source_confirmed_absent = source_review_summary["confirmed_not_implemented"]
                source_gaps = source_review_summary["source_mapping_gaps_remaining"]
                total_reviewed = (
                    source_review_pending + source_review_summary["mapped_to_java_source"]
                    + source_confirmed_absent
                )
                if source_review_summary["reviews_total"] != base_source_gaps or total_reviewed != base_source_gaps:
                    source_review_errors.append("Java route source review counts do not match the source inventory")
                if source_gaps != source_review_pending + source_confirmed_absent:
                    source_review_errors.append("Java route source review remaining-gap count is inconsistent")
                source_review_status = java_route_source_review.get("status", "INVALID")
                expected_status = (
                    "IN_PROGRESS" if source_review_pending else
                    "REVIEWED_WITH_IMPLEMENTATION_GAPS" if source_confirmed_absent else
                    "REVIEWED"
                )
                if source_review_status != expected_status:
                    source_review_errors.append("Java route source review status does not match its summary")
            if java_route_source_review.get("errors") not in ([], None):
                source_review_errors.append("Java route source review report contains validation errors")
        if source_review_errors:
            source_review_status = "INVALID"
            source_review_pending = base_source_gaps
            source_confirmed_absent = 0
            source_gaps = base_source_gaps
    if source_review_pending:
        blockers.append({
            "id": "JAVA_ROUTE_SOURCE_REVIEW",
            "count": source_review_pending,
            "detail": "Java route source mapping decisions remain pending."
        })
    if source_confirmed_absent:
        blockers.append({
            "id": "JAVA_ROUTE_CONFIRMED_ABSENT",
            "count": source_confirmed_absent,
            "detail": "Reviewed routes are confirmed absent from the Java implementation; this remains a migration behavior gap."
        })
    if source_review_errors:
        blockers.append({
            "id": "JAVA_ROUTE_SOURCE_REVIEW_LEDGER_INVALID",
            "count": 1,
            "detail": "; ".join(source_review_errors)
        })
    if oracle_ledger_errors:
        blockers.append({
            "id": "ORACLE_APPROVAL_LEDGER_INVALID",
            "count": 1,
            "detail": "; ".join(oracle_ledger_errors)
        })
    route_total = route_summary.get("contract_routes", review_summary.get("routes_total", 0))
    approved_oracle_count = 0
    activated_oracle_errors: list[str] = []
    if oracle_approval_report is None:
        activated_oracle_errors.append("Oracle approval report is required to count approved scenarios")
    elif not oracle_ledger_errors:
        if oracle_candidate_catalog is None:
            activated_oracle_errors.append("validated Oracle candidate catalog is required")
        else:
            candidate_scenarios = oracle_candidate_catalog.get("scenarios", [])
            active_scenarios = [
                item for item in approved_catalog.get("scenarios", [])
                if isinstance(item, dict) and item.get("enabled") is True
            ]
            candidate_by_id = {
                item.get("behavior_id"): item for item in candidate_scenarios
                if isinstance(item, dict)
            } if isinstance(candidate_scenarios, list) else {}
            active_by_id = {
                item.get("behavior_id"): item for item in active_scenarios
                if isinstance(item, dict)
            }
            if len(candidate_by_id) != len(candidate_scenarios):
                activated_oracle_errors.append("Oracle candidate catalog contains duplicate or invalid behavior IDs")
            if len(active_by_id) != len(active_scenarios):
                activated_oracle_errors.append("active approved catalog contains duplicate or invalid behavior IDs")
            if set(candidate_by_id) != set(active_by_id):
                activated_oracle_errors.append("active approved catalog enabled scenarios do not match the validated Oracle candidate catalog")
            elif not activated_oracle_errors:
                candidate_digest = live_evidence_utils.canonical_sha256({
                    "scenarios": sorted(candidate_scenarios, key=lambda item: item["behavior_id"])
                })
                active_digest = live_evidence_utils.canonical_sha256({
                    "scenarios": sorted(active_scenarios, key=lambda item: item["behavior_id"])
                })
                if active_digest != candidate_digest:
                    activated_oracle_errors.append("active approved catalog scenario content differs from the validated Oracle candidate catalog")
                else:
                    approved_oracle_count = len(candidate_by_id)
    if activated_oracle_errors:
        blockers.append({
            "id": "APPROVED_CATALOG_ORACLE_BINDING",
            "count": 1,
            "detail": "; ".join(activated_oracle_errors)
        })
    pending_oracles = max(0, route_total - approved_oracle_count)
    if pending_oracles:
        blockers.append({
            "id": "ORACLE_APPROVAL",
            "count": pending_oracles,
            "detail": "Behavior Oracle records remain pending maintainer approval."
        })
    historical_total = len(historical_drafts.get("scenarios", []))
    # 原始台账中的 decision 字段不能独立解除门禁；只有经过晋级器完整校验、
    # 并与当前所有输入摘要绑定的 promotion report 才能计入批准数量。
    approved_history = 0
    pending_history = historical_total
    historical_report_errors: list[str] = []
    historical_report_status = "NOT_STARTED"
    historical_report_summary = {
        "draft_total": historical_total, "pending_total": pending_history,
        "approved_total": approved_history, "rejected_total": 0,
        "blocked_pending_total": pending_history, "candidate_scenarios": 0,
    }
    if historical_promotion_report is not None:
        report = historical_promotion_report
        if not isinstance(report, dict):
            historical_report_errors.append("historical promotion report must be an object")
        else:
            if report.get("schema_version") != "1.0.0" or report.get("report_id") != "car-monit-api.historical-promotion-report":
                historical_report_errors.append("historical promotion report schema or report ID is invalid")
            if report.get("source_repository") != route_inventory.get("source_repository"):
                historical_report_errors.append("historical promotion report source repository is invalid")
            if report.get("source_revision") != route_inventory.get("source_revision"):
                historical_report_errors.append("historical promotion report source revision is stale")
            expected_history_hashes = {
                "historical_drafts_sha256": live_evidence_utils.canonical_sha256(historical_drafts),
                "route_inventory_sha256": live_evidence_utils.canonical_sha256(route_inventory),
                "normalized_ledger_sha256": live_evidence_utils.canonical_sha256(historical_ledger),
            }
            if historical_seeds is not None:
                expected_history_hashes["historical_seeds_sha256"] = live_evidence_utils.canonical_sha256(historical_seeds)
            if behavior_catalog is not None:
                expected_history_hashes["behavior_catalog_sha256"] = live_evidence_utils.canonical_sha256(behavior_catalog)
            if java_route_source_review is not None:
                expected_history_hashes["source_review_report_sha256"] = live_evidence_utils.canonical_sha256(java_route_source_review)
            if oracle_approval_report is not None:
                expected_history_hashes["oracle_approval_report_sha256"] = live_evidence_utils.canonical_sha256(oracle_approval_report)
            if oracle_candidate_catalog is not None:
                expected_history_hashes["oracle_candidate_catalog_sha256"] = live_evidence_utils.canonical_sha256(oracle_candidate_catalog)
            for field, digest in expected_history_hashes.items():
                if report.get(field) != digest:
                    historical_report_errors.append(f"historical promotion report {field} does not match current input")
            if historical_candidate_catalog is not None:
                if not isinstance(historical_candidate_catalog, dict):
                    historical_report_errors.append("historical candidate catalog must be an object")
                elif report.get("candidate_catalog_sha256") != live_evidence_utils.canonical_sha256(historical_candidate_catalog):
                    historical_report_errors.append("historical candidate catalog content does not match report digest")
                candidate_scenarios = historical_candidate_catalog.get("scenarios", [])
                if not isinstance(candidate_scenarios, list):
                    historical_report_errors.append("historical candidate catalog scenarios must be an array")
                elif any(not isinstance(item, dict) or item.get("enabled") is not True for item in candidate_scenarios):
                    historical_report_errors.append("historical candidate catalog must contain only enabled scenarios")
                base_ids = {
                    item.get("behavior_id") for item in (oracle_candidate_catalog or {}).get("scenarios", [])
                    if isinstance(item, dict)
                }
                candidate_ids = {
                    item.get("behavior_id") for item in candidate_scenarios
                    if isinstance(item, dict)
                }
                if not base_ids.issubset(candidate_ids):
                    historical_report_errors.append("historical candidate catalog dropped parent Oracle scenarios")
            raw_summary = report.get("summary")
            if not isinstance(raw_summary, dict):
                historical_report_errors.append("historical promotion report summary is missing")
            else:
                for field in (
                    "draft_total", "pending_total", "approved_total",
                    "rejected_total", "blocked_pending_total", "candidate_scenarios",
                ):
                    value = raw_summary.get(field)
                    if not isinstance(value, int) or isinstance(value, bool) or value < 0:
                        historical_report_errors.append(f"historical promotion report summary.{field} is invalid")
                if not historical_report_errors:
                    historical_report_summary = {
                        field: raw_summary[field] for field in (
                            "draft_total", "pending_total", "approved_total",
                            "rejected_total", "blocked_pending_total", "candidate_scenarios",
                        )
                    }
                    if raw_summary["draft_total"] != historical_total:
                        historical_report_errors.append("historical promotion report draft total does not match drafts")
                    if raw_summary["pending_total"] + raw_summary["approved_total"] + raw_summary["rejected_total"] != historical_total:
                        historical_report_errors.append("historical promotion report counters are inconsistent")
                    if raw_summary["blocked_pending_total"] > raw_summary["pending_total"]:
                        historical_report_errors.append("historical blocked pending count exceeds pending total")
                    if historical_candidate_catalog is not None and raw_summary["candidate_scenarios"] != len(historical_candidate_catalog.get("scenarios", [])):
                        historical_report_errors.append("historical candidate count does not match candidate catalog")
                    parent_candidate_count = len((oracle_candidate_catalog or {}).get("scenarios", []))
                    if raw_summary["candidate_scenarios"] != parent_candidate_count + raw_summary["approved_total"]:
                        historical_report_errors.append("historical candidate total does not equal parent Oracles plus promoted history")
                    expected_status = (
                        "IN_PROGRESS" if raw_summary["pending_total"] else
                        "REVIEWED_WITH_REJECTIONS" if raw_summary["rejected_total"] else "ALL_REVIEWED"
                    )
                    if report.get("status") != expected_status:
                        historical_report_errors.append("historical promotion report status does not match summary")
            if report.get("errors") not in ([], None):
                historical_report_errors.append("historical promotion report contains validation errors")
            if not historical_report_errors:
                historical_report_status = report["status"]
                pending_history = historical_report_summary["pending_total"]
                approved_history = historical_report_summary["approved_total"]
            else:
                historical_report_status = "INVALID"
                pending_history = historical_total
                approved_history = 0
    if pending_history:
        blockers.append({
            "id": "HISTORICAL_CASE_PROMOTION",
            "count": pending_history,
            "detail": "Historical drafts have not been converted into approved synthetic executable scenarios."
        })
    if historical_report_errors:
        blockers.append({
            "id": "HISTORICAL_PROMOTION_LEDGER_INVALID",
            "count": 1,
            "detail": "; ".join(historical_report_errors)
        })
    if len(enabled_targets) < 2:
        blockers.append({
            "id": "TARGET_ENVIRONMENTS",
            "count": len(enabled_targets),
            "detail": "At least two real isolated language targets must be enabled and configured."
        })
    missing_collector_targets = [
        target for target, count in collector_manifests.items()
        if target in enabled_targets and count == 0
    ]
    if missing_collector_targets:
        blockers.append({
            "id": "TARGET_SIDE_EFFECT_MANIFESTS",
            "count": len(missing_collector_targets),
            "detail": "Enabled targets lack target-specific side-effect collector manifests."
        })
    if not enabled_scenarios:
        blockers.append({
            "id": "NO_APPROVED_EXECUTABLE_SCENARIOS",
            "count": 0,
            "detail": "The approved catalog contains no enabled executable behavior scenarios."
        })
    if live_runs == 0:
        detail = (
            "No approved live isolated matrix evidence is registered."
            if not evidence_errors else
            "Live evidence is rejected: " + "; ".join(evidence_errors)
        )
        blockers.append({
            "id": "LIVE_ISOLATED_MATRIX_EVIDENCE",
            "count": 0,
            "detail": detail
        })
    ready = not blockers
    return {
        "schema_version": "1.0.0",
        "report_id": "car-monit-api.behavior-benchmark-release-readiness",
        "readiness": "READY" if ready else "NOT_READY",
        "source_revision": route_inventory.get("source_revision"),
        "summary": {
            "route_contracts": route_summary.get("contract_routes", 0),
            "java_routes_discovered": route_summary.get("java_routes_discovered", 0),
            "exact_java_route_matches": route_summary.get("exact_source_matches", 0),
            "java_route_source_gaps": source_gaps,
            "java_route_source_reviews_pending": source_review_pending,
            "java_routes_confirmed_absent": source_confirmed_absent,
            "java_route_source_review_status": source_review_status,
            "service_implementations_found": service_summary.get("service_implementations_found", 0),
            "mapper_xml_statement_matches": service_summary.get("mapper_xml_statement_matches", 0),
            "oracle_reviews_pending": pending_oracles,
            "oracle_ledger_review_status": oracle_ledger_status,
            "oracle_ledger_reviews_pending": oracle_ledger_summary["reviews_pending"],
            "oracle_ledger_approved_scenarios": oracle_ledger_summary["approved_scenarios"],
            "oracle_ledger_rejected_reviews": oracle_ledger_summary["rejected_reviews"],
            "historical_drafts_pending": pending_history,
            "historical_ledger_review_status": historical_report_status,
            "historical_ledger_pending": historical_report_summary["pending_total"] if not historical_report_errors else historical_total,
            "historical_ledger_approved": historical_report_summary["approved_total"] if not historical_report_errors else 0,
            "historical_ledger_rejected": historical_report_summary["rejected_total"] if not historical_report_errors else 0,
            "historical_ledger_blocked_pending": historical_report_summary["blocked_pending_total"] if not historical_report_errors else historical_total,
            "enabled_targets": len(enabled_targets),
            "expected_targets": len(EXPECTED_TARGETS),
            "enabled_approved_scenarios": len(enabled_scenarios),
            "target_collector_manifest_counts": collector_manifests,
            "completed_live_matrix_runs": live_runs
        },
        "supported_fixture_lifecycle_systems": SUPPORTED_LIFECYCLE_SYSTEMS,
        "blockers": blockers,
        "release_policy": [
            "Offline unit tests and local HTTP tests prove framework mechanics only.",
            "Static Java source traceability does not establish runtime behavior or approve an Oracle.",
            "Release readiness requires approved Oracle records, synthetic fixtures, at least two isolated implementations, side-effect manifests and retained live matrix evidence.",
            "Live evidence must be generated from the complete matrix artifact set; maintainer approval is stored separately and bound to the canonical evidence SHA-256.",
            "Do not enable write scenarios or remote targets until the protected GitHub Environment and least-privilege secrets are reviewed."
        ]
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--route-inventory", required=True)
    parser.add_argument("--service-trace", required=True)
    parser.add_argument("--review-queue", required=True)
    parser.add_argument("--historical-drafts", required=True)
    parser.add_argument("--historical-ledger", required=True)
    parser.add_argument("--target-matrix", required=True)
    parser.add_argument("--approved-catalog", required=True)
    parser.add_argument("--collector-root", required=True)
    parser.add_argument("--live-evidence-manifest")
    parser.add_argument("--live-evidence-approval")
    parser.add_argument("--live-evidence-review-verification")
    parser.add_argument("--java-route-source-review")
    parser.add_argument("--behavior-catalog")
    parser.add_argument("--oracle-approval-report")
    parser.add_argument("--oracle-candidate-catalog")
    parser.add_argument("--historical-seeds")
    parser.add_argument("--historical-promotion-report")
    parser.add_argument("--historical-candidate-catalog")
    parser.add_argument("--output", required=True)
    parser.add_argument("--require-ready", action="store_true")
    args = parser.parse_args()
    try:
        if bool(args.live_evidence_manifest) != bool(args.live_evidence_approval):
            raise ValueError("--live-evidence-manifest and --live-evidence-approval must be supplied together")
        live_manifest = load_json(args.live_evidence_manifest) if args.live_evidence_manifest else None
        live_approval = load_json(args.live_evidence_approval) if args.live_evidence_approval else None
        live_review_verification = load_json(args.live_evidence_review_verification) if args.live_evidence_review_verification else None
        route_source_review = load_json(args.java_route_source_review) if args.java_route_source_review else None
        behavior_catalog = load_json(args.behavior_catalog) if args.behavior_catalog else None
        oracle_approval_report = load_json(args.oracle_approval_report) if args.oracle_approval_report else None
        oracle_candidate_catalog = load_json(args.oracle_candidate_catalog) if args.oracle_candidate_catalog else None
        historical_seeds = load_json(args.historical_seeds) if args.historical_seeds else None
        historical_promotion_report = load_json(args.historical_promotion_report) if args.historical_promotion_report else None
        historical_candidate_catalog = load_json(args.historical_candidate_catalog) if args.historical_candidate_catalog else None
        report = build_report(
            load_json(args.route_inventory), load_json(args.service_trace),
            load_json(args.review_queue), load_json(args.historical_drafts),
            load_json(args.historical_ledger), load_json(args.target_matrix),
            load_json(args.approved_catalog), Path(args.collector_root),
            live_manifest, live_approval, route_source_review,
            behavior_catalog, oracle_approval_report, oracle_candidate_catalog,
            historical_seeds, historical_promotion_report, historical_candidate_catalog,
            live_review_verification
        )
        output = Path(args.output)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print("BEHAVIOR_BENCHMARK_READINESS " + report["readiness"] + " " +
              " ".join(f"{key}={value}" for key, value in report["summary"].items()
                       if not isinstance(value, dict)))
        if args.require_ready and report["readiness"] != "READY":
            return 1
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
