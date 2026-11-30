#!/usr/bin/env python3
"""校验 Java 路由来源人工裁决台账；来源确认不会自动批准行为 Oracle。"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from datetime import datetime
from pathlib import Path
from typing import Any

GITHUB_LOGIN_RE = re.compile(r"^[A-Za-z0-9-]{1,39}$")
DECISION_ID_RE = re.compile(r"^DEC-SOURCE-[A-Z0-9][A-Z0-9-]{2,63}$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
DECISIONS = {"PENDING", "MAPPED_TO_JAVA_SOURCE", "CONFIRMED_NOT_IMPLEMENTED"}
EVIDENCE_TYPES = {"GATEWAY_REWRITE", "CONTRACT_DECISION", "IMPLEMENTATION_SCOPE", "REMOVAL_DECISION", "SOURCE_REVIEW"}


def canonical_sha256(value: Any) -> str:
    """对 JSON 数据按稳定键顺序计算摘要。"""
    raw = json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


def source_identity(source: dict[str, Any]) -> dict[str, Any]:
    fields = (
        "method", "path", "source_file", "package", "controller",
        "method_name", "source_line", "mapping_annotation",
    )
    return {key: source.get(key) for key in fields}


def source_id(source: dict[str, Any]) -> str:
    return canonical_sha256(source_identity(source))


def aware_timestamp(value: Any) -> bool:
    if not isinstance(value, str) or not value:
        return False
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return False
    return parsed.tzinfo is not None and parsed.utcoffset() is not None


def validate_review_queue(queue: Any, inventory: Any,
                          behavior_catalog: Any) -> list[str]:
    errors: list[str] = []
    if not isinstance(queue, dict) or queue.get("schema_version") != "1.0.0":
        return ["review queue must be a schema 1.0.0 JSON object"]
    if not isinstance(inventory, dict) or inventory.get("schema_version") != "1.0.0":
        return ["route inventory must be a schema 1.0.0 JSON object"]
    if not isinstance(behavior_catalog, dict):
        return ["behavior catalog must be a JSON object"]
    if queue.get("source_repository") != inventory.get("source_repository"):
        errors.append("queue source repository does not match route inventory")
    if queue.get("source_revision") != inventory.get("source_revision"):
        errors.append("queue source revision does not match route inventory")
    if queue.get("route_inventory_sha256") != canonical_sha256(inventory):
        errors.append("route inventory content does not match queue digest")
    if queue.get("behavior_catalog_sha256") != canonical_sha256(behavior_catalog):
        errors.append("behavior catalog content does not match queue digest")
    return errors


def validate_ledger(queue: dict[str, Any], inventory: dict[str, Any],
                    behavior_catalog: dict[str, Any], ledger: Any) -> tuple[dict[str, Any], list[str]]:
    """校验台账完整性、来源引用及人工裁决证据。"""
    errors = validate_review_queue(queue, inventory, behavior_catalog)
    if errors:
        return {
            "status": "INVALID",
            "summary": {
                "reviews_total": len(queue.get("review_items", [])) if isinstance(queue, dict) else 0,
                "reviews_pending": 0, "mapped_to_java_source": 0,
                "confirmed_not_implemented": 0, "source_mapping_gaps_remaining": 0,
            },
            "reviews": [],
        }, errors
    if not isinstance(ledger, dict) or ledger.get("schema_version") != "1.0.0":
        return {
            "status": "INVALID",
            "summary": {
                "reviews_total": len(queue["review_items"]), "reviews_pending": 0,
                "mapped_to_java_source": 0, "confirmed_not_implemented": 0,
                "source_mapping_gaps_remaining": 0,
            },
            "reviews": [],
        }, ["review ledger must be a schema 1.0.0 JSON object"]
    for field in ("source_repository", "source_revision", "route_inventory_sha256", "behavior_catalog_sha256"):
        if ledger.get(field) != queue.get(field):
            errors.append(f"ledger.{field} does not match the review queue")
    if ledger.get("ledger_id") != "car-monit-api.java-route-source-review-ledger":
        errors.append("ledger_id is invalid")

    queue_items = queue.get("review_items", [])
    source_routes = inventory.get("java_routes", [])
    source_by_id = {
        source_id(item): item for item in source_routes if isinstance(item, dict)
    }
    expected = {item["review_id"]: item for item in queue_items}
    entries = ledger.get("reviews")
    if not isinstance(entries, list):
        errors.append("ledger.reviews must be an array")
        entries = []
    observed: dict[str, dict[str, Any]] = {}
    for index, item in enumerate(entries):
        where = f"reviews[{index}]"
        if not isinstance(item, dict):
            errors.append(f"{where} must be an object")
            continue
        review_id = item.get("review_id")
        if not isinstance(review_id, str) or review_id not in expected:
            errors.append(f"{where}.review_id is not present in the current review queue")
            continue
        if review_id in observed:
            errors.append(f"duplicate ledger review: {review_id}")
            continue
        observed[review_id] = item
        queue_item = expected[review_id]
        for field in ("behavior_id", "method", "path"):
            if item.get(field) != queue_item.get(field):
                errors.append(f"{where}.{field} does not match the review queue")
        decision = item.get("decision")
        if not isinstance(decision, str) or decision not in DECISIONS:
            errors.append(f"{where}.decision is invalid")
            continue
        if decision == "PENDING":
            if any(item.get(field) not in (None, "", []) for field in (
                "matched_source_id", "rationale", "evidence", "reviewer", "decision_id", "reviewed_at"
            )):
                errors.append(f"{where}: pending decision must not contain approval fields")
            continue

        rationale = item.get("rationale")
        if not isinstance(rationale, str) or len(rationale.strip()) < 30:
            errors.append(f"{where}.rationale must contain at least 30 characters")
        reviewer = item.get("reviewer")
        if not isinstance(reviewer, str) or not GITHUB_LOGIN_RE.fullmatch(reviewer):
            errors.append(f"{where}.reviewer must be a GitHub login")
        decision_id = item.get("decision_id")
        if not isinstance(decision_id, str) or not DECISION_ID_RE.fullmatch(decision_id):
            errors.append(f"{where}.decision_id must match DEC-SOURCE-<decision>")
        if not aware_timestamp(item.get("reviewed_at")):
            errors.append(f"{where}.reviewed_at must be an ISO-8601 timestamp with timezone")
        evidence = item.get("evidence")
        if not isinstance(evidence, list) or not evidence:
            errors.append(f"{where}.evidence must contain at least one review reference")
            evidence = []
        for evidence_index, reference in enumerate(evidence):
            evidence_where = f"{where}.evidence[{evidence_index}]"
            if not isinstance(reference, dict):
                errors.append(f"{evidence_where} must be an object")
                continue
            evidence_type = reference.get("type")
            if not isinstance(evidence_type, str) or evidence_type not in EVIDENCE_TYPES:
                errors.append(f"{evidence_where}.type is invalid")
            uri = reference.get("reference")
            if not isinstance(uri, str) or not uri.startswith("https://"):
                errors.append(f"{evidence_where}.reference must be an HTTPS source URL")
            if not isinstance(reference.get("sha256"), str) or not SHA256_RE.fullmatch(reference["sha256"]):
                errors.append(f"{evidence_where}.sha256 must be a lowercase SHA-256")
            if not isinstance(reference.get("note"), str) or len(reference["note"].strip()) < 10:
                errors.append(f"{evidence_where}.note must explain the evidence relevance")

        if decision == "MAPPED_TO_JAVA_SOURCE":
            matched_id = item.get("matched_source_id")
            if not isinstance(matched_id, str) or matched_id not in source_by_id:
                errors.append(f"{where}.matched_source_id must reference a Java route in the pinned inventory")
            if not any(
                isinstance(ref, dict) and isinstance(ref.get("type"), str)
                and ref.get("type") in {"GATEWAY_REWRITE", "SOURCE_REVIEW"}
                for ref in evidence
            ):
                errors.append(f"{where}: source mapping requires gateway or source review evidence")
        elif decision == "CONFIRMED_NOT_IMPLEMENTED":
            if not (item.get("matched_source_id") is None or item.get("matched_source_id") == ""):
                errors.append(f"{where}: confirmed-not-implemented decision must not name a Java source")
            if not any(
                isinstance(ref, dict) and isinstance(ref.get("type"), str)
                and ref.get("type") in {"CONTRACT_DECISION", "IMPLEMENTATION_SCOPE", "REMOVAL_DECISION"}
                for ref in evidence
            ):
                errors.append(f"{where}: absence confirmation requires a scope or contract decision reference")

    # 未提交的条目保留为 PENDING，允许维护者分批审查。
    unknown_or_duplicate = len(entries) != len(observed)
    if unknown_or_duplicate:
        errors.append("ledger contains unknown or duplicate review entries")

    review_results = []
    pending = mapped = absent = 0
    for review_id, queue_item in expected.items():
        entry = observed.get(review_id)
        decision = entry.get("decision") if entry else "PENDING"
        valid_entry = entry is not None and not errors
        if decision == "PENDING" or not valid_entry:
            pending += 1
            status = "PENDING"
        elif decision == "MAPPED_TO_JAVA_SOURCE":
            mapped += 1
            status = "MAPPED_TO_JAVA_SOURCE"
        elif decision == "CONFIRMED_NOT_IMPLEMENTED":
            absent += 1
            status = "CONFIRMED_NOT_IMPLEMENTED"
        else:
            pending += 1
            status = "PENDING"
        review_results.append({
            "review_id": review_id,
            "behavior_id": queue_item["behavior_id"],
            "method": queue_item["method"],
            "path": queue_item["path"],
            "source_match_status": queue_item["source_match_status"],
            "review_status": status,
            "reviewer": entry.get("reviewer") if valid_entry and decision != "PENDING" else None,
            "decision_id": entry.get("decision_id") if valid_entry and decision != "PENDING" else None,
            "reviewed_at": entry.get("reviewed_at") if valid_entry and decision != "PENDING" else None,
            "rationale": entry.get("rationale") if valid_entry and decision != "PENDING" else None,
            "evidence_count": len(entry.get("evidence", [])) if valid_entry and decision != "PENDING" and isinstance(entry.get("evidence"), list) else 0,
        })
    gaps = pending + absent
    if errors:
        status = "INVALID"
    elif pending:
        status = "IN_PROGRESS"
    elif absent:
        status = "REVIEWED_WITH_IMPLEMENTATION_GAPS"
    else:
        status = "REVIEWED"
    report = {
        "schema_version": "1.0.0",
        "report_id": "car-monit-api.java-route-source-review-report",
        "status": status,
        "source_repository": queue["source_repository"],
        "source_revision": queue["source_revision"],
        "route_inventory_sha256": queue["route_inventory_sha256"],
        "behavior_catalog_sha256": queue["behavior_catalog_sha256"],
        "summary": {
            "reviews_total": len(expected),
            "reviews_pending": pending,
            "mapped_to_java_source": mapped,
            "confirmed_not_implemented": absent,
            "source_mapping_gaps_remaining": gaps,
        },
        "reviews": review_results,
        "errors": errors,
        "policy": [
            "来源裁决只确认源码映射或已知缺失，不代表运行时行为 Oracle 获批。",
            "CONFIRMED_NOT_IMPLEMENTED 仍是语言实现差异，继续阻塞迁移等价性验收。",
            "任何源码来源裁决都不会启用行为场景或减少 Oracle 审批要求。",
        ],
    }
    return report, errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--queue", required=True)
    parser.add_argument("--route-inventory", required=True)
    parser.add_argument("--behavior-catalog", required=True)
    parser.add_argument("--ledger")
    parser.add_argument("--output", required=True)
    parser.add_argument("--require-complete", action="store_true")
    args = parser.parse_args()
    try:
        queue = json.loads(Path(args.queue).read_text(encoding="utf-8"))
        inventory = json.loads(Path(args.route_inventory).read_text(encoding="utf-8"))
        catalog = json.loads(Path(args.behavior_catalog).read_text(encoding="utf-8"))
        ledger_path = Path(args.ledger) if args.ledger else None
        if ledger_path is None or not ledger_path.is_file():
            ledger = {
                "schema_version": "1.0.0",
                "ledger_id": "car-monit-api.java-route-source-review-ledger",
                "source_repository": queue.get("source_repository"),
                "source_revision": queue.get("source_revision"),
                "route_inventory_sha256": queue.get("route_inventory_sha256"),
                "behavior_catalog_sha256": queue.get("behavior_catalog_sha256"),
                "reviews": [
                    {
                        "review_id": item["review_id"],
                        "behavior_id": item["behavior_id"],
                        "method": item["method"],
                        "path": item["path"],
                        "decision": "PENDING",
                        "matched_source_id": None,
                        "rationale": None,
                        "evidence": [],
                        "reviewer": None,
                        "decision_id": None,
                        "reviewed_at": None,
                    }
                    for item in queue.get("review_items", [])
                ],
            }
        else:
            ledger = json.loads(ledger_path.read_text(encoding="utf-8"))
        report, errors = validate_ledger(queue, inventory, catalog, ledger)
        output = Path(args.output)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        summary = report["summary"]
        print("JAVA_ROUTE_SOURCE_REVIEW " + report["status"] + " " + " ".join(
            f"{key}={value}" for key, value in summary.items()
        ))
        if errors:
            for error in errors:
                print(f"ERROR: {error}", file=sys.stderr)
            return 2
        if args.require_complete and report["status"] == "IN_PROGRESS":
            return 1
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
