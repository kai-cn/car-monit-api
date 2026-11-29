#!/usr/bin/env python3
"""管理绑定历史种子、当前路由与父级 Oracle 的历史用例晋级台账。"""
from __future__ import annotations

import argparse
import json
import re
import sys
from datetime import datetime
from pathlib import Path
from typing import Any

import behavior_compare
import promote_historical_cases as promotion

GITHUB_LOGIN = re.compile(r"^[A-Za-z0-9-]{1,39}$")
DECISION_ID = re.compile(r"^DEC-HIST-[A-Z0-9][A-Z0-9-]{2,63}$")
SHA256 = re.compile(r"^[0-9a-f]{64}$")
DECISIONS = {"PENDING", "APPROVED", "REJECTED"}
EVIDENCE_TYPES = {
    "JAVA_SOURCE", "PRODUCT_SPEC", "FIXED_EXPECTATION",
    "SECURITY_POLICY", "ISOLATED_OBSERVATION", "SIDE_EFFECT_EVIDENCE",
}


def canonical_sha256(value: Any) -> str:
    """按稳定 JSON 表示生成摘要。"""
    raw = json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return __import__("hashlib").sha256(raw).hexdigest()


def aware_timestamp(value: Any) -> bool:
    if not isinstance(value, str) or not value:
        return False
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return False
    return parsed.tzinfo is not None and parsed.utcoffset() is not None


def _evidence_errors(evidence: Any, where: str) -> list[str]:
    errors: list[str] = []
    if not isinstance(evidence, list) or not evidence:
        return [f"{where}.evidence must contain evidence references"]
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


def _validate_review_record(review: Any, scenario: dict[str, Any], where: str,
                            rejected: bool = False) -> list[str]:
    errors: list[str] = []
    if not isinstance(review, dict):
        return [f"{where}.review must be an object"]
    reviewer = review.get("reviewer")
    if not isinstance(reviewer, str) or not GITHUB_LOGIN.fullmatch(reviewer):
        errors.append(f"{where}.review.reviewer must be a GitHub login")
    decision_id = review.get("decision_id")
    if not isinstance(decision_id, str) or not DECISION_ID.fullmatch(decision_id):
        errors.append(f"{where}.review.decision_id must match DEC-HIST-<decision>")
    reviewed_at = review.get("reviewed_at")
    if not aware_timestamp(reviewed_at):
        errors.append(f"{where}.review.reviewed_at must include an ISO-8601 timezone")
    rationale = review.get("rationale")
    if not isinstance(rationale, str) or len(rationale.strip()) < 30:
        errors.append(f"{where}.review.rationale must contain at least 30 characters")
    errors.extend(_evidence_errors(review.get("evidence"), where + ".review"))
    if rejected:
        return errors
    oracle = scenario.get("oracle_record")
    if not isinstance(oracle, dict):
        errors.append(f"{where}.scenario.oracle_record is required")
        return errors
    for field in ("reviewer", "decision_id", "approved_at"):
        expected = reviewed_at if field == "approved_at" else review.get(field)
        if oracle.get(field) != expected:
            errors.append(f"{where}.scenario.oracle_record.{field} must match review record")
    references = [
        item.get("reference") for item in review.get("evidence", [])
        if isinstance(item, dict) and isinstance(item.get("reference"), str)
    ]
    if oracle.get("evidence") != references:
        errors.append(f"{where}.scenario.oracle_record.evidence must match review evidence references")
    return errors


def build_ledger_template(drafts: dict[str, Any], seeds: dict[str, Any],
                          route_inventory: dict[str, Any], behavior_catalog: dict[str, Any],
                          source_review_report: dict[str, Any],
                          oracle_approval_report: dict[str, Any],
                          oracle_candidate_catalog: dict[str, Any]) -> dict[str, Any]:
    """为全部历史草稿建待审台账，并标注其当前晋级前置条件。"""
    if drafts.get("schema_version") != "1.0.0" or drafts.get("status") != "DRAFT_NOT_EXECUTABLE":
        raise ValueError("historical drafts must be schema 1.0.0 and DRAFT_NOT_EXECUTABLE")
    if seeds.get("schema_version") != "1.0.0" or not isinstance(seeds.get("cases"), list):
        raise ValueError("historical seed inventory is invalid")
    if not isinstance(drafts.get("scenarios"), list):
        raise ValueError("historical drafts scenarios must be an array")
    if not all(isinstance(item, dict) for item in (
        drafts, seeds, route_inventory, behavior_catalog, source_review_report,
        oracle_approval_report, oracle_candidate_catalog
    )):
        raise ValueError("historical promotion inputs must all be JSON objects")
    if route_inventory.get("schema_version") != "1.0.0":
        raise ValueError("route inventory schema_version must be 1.0.0")
    if behavior_catalog.get("schema_version") != "1.1.0":
        raise ValueError("behavior catalog schema_version must be 1.1.0")
    revision = route_inventory.get("source_revision")
    repository = route_inventory.get("source_repository")
    if not isinstance(revision, str) or not re.fullmatch(r"[0-9a-f]{40}", revision):
        raise ValueError("route inventory must contain a full pinned source revision")
    if repository != "kai-cn/car-monit-backend":
        raise ValueError("unexpected Java backend source repository")
    if source_review_report.get("source_revision") != revision:
        raise ValueError("Java source review report revision is stale")
    if source_review_report.get("route_inventory_sha256") != canonical_sha256(route_inventory):
        raise ValueError("Java source review report does not match current route inventory")
    if source_review_report.get("behavior_catalog_sha256") != canonical_sha256(behavior_catalog):
        raise ValueError("Java source review report does not match current behavior catalog")
    if (source_review_report.get("schema_version") != "1.0.0"
            or source_review_report.get("report_id") != "car-monit-api.java-route-source-review-report"
            or source_review_report.get("source_repository") != repository
            or source_review_report.get("errors") not in ([], None)):
        raise ValueError("Java source review report is invalid")
    source_summary = source_review_report.get("summary")
    source_reviews = source_review_report.get("reviews")
    if not isinstance(source_summary, dict) or not isinstance(source_reviews, list):
        raise ValueError("Java source review report summary or reviews are invalid")
    source_statuses = {"PENDING", "MAPPED_TO_JAVA_SOURCE", "CONFIRMED_NOT_IMPLEMENTED"}
    behavior_by_id = {
        item.get("behavior_id"): item for item in behavior_catalog.get("scenarios", [])
        if isinstance(item, dict) and isinstance(item.get("behavior_id"), str)
    }
    seen_source_behaviors: set[str] = set()
    for index, item in enumerate(source_reviews):
        if not isinstance(item, dict):
            raise ValueError(f"Java source review entry {index} must be an object")
        behavior_id = item.get("behavior_id")
        if not isinstance(behavior_id, str) or behavior_id not in behavior_by_id:
            raise ValueError(f"Java source review entry {index} references an unknown behavior ID")
        if behavior_id in seen_source_behaviors:
            raise ValueError(f"duplicate Java source review behavior ID: {behavior_id}")
        seen_source_behaviors.add(behavior_id)
        behavior = behavior_by_id[behavior_id]
        if (item.get("method"), item.get("path")) != (behavior.get("method"), behavior.get("path")):
            raise ValueError(f"Java source review entry {index} method/path does not match behavior catalog")
        if item.get("review_status") not in source_statuses:
            raise ValueError(f"Java source review entry {index} has an invalid review_status")
    source_counts = {
        "PENDING": sum(item.get("review_status") == "PENDING" for item in source_reviews),
        "MAPPED_TO_JAVA_SOURCE": sum(item.get("review_status") == "MAPPED_TO_JAVA_SOURCE" for item in source_reviews),
        "CONFIRMED_NOT_IMPLEMENTED": sum(item.get("review_status") == "CONFIRMED_NOT_IMPLEMENTED" for item in source_reviews),
    }
    if (source_counts["PENDING"] != source_summary.get("reviews_pending")
            or source_counts["MAPPED_TO_JAVA_SOURCE"] != source_summary.get("mapped_to_java_source")
            or source_counts["CONFIRMED_NOT_IMPLEMENTED"] != source_summary.get("confirmed_not_implemented")
            or len(source_reviews) != source_summary.get("reviews_total")
            or source_summary.get("source_mapping_gaps_remaining")
            != source_counts["PENDING"] + source_counts["CONFIRMED_NOT_IMPLEMENTED"]):
        raise ValueError("Java source review report counters do not match review entries")
    expected_source_status = (
        "IN_PROGRESS" if source_counts["PENDING"] else
        "REVIEWED_WITH_IMPLEMENTATION_GAPS" if source_counts["CONFIRMED_NOT_IMPLEMENTED"] else "REVIEWED"
    )
    if source_review_report.get("status") != expected_source_status:
        raise ValueError("Java source review report status does not match review entries")
    if (oracle_approval_report.get("schema_version") != "1.0.0"
            or oracle_approval_report.get("report_id") != "car-monit-api.oracle-approval-report"
            or oracle_approval_report.get("source_repository") != repository
            or oracle_approval_report.get("errors") not in ([], None)):
        raise ValueError("Oracle approval report is invalid")
    if oracle_approval_report.get("source_revision") != revision:
        raise ValueError("Oracle approval report revision is stale")
    if oracle_approval_report.get("route_inventory_sha256") != canonical_sha256(route_inventory):
        raise ValueError("Oracle approval report does not match current route inventory")
    if oracle_approval_report.get("behavior_catalog_sha256") != canonical_sha256(behavior_catalog):
        raise ValueError("Oracle approval report does not match current behavior catalog")
    if oracle_approval_report.get("source_review_report_sha256") != canonical_sha256(source_review_report):
        raise ValueError("Oracle approval report does not match current Java source review report")
    if oracle_approval_report.get("candidate_catalog_sha256") != canonical_sha256(oracle_candidate_catalog):
        raise ValueError("Oracle candidate catalog does not match Oracle approval report")
    if oracle_approval_report.get("errors") not in ([], None):
        raise ValueError("Oracle approval report contains validation errors")
    oracle_summary = oracle_approval_report.get("summary")
    if not isinstance(oracle_summary, dict):
        raise ValueError("Oracle approval report summary is invalid")
    for field in ("reviews_total", "reviews_pending", "approved_scenarios", "rejected_reviews", "candidate_scenarios"):
        value = oracle_summary.get(field)
        if not isinstance(value, int) or isinstance(value, bool) or value < 0:
            raise ValueError(f"Oracle approval report summary.{field} is invalid")
    if oracle_summary["reviews_total"] != len(route_inventory.get("routes", [])):
        raise ValueError("Oracle approval report total does not match Golden Route inventory")
    if oracle_summary["reviews_pending"] + oracle_summary["approved_scenarios"] + oracle_summary["rejected_reviews"] != oracle_summary["reviews_total"]:
        raise ValueError("Oracle approval report counters are inconsistent")
    if oracle_summary["candidate_scenarios"] != oracle_summary["approved_scenarios"]:
        raise ValueError("Oracle approval report candidate count does not match approved scenarios")
    if oracle_summary["candidate_scenarios"] != len(oracle_candidate_catalog.get("scenarios", [])):
        raise ValueError("Oracle approval report candidate scenario count does not match catalog")
    expected_oracle_status = (
        "IN_PROGRESS" if oracle_summary["reviews_pending"] else
        "REVIEWED_WITH_REJECTIONS" if oracle_summary["rejected_reviews"] else "ALL_REVIEWED"
    )
    if oracle_approval_report.get("status") != expected_oracle_status:
        raise ValueError("Oracle approval report status does not match summary")
    candidate_errors = behavior_compare.validate_catalog(oracle_candidate_catalog)
    if candidate_errors:
        raise ValueError("parent Oracle candidate catalog is invalid: " + "; ".join(candidate_errors))

    seed_by_id: dict[str, dict[str, Any]] = {}
    for seed in seeds["cases"]:
        if not isinstance(seed, dict) or not isinstance(seed.get("seed_id"), str):
            raise ValueError("historical seed entry is invalid")
        if seed["seed_id"] in seed_by_id:
            raise ValueError(f"duplicate historical seed ID: {seed['seed_id']}")
        seed_by_id[seed["seed_id"]] = seed
    draft_by_id: dict[str, dict[str, Any]] = {}
    for draft in drafts["scenarios"]:
        if not isinstance(draft, dict) or not isinstance(draft.get("behavior_id"), str):
            raise ValueError("historical draft entry is invalid")
        if draft["behavior_id"] in draft_by_id:
            raise ValueError(f"duplicate historical behavior ID: {draft['behavior_id']}")
        draft_by_id[draft["behavior_id"]] = draft
    if set(seed_by_id) != set(draft_by_id):
        raise ValueError("historical drafts and seed inventory must contain the same behavior IDs")
    if drafts.get("summary", {}).get("total") != len(draft_by_id) or len(seed_by_id) != seeds.get("source_case_count"):
        raise ValueError("historical draft/seed total does not match its metadata")

    routes = route_inventory.get("routes")
    source_reviews = source_review_report.get("reviews")
    if not isinstance(routes, list) or not isinstance(source_reviews, list):
        raise ValueError("route inventory and source review report must contain arrays")
    route_by_key = {
        (item.get("method"), item.get("path")): item for item in routes if isinstance(item, dict)
    }
    if len(route_by_key) != len(routes):
        raise ValueError("route inventory contains duplicate or invalid routes")
    behavior_by_key = {
        (item.get("method"), item.get("path")): item for item in behavior_catalog.get("scenarios", [])
        if isinstance(item, dict)
    }
    if len(behavior_by_key) != len(behavior_catalog.get("scenarios", [])):
        raise ValueError("behavior catalog contains duplicate or invalid routes")
    source_by_behavior = {
        item.get("behavior_id"): item for item in source_reviews if isinstance(item, dict)
    }
    if len(source_by_behavior) != len(source_reviews):
        raise ValueError("Java source review report contains duplicate or invalid entries")
    parent_by_key = {
        (item.get("method"), item.get("path")): item for item in oracle_candidate_catalog.get("scenarios", [])
        if isinstance(item, dict)
    }
    if len(parent_by_key) != len(oracle_candidate_catalog.get("scenarios", [])):
        raise ValueError("Oracle candidate catalog contains duplicate or invalid routes")

    classification_counts = {"FIXTURE_REQUIRED": 0, "ROUTE_UNMAPPED": 0, "METHOD_MISMATCH": 0}
    entries = []
    for behavior_id, draft in sorted(draft_by_id.items()):
        seed = seed_by_id[behavior_id]
        template = draft.get("request_template")
        if not isinstance(template, dict):
            raise ValueError(f"{behavior_id}: request_template must be an object")
        method, path = template.get("method"), template.get("path")
        if (method, path) != (seed.get("method"), seed.get("path")):
            raise ValueError(f"{behavior_id}: draft method/path differs from historical seed")
        if draft.get("historical_case_id") != seed.get("historical_case_id"):
            raise ValueError(f"{behavior_id}: historical case identity differs from seed")
        if seed.get("route_contract_match") is not True:
            expected_classification = "ROUTE_UNMAPPED"
        elif seed.get("method_matches_contract") is not True:
            expected_classification = "METHOD_MISMATCH"
        else:
            expected_classification = "FIXTURE_REQUIRED"
        if draft.get("route_review") != expected_classification:
            raise ValueError(f"{behavior_id}: draft route_review does not match seed classification")
        classification_counts[expected_classification] += 1

        key = (method, path)
        route = route_by_key.get(key)
        behavior = behavior_by_key.get(key)
        source_match_status = route.get("source_match_status") if route else None
        parent_behavior_id = behavior.get("behavior_id") if isinstance(behavior, dict) else None
        source_review_status = (
            "EXACT_SOURCE_MATCH" if source_match_status == "EXACT_SOURCE_MATCH"
            else source_by_behavior.get(parent_behavior_id, {}).get("review_status", "PENDING")
        )
        parent = parent_by_key.get(key)
        parent_approved = (
            isinstance(parent, dict) and parent.get("enabled") is True
            and isinstance(parent.get("oracle_record"), dict)
            and parent["oracle_record"].get("approved") is True
        )
        blockers = []
        if expected_classification != "FIXTURE_REQUIRED":
            blockers.append("HISTORICAL_ROUTE_REVIEW_REQUIRED")
        elif route is None or behavior is None:
            blockers.append("NO_CURRENT_GOLDEN_ROUTE")
        if expected_classification == "FIXTURE_REQUIRED" and not parent_approved:
            blockers.append("PARENT_GOLDEN_ROUTE_ORACLE_NOT_APPROVED")
        if route and source_match_status != "EXACT_SOURCE_MATCH" and source_review_status == "PENDING":
            blockers.append("JAVA_ROUTE_SOURCE_MAPPING_PENDING")

        entries.append({
            "review_id": f"HISTORICAL-{behavior_id}",
            "behavior_id": behavior_id,
            "historical_case_id": seed["historical_case_id"],
            "route_review": expected_classification,
            "method": method,
            "path": path,
            "source_match_status": source_match_status,
            "source_review_status": source_review_status,
            "parent_oracle_approved": bool(parent_approved),
            "blocking_reasons": blockers,
            "decision": "PENDING",
            "scenario": None,
            "review": None,
            "rejection_reason": None,
        })

    declared = drafts.get("summary", {}).get("by_route_review", {})
    if not isinstance(declared, dict) or any(declared.get(key) != value for key, value in classification_counts.items()):
        raise ValueError("historical draft route_review summary does not match seed inventory")
    candidate_digest = canonical_sha256(oracle_candidate_catalog)
    return {
        "schema_version": "1.0.0",
        "ledger_id": "car-monit-api.historical-promotion-ledger",
        "source_repository": repository,
        "source_revision": revision,
        "historical_seeds_sha256": canonical_sha256(seeds),
        "historical_drafts_sha256": canonical_sha256(drafts),
        "route_inventory_sha256": canonical_sha256(route_inventory),
        "behavior_catalog_sha256": canonical_sha256(behavior_catalog),
        "source_review_report_sha256": canonical_sha256(source_review_report),
        "oracle_approval_report_sha256": canonical_sha256(oracle_approval_report),
        "oracle_candidate_catalog_sha256": candidate_digest,
        "summary": {
            "draft_total": len(entries),
            "fixture_required": classification_counts["FIXTURE_REQUIRED"],
            "route_unmapped": classification_counts["ROUTE_UNMAPPED"],
            "method_mismatch": classification_counts["METHOD_MISMATCH"],
            "parent_oracle_routes_approved": len(parent_by_key),
        },
        "reviews": entries,
    }


def validate_ledger(ledger: Any, template: dict[str, Any], drafts: dict[str, Any],
                    oracle_candidate_catalog: dict[str, Any], repo_root: Path) -> tuple[dict[str, Any], dict[str, Any], list[str]]:
    errors: list[str] = []
    if not isinstance(ledger, dict) or ledger.get("schema_version") != "1.0.0":
        return {}, {"status": "INVALID", "summary": {}}, ["historical ledger must be schema 1.0.0"]
    for field in (
        "ledger_id", "source_repository", "source_revision", "historical_seeds_sha256",
        "historical_drafts_sha256", "route_inventory_sha256", "behavior_catalog_sha256",
        "source_review_report_sha256", "oracle_approval_report_sha256",
        "oracle_candidate_catalog_sha256", "summary",
    ):
        if ledger.get(field) != template.get(field):
            errors.append(f"ledger.{field} does not match current historical inputs")
    expected = {item["review_id"]: item for item in template["reviews"]}
    draft_by_id = {item["behavior_id"]: item for item in drafts["scenarios"]}
    entries = ledger.get("reviews")
    if not isinstance(entries, list):
        errors.append("ledger.reviews must be an array")
        entries = []
    observed: dict[str, dict[str, Any]] = {}
    accepted: list[dict[str, Any]] = []
    pending = rejected = approved = blocked_pending = 0
    for index, item in enumerate(entries):
        where = f"reviews[{index}]"
        if not isinstance(item, dict):
            errors.append(f"{where} must be an object")
            continue
        review_id = item.get("review_id")
        if not isinstance(review_id, str) or review_id not in expected:
            errors.append(f"{where}.review_id is not in the current historical queue")
            continue
        if review_id in observed:
            errors.append(f"duplicate historical review: {review_id}")
            continue
        observed[review_id] = item
        baseline = expected[review_id]
        for field in (
            "behavior_id", "historical_case_id", "route_review", "method", "path",
            "source_match_status", "source_review_status", "parent_oracle_approved",
            "blocking_reasons",
        ):
            if item.get(field) != baseline.get(field):
                errors.append(f"{where}.{field} does not match current historical review template")
        decision = item.get("decision")
        scenario = item.get("scenario")
        review = item.get("review")
        if not isinstance(decision, str) or decision not in DECISIONS:
            errors.append(f"{where}.decision is invalid")
            continue
        if decision == "PENDING":
            pending += 1
            if scenario is not None or review is not None:
                errors.append(f"{where}: pending entry must not contain a scenario or approval record")
            if baseline["blocking_reasons"]:
                blocked_pending += 1
            continue
        if decision == "REJECTED":
            rejected += 1
            if scenario is not None:
                errors.append(f"{where}: rejected entry must not contain an executable scenario")
            reason = item.get("rejection_reason")
            if not isinstance(reason, str) or len(reason.strip()) < 20:
                errors.append(f"{where}.rejection_reason must explain the rejection")
            errors.extend(_validate_review_record(review, {}, where, rejected=True))
            continue

        if baseline["blocking_reasons"]:
            errors.append(f"{where}: historical scenario has unresolved promotion blockers: " + ", ".join(baseline["blocking_reasons"]))
        if baseline["route_review"] != "FIXTURE_REQUIRED":
            errors.append(f"{where}: only FIXTURE_REQUIRED historical drafts can be promoted")
        if not baseline["parent_oracle_approved"]:
            errors.append(f"{where}: parent Golden Route Oracle has not been approved")
        if not isinstance(scenario, dict):
            errors.append(f"{where}.scenario must be a complete executable scenario")
            continue
        draft = draft_by_id[baseline["behavior_id"]]
        if scenario.get("method") != baseline["method"] or scenario.get("path") != baseline["path"]:
            errors.append(f"{where}.scenario method/path does not match the historical route")
        if scenario.get("source") == "JAVA_OBSERVED" and baseline["source_match_status"] != "EXACT_SOURCE_MATCH" and baseline["source_review_status"] != "MAPPED_TO_JAVA_SOURCE":
            errors.append(f"{where}: JAVA_OBSERVED scenario requires approved Java route mapping")
        errors.extend(_validate_review_record(review, scenario, where))
        promotion_errors = promotion.validate_promotion(draft, scenario, repo_root)
        errors.extend(f"{where}: {message}" for message in promotion_errors)
        if not any(message.startswith(where) for message in errors):
            accepted.append({"behavior_id": baseline["behavior_id"], "decision": "APPROVED", "scenario": scenario})
            approved += 1

    missing = sorted(set(expected) - set(observed))
    if missing:
        pending += len(missing)
        errors.append(f"historical ledger is missing {len(missing)} required review entries")
    if len(entries) != len(observed):
        errors.append("historical ledger contains unknown or duplicate entries")

    if errors:
        candidate = dict(oracle_candidate_catalog)
        candidate["scenarios"] = []
    else:
        candidate, _ = promotion.build_catalog(
            drafts, {"reviews": accepted}, oracle_candidate_catalog, repo_root
        )
    total = len(expected)
    if errors:
        status = "INVALID"
    elif pending:
        status = "IN_PROGRESS"
    elif rejected:
        status = "REVIEWED_WITH_REJECTIONS"
    else:
        status = "ALL_REVIEWED"
    report = {
        "schema_version": "1.0.0",
        "report_id": "car-monit-api.historical-promotion-report",
        "status": status,
        "source_repository": template["source_repository"],
        "source_revision": template["source_revision"],
        "historical_seeds_sha256": template["historical_seeds_sha256"],
        "historical_drafts_sha256": template["historical_drafts_sha256"],
        "route_inventory_sha256": template["route_inventory_sha256"],
        "behavior_catalog_sha256": template["behavior_catalog_sha256"],
        "source_review_report_sha256": template["source_review_report_sha256"],
        "oracle_approval_report_sha256": template["oracle_approval_report_sha256"],
        "oracle_candidate_catalog_sha256": template["oracle_candidate_catalog_sha256"],
        "normalized_ledger_sha256": canonical_sha256(ledger),
        "candidate_catalog_sha256": canonical_sha256(candidate),
        "summary": {
            "draft_total": total,
            "pending_total": pending,
            "approved_total": approved if not errors else 0,
            "rejected_total": rejected,
            "blocked_pending_total": blocked_pending,
            "candidate_scenarios": len(candidate.get("scenarios", [])),
        },
        "errors": errors,
        "policy": [
            "历史记录只保留元数据；不得恢复、猜测或复制历史请求/响应值。",
            "只允许路由与方法准确匹配、父级 Golden Route Oracle 已批准且 Fixture/Oracle/审核证据完整的 FIXTURE_REQUIRED 草稿晋级。",
            "ROUTE_UNMAPPED、METHOD_MISMATCH、缺少父级 Oracle 或 Java 来源未确认的草稿继续阻塞。",
            "候选目录必须另行提交受保护分支 PR，不自动替换执行目录。",
        ],
    }
    return candidate, report, errors


def load_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"cannot read {path}: {type(exc).__name__}") from None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--drafts", required=True)
    parser.add_argument("--seeds", required=True)
    parser.add_argument("--route-inventory", required=True)
    parser.add_argument("--behavior-catalog", required=True)
    parser.add_argument("--source-review-report", required=True)
    parser.add_argument("--oracle-approval-report", required=True)
    parser.add_argument("--oracle-candidate-catalog", required=True)
    parser.add_argument("--ledger")
    parser.add_argument("--template-output", required=True)
    parser.add_argument("--normalized-ledger-output", required=True)
    parser.add_argument("--candidate-catalog-output", required=True)
    parser.add_argument("--report-output", required=True)
    args = parser.parse_args()
    try:
        drafts = load_json(Path(args.drafts))
        seeds = load_json(Path(args.seeds))
        inventory = load_json(Path(args.route_inventory))
        behavior = load_json(Path(args.behavior_catalog))
        source_report = load_json(Path(args.source_review_report))
        oracle_report = load_json(Path(args.oracle_approval_report))
        oracle_candidate = load_json(Path(args.oracle_candidate_catalog))
        template = build_ledger_template(
            drafts, seeds, inventory, behavior, source_report, oracle_report, oracle_candidate
        )
        ledger_path = Path(args.ledger) if args.ledger else None
        ledger = load_json(ledger_path) if ledger_path and ledger_path.is_file() else template
        # 仅兼容旧的空 ledger；任何非空的无基线审批记录都会被拒绝。
        if (isinstance(ledger, dict) and ledger.get("reviews") == []
                and "ledger_id" not in ledger):
            ledger = template
        candidate, report, errors = validate_ledger(
            ledger, template, drafts, oracle_candidate, Path(__file__).resolve().parents[2]
        )
        for path, value in (
            (Path(args.template_output), template),
            (Path(args.normalized_ledger_output), ledger),
            (Path(args.candidate_catalog_output), candidate),
            (Path(args.report_output), report),
        ):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        summary = report["summary"]
        print("HISTORICAL_PROMOTION_LEDGER " + report["status"] + " " + " ".join(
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
