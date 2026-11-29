#!/usr/bin/env python3
"""生成并校验与源码、Fixture 和审批证据绑定的行为 Oracle 审批台账。"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from datetime import datetime
from pathlib import Path
from typing import Any

import behavior_compare
import validate_fixture

GITHUB_LOGIN = re.compile(r"^[A-Za-z0-9-]{1,39}$")
DECISION_ID = re.compile(r"^DEC-ORACLE-[A-Z0-9][A-Z0-9-]{2,63}$")
SHA256 = re.compile(r"^[0-9a-f]{64}$")
REVIEW_DECISIONS = {"PENDING", "APPROVED", "REJECTED"}
EVIDENCE_TYPES = {
    "JAVA_SOURCE", "PRODUCT_SPEC", "FIXED_EXPECTATION",
    "SECURITY_POLICY", "ISOLATED_OBSERVATION", "SIDE_EFFECT_EVIDENCE",
}


def canonical_sha256(value: Any) -> str:
    """按稳定 JSON 表示生成摘要。"""
    raw = json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


def aware_timestamp(value: Any) -> bool:
    if not isinstance(value, str) or not value:
        return False
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return False
    return parsed.tzinfo is not None and parsed.utcoffset() is not None


def load_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"cannot read {path}: {type(exc).__name__}") from None


def build_ledger_template(route_inventory: dict[str, Any],
                          service_trace: dict[str, Any],
                          oracle_queue: dict[str, Any],
                          behavior_catalog: dict[str, Any],
                          source_review_report: dict[str, Any]) -> dict[str, Any]:
    """为每条 Golden Route 建立待审批 Oracle 记录，不预填预期业务值。"""
    if route_inventory.get("schema_version") != "1.0.0":
        raise ValueError("route inventory schema_version must be 1.0.0")
    if service_trace.get("schema_version") != "1.0.0":
        raise ValueError("service trace schema_version must be 1.0.0")
    if (oracle_queue.get("schema_version") != "1.0.0"
            or oracle_queue.get("queue_id") != "car-monit-api.behavior-oracle-review-queue"):
        raise ValueError("Oracle review queue schema or identity is invalid")
    if (not isinstance(behavior_catalog.get("schema_version"), str)
            or not re.fullmatch(r"\d+\.\d+\.\d+", behavior_catalog["schema_version"])):
        raise ValueError("behavior catalog schema_version is invalid")
    revision = route_inventory.get("source_revision")
    repository = route_inventory.get("source_repository")
    if not isinstance(revision, str) or not re.fullmatch(r"[0-9a-f]{40}", revision):
        raise ValueError("route inventory must contain a full pinned source revision")
    if repository != "kai-cn/car-monit-backend":
        raise ValueError("unexpected Java backend source repository")
    for label, source in (
        ("service trace", service_trace),
        ("Oracle review queue", oracle_queue),
    ):
        if source.get("source_revision") != revision or source.get("source_repository") != repository:
            raise ValueError(f"{label} is not based on the pinned Java source revision")
    if source_review_report.get("source_revision") != revision:
        raise ValueError("Java route source review report is stale")
    if source_review_report.get("route_inventory_sha256") != canonical_sha256(route_inventory):
        raise ValueError("Java route source review report does not match route inventory")
    if source_review_report.get("behavior_catalog_sha256") != canonical_sha256(behavior_catalog):
        raise ValueError("Java route source review report does not match behavior catalog")
    if (source_review_report.get("schema_version") != "1.0.0"
            or source_review_report.get("report_id") != "car-monit-api.java-route-source-review-report"
            or source_review_report.get("source_repository") != repository
            or source_review_report.get("errors") not in ([], None)):
        raise ValueError("Java route source review report is invalid")
    source_summary = source_review_report.get("summary")
    if not isinstance(source_summary, dict):
        raise ValueError("Java route source review report summary is missing")
    for field in (
        "reviews_total", "reviews_pending", "mapped_to_java_source",
        "confirmed_not_implemented", "source_mapping_gaps_remaining",
    ):
        value = source_summary.get(field)
        if not isinstance(value, int) or isinstance(value, bool) or value < 0:
            raise ValueError(f"Java route source review report summary.{field} is invalid")
    if (source_summary["reviews_pending"] + source_summary["mapped_to_java_source"]
            + source_summary["confirmed_not_implemented"] != source_summary["reviews_total"]
            or source_summary["source_mapping_gaps_remaining"]
            != source_summary["reviews_pending"] + source_summary["confirmed_not_implemented"]):
        raise ValueError("Java route source review report summary counters are inconsistent")

    route_entries = route_inventory.get("routes")
    trace_entries = service_trace.get("routes")
    queue_entries = oracle_queue.get("oracle_review_queue")
    scenarios = behavior_catalog.get("scenarios")
    source_reviews = source_review_report.get("reviews")
    if not all(isinstance(items, list) for items in (route_entries, trace_entries, queue_entries, scenarios, source_reviews)):
        raise ValueError("all inventories and review reports must contain arrays")

    scenario_by_key: dict[tuple[str, str], dict[str, Any]] = {}
    behavior_ids: set[str] = set()
    for scenario in scenarios:
        if not isinstance(scenario, dict):
            raise ValueError("behavior catalog scenario must be an object")
        key = (scenario.get("method"), scenario.get("path"))
        if key in scenario_by_key:
            raise ValueError(f"duplicate behavior catalog route: {key}")
        behavior_id = scenario.get("behavior_id")
        if not isinstance(behavior_id, str) or not behavior_id or behavior_id in behavior_ids:
            raise ValueError("behavior catalog behavior_id is missing or duplicated")
        behavior_ids.add(behavior_id)
        scenario_by_key[key] = scenario

    route_by_key = {
        (item.get("method"), item.get("path")): item for item in route_entries
        if isinstance(item, dict)
    }
    trace_by_key = {
        (item.get("method"), item.get("path")): item for item in trace_entries
        if isinstance(item, dict)
    }
    queue_by_key = {
        (item.get("method"), item.get("path")): item for item in queue_entries
        if isinstance(item, dict)
    }
    if any(len(mapping) != len(items) for mapping, items in (
        (route_by_key, route_entries), (trace_by_key, trace_entries), (queue_by_key, queue_entries)
    )):
        raise ValueError("route, trace or Oracle queue contains duplicate or invalid entries")
    if set(route_by_key) != set(trace_by_key) or set(route_by_key) != set(queue_by_key):
        raise ValueError("route inventory, service trace and Oracle review queue must cover the same routes")
    for key, route in route_by_key.items():
        trace_route = trace_by_key[key]
        queue_route = queue_by_key[key]
        if trace_route.get("source_match_status") != route.get("source_match_status"):
            raise ValueError(f"service trace source status differs from route inventory for {key}")
        if queue_route.get("source_match_status") != route.get("source_match_status"):
            raise ValueError(f"Oracle queue source status differs from route inventory for {key}")
        if not isinstance(queue_route.get("review_id"), str) or not queue_route["review_id"]:
            raise ValueError(f"Oracle queue review ID is missing for {key}")
    if set(route_by_key) != set(scenario_by_key):
        raise ValueError("behavior catalog must cover exactly the Golden Route inventory")

    source_status_by_behavior: dict[str, str] = {}
    expected_source_review_ids = {
        scenario_by_key[(item.get("method"), item.get("path"))]["behavior_id"]
        for item in route_entries
        if isinstance(item, dict)
        and item.get("source_match_status") != "EXACT_SOURCE_MATCH"
        and (item.get("method"), item.get("path")) in scenario_by_key
    }
    for item in source_reviews:
        if not isinstance(item, dict) or not isinstance(item.get("behavior_id"), str):
            raise ValueError("Java source review entries are invalid")
        if item["behavior_id"] in source_status_by_behavior:
            raise ValueError("duplicate Java route source review entry")
        if item.get("review_status") not in {
            "PENDING", "MAPPED_TO_JAVA_SOURCE", "CONFIRMED_NOT_IMPLEMENTED"
        }:
            raise ValueError("Java route source review status is invalid")
        source_status_by_behavior[item["behavior_id"]] = item.get("review_status", "PENDING")
    if set(source_status_by_behavior) != expected_source_review_ids:
        raise ValueError("Java route source review report does not cover the current non-exact route set")
    observed_source_counts = {
        "PENDING": sum(value == "PENDING" for value in source_status_by_behavior.values()),
        "MAPPED_TO_JAVA_SOURCE": sum(value == "MAPPED_TO_JAVA_SOURCE" for value in source_status_by_behavior.values()),
        "CONFIRMED_NOT_IMPLEMENTED": sum(value == "CONFIRMED_NOT_IMPLEMENTED" for value in source_status_by_behavior.values()),
    }
    if (observed_source_counts["PENDING"] != source_summary["reviews_pending"]
            or observed_source_counts["MAPPED_TO_JAVA_SOURCE"] != source_summary["mapped_to_java_source"]
            or observed_source_counts["CONFIRMED_NOT_IMPLEMENTED"] != source_summary["confirmed_not_implemented"]):
        raise ValueError("Java route source review report counters do not match its review entries")
    status_expected = (
        "IN_PROGRESS" if source_summary["reviews_pending"] else
        "REVIEWED_WITH_IMPLEMENTATION_GAPS" if source_summary["confirmed_not_implemented"] else
        "REVIEWED"
    )
    if (source_review_report.get("status") != status_expected
            or source_summary["reviews_total"] != len(expected_source_review_ids)
            or len(source_reviews) != len(expected_source_review_ids)):
        raise ValueError("Java route source review report status/counts do not match review entries")

    entries = []
    for index, key in enumerate(sorted(route_by_key), start=1):
        scenario = scenario_by_key[key]
        route = route_by_key[key]
        queue_item = queue_by_key[key]
        behavior_id = scenario["behavior_id"]
        source_status = route.get("source_match_status")
        if source_status == "EXACT_SOURCE_MATCH":
            source_review_status = "EXACT_SOURCE_MATCH"
        else:
            source_review_status = source_status_by_behavior.get(behavior_id, "PENDING")
        entries.append({
            "review_id": f"ORACLE-{behavior_id}",
            "behavior_id": behavior_id,
            "method": key[0],
            "path": key[1],
            "source_match_status": source_status,
            "source_review_status": source_review_status,
            "service_trace_present": True,
            "oracle_queue_review_id": queue_item.get("review_id"),
            "decision": "PENDING",
            "scenario": None,
            "approval": None,
            "rejection_reason": None,
        })

    return {
        "schema_version": "1.0.0",
        "ledger_id": "car-monit-api.oracle-approval-ledger",
        "source_repository": repository,
        "source_revision": revision,
        "route_inventory_sha256": canonical_sha256(route_inventory),
        "service_trace_sha256": canonical_sha256(service_trace),
        "oracle_queue_sha256": canonical_sha256(oracle_queue),
        "behavior_catalog_sha256": canonical_sha256(behavior_catalog),
        "source_review_report_sha256": canonical_sha256(source_review_report),
        "reviews": entries,
    }


def _validate_evidence(evidence: Any, where: str) -> list[str]:
    errors: list[str] = []
    if not isinstance(evidence, list) or not evidence:
        return [f"{where}.evidence must contain at least one evidence reference"]
    for index, item in enumerate(evidence):
        prefix = f"{where}.evidence[{index}]"
        if not isinstance(item, dict):
            errors.append(f"{prefix} must be an object")
            continue
        evidence_type = item.get("type")
        if not isinstance(evidence_type, str) or evidence_type not in EVIDENCE_TYPES:
            errors.append(f"{prefix}.type is invalid")
        reference = item.get("reference")
        if not isinstance(reference, str) or not reference.startswith("https://"):
            errors.append(f"{prefix}.reference must be HTTPS")
        digest = item.get("sha256")
        if not isinstance(digest, str) or not SHA256.fullmatch(digest):
            errors.append(f"{prefix}.sha256 must be a lowercase SHA-256")
        note = item.get("note")
        if not isinstance(note, str) or len(note.strip()) < 10:
            errors.append(f"{prefix}.note must explain the evidence relevance")
    return errors


def _validate_approval(approval: Any, scenario: dict[str, Any], where: str) -> list[str]:
    errors: list[str] = []
    if not isinstance(approval, dict):
        return [f"{where}.approval must be an object"]
    reviewer = approval.get("reviewer")
    if not isinstance(reviewer, str) or not GITHUB_LOGIN.fullmatch(reviewer):
        errors.append(f"{where}.approval.reviewer must be a GitHub login")
    decision_id = approval.get("decision_id")
    if not isinstance(decision_id, str) or not DECISION_ID.fullmatch(decision_id):
        errors.append(f"{where}.approval.decision_id must match DEC-ORACLE-<decision>")
    approved_at = approval.get("approved_at")
    if not aware_timestamp(approved_at):
        errors.append(f"{where}.approval.approved_at must be ISO-8601 with timezone")
    rationale = approval.get("rationale")
    if not isinstance(rationale, str) or len(rationale.strip()) < 30:
        errors.append(f"{where}.approval.rationale must contain at least 30 characters")
    errors.extend(_validate_evidence(approval.get("evidence"), where + ".approval"))

    oracle = scenario.get("oracle_record")
    if not isinstance(oracle, dict):
        errors.append(f"{where}.scenario.oracle_record is required")
        return errors
    for field in ("behavior_id", "source", "fixture_id"):
        if not isinstance(oracle.get(field), str) or not oracle[field].strip():
            errors.append(f"{where}.scenario.oracle_record.{field} is required")
    if oracle.get("approved") is not True:
        errors.append(f"{where}.scenario.oracle_record.approved must be true")
    if oracle.get("behavior_id") != scenario.get("behavior_id"):
        errors.append(f"{where}.scenario.oracle_record.behavior_id does not match scenario")
    if oracle.get("source") != scenario.get("source"):
        errors.append(f"{where}.scenario.oracle_record.source does not match scenario")
    for field in ("reviewer", "decision_id", "approved_at"):
        if oracle.get(field) != approval.get(field):
            errors.append(f"{where}.scenario.oracle_record.{field} must match approval record")
    expected_evidence = [
        item.get("reference") for item in approval.get("evidence", [])
        if isinstance(item, dict) and isinstance(item.get("reference"), str)
    ]
    if oracle.get("evidence") != expected_evidence:
        errors.append(f"{where}.scenario.oracle_record.evidence must exactly match approved evidence references")
    return errors


def validate_ledger(ledger: Any, template: dict[str, Any],
                    source_review_report: dict[str, Any],
                    repo_root: Path) -> tuple[dict[str, Any], dict[str, Any], list[str]]:
    """校验 Oracle ledger，并只输出通过全部检查的显式批准场景。"""
    errors: list[str] = []
    if not isinstance(ledger, dict) or ledger.get("schema_version") != "1.0.0":
        return {}, {"status": "INVALID", "summary": {}}, ["Oracle ledger must be a schema 1.0.0 object"]
    for field in (
        "ledger_id", "source_repository", "source_revision", "route_inventory_sha256",
        "service_trace_sha256", "oracle_queue_sha256", "behavior_catalog_sha256",
        "source_review_report_sha256",
    ):
        if ledger.get(field) != template.get(field):
            errors.append(f"ledger.{field} does not match current source evidence")
    expected_entries = {item["review_id"]: item for item in template["reviews"]}
    raw_entries = ledger.get("reviews")
    if not isinstance(raw_entries, list):
        errors.append("ledger.reviews must be an array")
        raw_entries = []
    observed: dict[str, dict[str, Any]] = {}
    approved_scenarios: list[dict[str, Any]] = []
    pending = rejected = approved = 0
    for index, item in enumerate(raw_entries):
        where = f"reviews[{index}]"
        if not isinstance(item, dict):
            errors.append(f"{where} must be an object")
            continue
        review_id = item.get("review_id")
        if not isinstance(review_id, str) or review_id not in expected_entries:
            errors.append(f"{where}.review_id is not in the current Oracle queue")
            continue
        if review_id in observed:
            errors.append(f"duplicate Oracle review entry: {review_id}")
            continue
        observed[review_id] = item
        expected = expected_entries[review_id]
        for field in (
            "behavior_id", "method", "path", "source_match_status",
            "source_review_status", "oracle_queue_review_id",
        ):
            if item.get(field) != expected.get(field):
                errors.append(f"{where}.{field} does not match the current review template")
        decision = item.get("decision")
        if not isinstance(decision, str) or decision not in REVIEW_DECISIONS:
            errors.append(f"{where}.decision is invalid")
            continue
        scenario = item.get("scenario")
        approval = item.get("approval")
        if decision == "PENDING":
            pending += 1
            if scenario is not None or approval is not None:
                errors.append(f"{where}: pending entry must not contain a scenario or approval")
            continue
        if decision == "REJECTED":
            rejected += 1
            reason = item.get("rejection_reason")
            if not isinstance(reason, str) or len(reason.strip()) < 20:
                errors.append(f"{where}.rejection_reason must explain why the proposed Oracle was rejected")
            if scenario is not None:
                errors.append(f"{where}: rejected entry must not contain an executable scenario")
            if not isinstance(approval, dict):
                errors.append(f"{where}.approval reviewer decision record is required")
            else:
                reviewer = approval.get("reviewer")
                if not isinstance(reviewer, str) or not GITHUB_LOGIN.fullmatch(reviewer):
                    errors.append(f"{where}.approval.reviewer is invalid")
                decision_id = approval.get("decision_id")
                if not isinstance(decision_id, str) or not DECISION_ID.fullmatch(decision_id):
                    errors.append(f"{where}.approval.decision_id is invalid")
                if not aware_timestamp(approval.get("approved_at")):
                    errors.append(f"{where}.approval.approved_at must include a timezone")
            continue

        if not isinstance(scenario, dict):
            errors.append(f"{where}: approved entry requires a complete scenario object")
            continue
        if item.get("rejection_reason") not in (None, ""):
            errors.append(f"{where}: approved entry must not contain rejection_reason")
        if scenario.get("behavior_id") != expected["behavior_id"]:
            errors.append(f"{where}.scenario.behavior_id does not match the behavior catalog")
        if scenario.get("method") != expected["method"] or scenario.get("path") != expected["path"]:
            errors.append(f"{where}.scenario method/path does not match the Golden Route")
        if scenario.get("enabled") is not True:
            errors.append(f"{where}.scenario.enabled must explicitly be true")
        if scenario.get("source") == "UNRESOLVED":
            errors.append(f"{where}: unresolved behavior source cannot be approved")
        if (scenario.get("source") == "JAVA_OBSERVED"
                and expected.get("source_match_status") != "EXACT_SOURCE_MATCH"
                and expected.get("source_review_status") != "MAPPED_TO_JAVA_SOURCE"):
            errors.append(f"{where}: JAVA_OBSERVED Oracle requires an approved Java route source mapping")
        approval_errors = _validate_approval(approval, scenario, where)
        errors.extend(approval_errors)

        fixture_ref = scenario.get("fixture_ref")
        if not isinstance(fixture_ref, str) or not fixture_ref.startswith("behavior-spec/fixtures/") or ".." in Path(fixture_ref).parts:
            errors.append(f"{where}.scenario.fixture_ref must be a safe path under behavior-spec/fixtures/")
        else:
            fixture_path = (repo_root / fixture_ref).resolve()
            fixture_root = (repo_root / "behavior-spec" / "fixtures").resolve()
            if fixture_root not in fixture_path.parents or not fixture_path.is_file():
                errors.append(f"{where}.scenario.fixture_ref does not exist under the fixture root")
            else:
                try:
                    fixture = validate_fixture.load_manifest(str(fixture_path))
                    fixture_errors = validate_fixture.validate_manifest(fixture, repo_root)
                    if fixture_errors:
                        errors.append(f"{where}: fixture manifest invalid: " + "; ".join(fixture_errors))
                    oracle = scenario.get("oracle_record")
                    if isinstance(oracle, dict) and fixture.get("fixture_id") != oracle.get("fixture_id"):
                        errors.append(f"{where}: fixture manifest ID does not match oracle_record.fixture_id")
                except ValueError as exc:
                    errors.append(f"{where}: {exc}")

        approved += 1
        approved_scenarios.append(scenario)

    missing = sorted(set(expected_entries) - set(observed))
    if missing:
        errors.append(f"ledger is missing {len(missing)} required Oracle review entries")
        pending += len(missing)

    candidate = {
        "schema_version": "1.0.0",
        "catalog_id": "car-monit-api.approved-oracle-candidate",
        "description": "Generated only from explicitly approved Oracle ledger entries; requires a separate reviewed PR before becoming an execution catalog.",
        "scenarios": sorted(approved_scenarios, key=lambda item: item.get("behavior_id", "")),
    }
    catalog_errors = behavior_compare.validate_catalog(candidate)
    errors.extend(f"approved catalog: {item}" for item in catalog_errors)
    if errors:
        status = "INVALID"
        candidate["scenarios"] = []
    elif pending:
        status = "IN_PROGRESS"
    elif rejected:
        status = "REVIEWED_WITH_REJECTIONS"
    else:
        status = "ALL_REVIEWED"
    report = {
        "schema_version": "1.0.0",
        "report_id": "car-monit-api.oracle-approval-report",
        "status": status,
        "source_repository": template["source_repository"],
        "source_revision": template["source_revision"],
        "route_inventory_sha256": template["route_inventory_sha256"],
        "service_trace_sha256": template["service_trace_sha256"],
        "oracle_queue_sha256": template["oracle_queue_sha256"],
        "behavior_catalog_sha256": template["behavior_catalog_sha256"],
        "source_review_report_sha256": template["source_review_report_sha256"],
        "candidate_catalog_sha256": canonical_sha256(candidate),
        "normalized_ledger_sha256": canonical_sha256(ledger),
        "summary": {
            "reviews_total": len(expected_entries),
            "reviews_pending": pending,
            "approved_scenarios": approved if not errors else 0,
            "rejected_reviews": rejected,
            "candidate_scenarios": len(candidate["scenarios"]),
        },
        "errors": errors,
        "policy": [
            "只有显式 APPROVED 条目且完整场景、Oracle、Fixture、决策记录和人工证据均通过验证，才生成候选批准场景。",
            "候选批准目录不是自动执行目录；必须单独提交并通过受保护分支 PR 审核。",
            "静态源码追溯和来源映射审批不能替代 Oracle 证据，也不能自行批准行为预期值。",
            "没有证据的审批、未映射的 JAVA_OBSERVED 路由和任何 Fixture 校验失败都不能晋级。",
        ],
    }
    return candidate, report, errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--route-inventory", required=True)
    parser.add_argument("--service-trace", required=True)
    parser.add_argument("--oracle-queue", required=True)
    parser.add_argument("--behavior-catalog", required=True)
    parser.add_argument("--source-review-report", required=True)
    parser.add_argument("--ledger")
    parser.add_argument("--template-output", required=True)
    parser.add_argument("--normalized-ledger-output", required=True)
    parser.add_argument("--candidate-catalog-output", required=True)
    parser.add_argument("--report-output", required=True)
    args = parser.parse_args()
    try:
        inventory = load_json(Path(args.route_inventory))
        trace = load_json(Path(args.service_trace))
        queue = load_json(Path(args.oracle_queue))
        catalog = load_json(Path(args.behavior_catalog))
        source_review = load_json(Path(args.source_review_report))
        template = build_ledger_template(inventory, trace, queue, catalog, source_review)
        template_path = Path(args.template_output)
        template_path.parent.mkdir(parents=True, exist_ok=True)
        template_path.write_text(json.dumps(template, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

        ledger_path = Path(args.ledger) if args.ledger else None
        ledger = load_json(ledger_path) if ledger_path and ledger_path.is_file() else template
        candidate, report, errors = validate_ledger(
            ledger, template, source_review, Path(__file__).resolve().parents[2]
        )
        normalized_path = Path(args.normalized_ledger_output)
        normalized_path.parent.mkdir(parents=True, exist_ok=True)
        normalized_path.write_text(json.dumps(ledger, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        for path, value in (
            (Path(args.candidate_catalog_output), candidate),
            (Path(args.report_output), report),
        ):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        summary = report["summary"]
        print("ORACLE_APPROVAL_LEDGER " + report["status"] + " " + " ".join(
            f"{key}={value}" for key, value in summary.items()
        ))
        if errors:
            for error in errors:
                print(f"ERROR: {error}", file=sys.stderr)
            return 2
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
