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
                 live_evidence_approval: dict[str, Any] | None = None) -> dict[str, Any]:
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

    blockers = []
    source_gaps = (
        route_summary.get("java_source_not_found", 0)
        + route_summary.get("ambiguous_matches", 0)
        + route_summary.get("template_shape_matches", 0)
    )
    if source_gaps:
        blockers.append({
            "id": "JAVA_ROUTE_SOURCE_REVIEW",
            "count": source_gaps,
            "detail": "Golden route contracts still require Java source mapping review."
        })
    approved_oracle_count = sum(
        1 for item in approved_catalog.get("scenarios", [])
        if isinstance(item, dict) and isinstance(item.get("oracle_record"), dict)
        and item["oracle_record"].get("approved") is True
    )
    route_total = route_summary.get("contract_routes", review_summary.get("routes_total", 0))
    pending_oracles = max(0, route_total - approved_oracle_count)
    if pending_oracles:
        blockers.append({
            "id": "ORACLE_APPROVAL",
            "count": pending_oracles,
            "detail": "Behavior Oracle records remain pending maintainer approval."
        })
    historical_total = len(historical_drafts.get("scenarios", []))
    approved_history = sum(
        1 for item in historical_ledger.get("reviews", [])
        if isinstance(item, dict) and item.get("decision") == "APPROVED"
    )
    pending_history = max(0, historical_total - approved_history)
    if pending_history:
        blockers.append({
            "id": "HISTORICAL_CASE_PROMOTION",
            "count": pending_history,
            "detail": "Historical drafts have not been converted into approved synthetic executable scenarios."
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
            "service_implementations_found": service_summary.get("service_implementations_found", 0),
            "mapper_xml_statement_matches": service_summary.get("mapper_xml_statement_matches", 0),
            "oracle_reviews_pending": pending_oracles,
            "historical_drafts_pending": pending_history,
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
    parser.add_argument("--output", required=True)
    parser.add_argument("--require-ready", action="store_true")
    args = parser.parse_args()
    try:
        if bool(args.live_evidence_manifest) != bool(args.live_evidence_approval):
            raise ValueError("--live-evidence-manifest and --live-evidence-approval must be supplied together")
        live_manifest = load_json(args.live_evidence_manifest) if args.live_evidence_manifest else None
        live_approval = load_json(args.live_evidence_approval) if args.live_evidence_approval else None
        report = build_report(
            load_json(args.route_inventory), load_json(args.service_trace),
            load_json(args.review_queue), load_json(args.historical_drafts),
            load_json(args.historical_ledger), load_json(args.target_matrix),
            load_json(args.approved_catalog), Path(args.collector_root),
            live_manifest, live_approval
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
